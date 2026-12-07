package zzla

import "base:intrinsics"
import "core:math"
import "core:slice"
import "core:sync"

// The audio engine.  engine_process() runs on the audio thread: it never
// allocates, never locks and never makes system calls.  Everything else talks
// to it through lock-free queues.

MAX_VOICES :: 40  // 32 playing voices + 8 slots for voices that are fading out
VOICE_LIMIT :: 32
LAT_RING :: 512
MASTER_DEFAULT :: 0.6 // about -4.4 dB of headroom for stacked hits

Voice_State :: enum u8 { Off, Attack, Sustain, Release, Kill }

Voice :: struct {
	state:   Voice_State,
	mode:    Pad_Mode,
	choke:   u8,
	held:    bool,
	loop:    bool,
	pad:     i16, // -1 metronome, -2 preview
	sample:  ^Sample,
	pos:     f64,
	step:    f64,
	lo, hi:  f64,
	gl, gr:  f32,
	env:     f32,
	att_inc: f32,
	rel_dec: f32,
	rel_inc: f32, // release rate for this voice (from pad params)
	start:   u64, // frame clock at start
}

Audio_Pad :: struct {
	params: Pad_Params,
	sample: ^Sample,
}

Ev_Kind :: enum u8 {
	None,
	Trigger,     // pad, vel  (live)
	Release,     // pad       (key up)
	Set_Pad,     // pad, params
	Set_Sample,  // pad, ptr (^Sample) + params
	Play,        // flag = count-in
	Stop,
	Set_Pattern, // ptr (^Play_Pattern)
	Set_Tempo,   // f = bpm
	Rec,         // flag
	Quantize,    // pad = quantize enum
	Metro,       // flag = on, f = volume
	Stop_All,
	Erase,       // pad, flag, f = auto-off frames (0 = until released)
	Master,      // f = gain
	Barrier,     // seq -> answered with Ack
	Preview,     // ptr (^Sample), vel
	Locate,      // f = tick
}

Engine_Event :: struct {
	kind:     Ev_Kind,
	flag:     bool,
	vel:      u8,
	pad:      i16,
	t_read:   i64,
	t_queued: i64,
	f:        f64,
	seq:      u64,
	ptr:      rawptr,
	params:   Pad_Params,
}

Ret_Kind :: enum u8 { None, Hit, Rec_Note, Erase_Note, Ack, Latency }

Ret_Event :: struct {
	kind: Ret_Kind,
	vel:  u8,
	pad:  i16,
	tick: i32,
	seq:  u64,
	a, b: i64,
}

Play_Event :: struct {
	tick:     f64, // with swing applied
	src_tick: i32,
	pad:      i16,
	vel:      u8,
}

Play_Pattern :: struct {
	length: f64,
	events: []Play_Event,
}

play_pattern_compile :: proc(p: ^Pattern) -> ^Play_Pattern {
	pp := new(Play_Pattern)
	pp.length = f64(pattern_length(p))
	pp.events = make([]Play_Event, len(p.notes))
	for n, i in p.notes {
		pp.events[i] = Play_Event{swing_tick(n.tick, p.swing), n.tick, n.pad, n.vel}
	}
	slice.sort_by(pp.events, proc(a, b: Play_Event) -> bool { return a.tick < b.tick })
	return pp
}

play_pattern_free :: proc(pp: ^Play_Pattern) {
	if pp == nil do return
	delete(pp.events)
	free(pp)
}

Suppress :: struct {
	pad:  i16,
	tick: i32,
	loop: u32,
}

Lat_Sample :: struct {
	t_read, t_queued, t_consume: i64,
}

Engine :: struct {
	q_main:  Spsc(Engine_Event, 1024), // main thread -> audio
	q_input: Spsc(Engine_Event, 1024), // keyboard input thread -> audio
	q_midi:  Spsc(Engine_Event, 512),  // midi threads (serialised by midi_lock) -> audio
	midi_lock: sync.Mutex,
	q_ret:   Spsc(Ret_Event, 4096),    // audio -> main

	pads:   [NUM_PADS]Audio_Pad,
	voices: [MAX_VOICES]Voice,
	clock:  u64, // frames processed

	// transport
	playing:     bool,
	pattern:     ^Play_Pattern,
	tick_pos:    f64,
	tpf:         f64, // ticks per frame
	bpm:         f64,
	next_ev:     int,
	metro_next:  f64,
	loop_count:  u32,
	rec:         bool,
	quantize:    Quantize,
	metro_on:    bool,
	metro_vol:   f32,
	erase_until: [NUM_PADS]u64,
	suppress:    [64]Suppress,
	n_suppress:  int,
	click_hi:    ^Sample,
	click_lo:    ^Sample,
	master_gain: f32,
	out_latency: int, // frames, used to line up recorded hits

	// published for the UI (read with atomics, torn reads are harmless)
	pub_tick:    u64, // f64 bits
	pub_playing: bool,
	pub_rec:     bool,
	pub_peak_l:  u32, // f32 bits, max since the UI last swapped it out
	pub_peak_r:  u32,
	pub_voices:  [MAX_VOICES]u64, // env<<56 | (pad+1)<<48 | pos
	pub_active:  i32,
	scope:       Scope_Ring,

	// stats
	stat_calls:    u64,
	stat_ns_sum:   u64,
	stat_ns_max:   u64,
	stat_overruns: u64,
	stat_late:     u64,
	stat_frames:   u64, // frames in the last callback
	last_cb_ns:    i64,
	lat_ring:      [LAT_RING]Lat_Sample,
	lat_head:      u64,
	dropped:       u64,
}

engine_create :: proc() -> ^Engine {
	e := new(Engine)
	e.master_gain = MASTER_DEFAULT
	e.metro_vol = 0.5
	e.quantize = .Q16
	engine_set_bpm_direct(e, 90)
	for &p in e.pads do p.params = PAD_DEFAULTS
	e.click_hi = make_click(2400, 0.5)
	e.click_lo = make_click(1600, 0.32)
	e.out_latency = 128
	return e
}

engine_destroy :: proc(e: ^Engine) {
	sample_free(e.click_hi)
	sample_free(e.click_lo)
	free(e)
}

@(private = "file")
make_click :: proc(freq: f32, amp: f32) -> ^Sample {
	n := SAMPLE_RATE * 30 / 1000
	s := sample_make(n, "click")
	for i in 0 ..< n {
		t := f32(i) / SAMPLE_RATE
		env := math.exp(-t * 180)
		v := math.sin(2 * math.PI * freq * t) * env * amp
		s.data[i * 2] = v
		s.data[i * 2 + 1] = v
	}
	sample_finalize(s)
	return s
}

engine_set_bpm_direct :: proc "contextless" (e: ^Engine, bpm: f64) {
	e.bpm = bpm
	e.tpf = bpm * PPQN / 60 / SAMPLE_RATE
}

// ---------------------------------------------------------------- senders (non-audio threads)

engine_send :: proc(e: ^Engine, ev: Engine_Event) -> bool {
	ok := spsc_push(&e.q_main, ev)
	if !ok do sync.atomic_add(&e.dropped, 1)
	return ok
}

engine_send_midi :: proc(e: ^Engine, ev: Engine_Event) {
	sync.mutex_lock(&e.midi_lock)
	if !spsc_push(&e.q_midi, ev) do sync.atomic_add(&e.dropped, 1)
	sync.mutex_unlock(&e.midi_lock)
}

// ---------------------------------------------------------------- audio thread

@(private = "file")
ret_push :: #force_inline proc "contextless" (e: ^Engine, r: Ret_Event) {
	if !spsc_push(&e.q_ret, r) do e.dropped += 1
}

@(private = "file")
voice_alloc :: proc "contextless" (e: ^Engine) -> ^Voice {
	active := 0
	free_slot := -1
	for &v, i in e.voices {
		if v.state == .Off {
			if free_slot < 0 do free_slot = i
		} else if v.state != .Kill {
			active += 1
		}
	}
	if active >= VOICE_LIMIT {
		// steal the oldest / quietest playing voice with a 1 ms fade
		best := -1
		best_score: f64 = -1
		for &v, i in e.voices {
			if v.state == .Off || v.state == .Kill do continue
			age := f64(e.clock - v.start) / SAMPLE_RATE
			score := age / (f64(v.env * max(abs(v.gl), abs(v.gr))) + 0.05)
			if score > best_score {
				best_score = score
				best = i
			}
		}
		if best >= 0 {
			e.voices[best].state = .Kill
			e.voices[best].rel_dec = 1.0 / 48
		}
	}
	if free_slot < 0 {
		// every slot busy (fading voices too): hard-reuse the quietest
		q := 0
		ql: f32 = 1e9
		for &v, i in e.voices {
			l := v.env * max(abs(v.gl), abs(v.gr))
			if l < ql {
				ql = l
				q = i
			}
		}
		free_slot = q
	}
	return &e.voices[free_slot]
}

@(private = "file")
fade_voices_of_pad :: proc "contextless" (e: ^Engine, pad: i16, dec: f32) {
	for &v in e.voices {
		if v.state != .Off && v.pad == pad {
			v.state = .Kill
			v.rel_dec = max(v.rel_dec, dec)
		}
	}
}

@(private = "file")
start_voice :: proc "contextless" (e: ^Engine, pad: i16, s: ^Sample, p: Pad_Params, vel: u8, gain: f32) {
	if s == nil || s.frames < 2 do return
	lo := f64(clamp(int(p.start), 0, s.frames - 1))
	hi := p.end < 0 ? f64(s.frames) : f64(clamp(int(p.end), int(lo) + 1, s.frames))
	if hi - lo < 1 do return
	v := voice_alloc(e)
	v^ = {}
	v.pad = pad
	v.sample = s
	v.mode = p.mode
	v.loop = p.mode == .Loop
	v.choke = p.choke
	v.held = true
	v.lo = lo
	v.hi = hi
	step := f64(1)
	if p.tune != 0 do step = math.pow(2, f64(p.tune) / 12)
	if p.reverse {
		v.pos = hi - 1
		v.step = -step
	} else {
		v.pos = lo
		v.step = step
	}
	vg := math.pow(f32(vel) / 127, p.vel_sens * 1.5)
	g := gain * vg
	if p.gain_db != 0 do g *= db_to_lin(p.gain_db)
	v.gl = g * min(f32(1), 1 - p.pan)
	v.gr = g * min(f32(1), 1 + p.pan)
	if p.attack_ms > 0.05 {
		v.env = 0
		v.att_inc = 1 / (p.attack_ms * SAMPLE_RATE / 1000)
		v.state = .Attack
	} else {
		v.env = 1
		v.state = .Sustain
	}
	v.rel_inc = 1 / max(p.release_ms * SAMPLE_RATE / 1000, 24)
	v.start = e.clock
}

@(private = "file")
trigger_pad :: proc "contextless" (e: ^Engine, pad: i16, vel: u8) {
	if pad < 0 || int(pad) >= NUM_PADS do return
	ap := &e.pads[pad]
	if ap.sample == nil do return
	p := ap.params
	if p.mode == .Loop {
		// loop pads toggle: a second hit stops the loop
		stopped := false
		for &v in e.voices {
			if v.pad == pad && (v.state == .Attack || v.state == .Sustain) {
				v.state = .Release
				v.rel_dec = v.rel_inc
				stopped = true
			}
		}
		if stopped do return
	}
	if p.choke > 0 {
		for &v in e.voices {
			if v.state != .Off && v.state != .Kill && v.choke == p.choke && v.pad != pad && v.pad >= 0 {
				v.state = .Kill
				v.rel_dec = 1.0 / 240 // 5 ms
			}
		}
	}
	start_voice(e, pad, ap.sample, p, vel, 1)
}

@(private = "file")
release_pad :: proc "contextless" (e: ^Engine, pad: i16) {
	for &v in e.voices {
		if v.pad == pad && v.mode == .Hold && v.held && (v.state == .Attack || v.state == .Sustain) {
			v.held = false
			v.state = .Release
			v.rel_dec = v.rel_inc
		}
	}
}

@(private = "file")
metro_click :: proc "contextless" (e: ^Engine, bar_start: bool) {
	p := PAD_DEFAULTS
	p.vel_sens = 0
	start_voice(e, -1, bar_start ? e.click_hi : e.click_lo, p, 127, e.metro_vol)
}

@(private = "file")
seq_reset_index :: proc "contextless" (e: ^Engine) {
	e.next_ev = 0
	if e.pattern == nil do return
	for e.next_ev < len(e.pattern.events) && e.pattern.events[e.next_ev].tick <= e.tick_pos + 1e-9 {
		e.next_ev += 1
	}
}

@(private = "file")
is_suppressed :: proc "contextless" (e: ^Engine, pad: i16, tick: i32) -> bool {
	for i in 0 ..< e.n_suppress {
		s := e.suppress[i]
		if s.pad == pad && s.tick == tick && s.loop == e.loop_count {
			e.suppress[i] = e.suppress[e.n_suppress - 1]
			e.n_suppress -= 1
			return true
		}
	}
	return false
}

@(private = "file")
add_suppress :: proc "contextless" (e: ^Engine, pad: i16, tick: i32, loop: u32) {
	// drop stale entries first
	i := 0
	for i < e.n_suppress {
		if e.suppress[i].loop + 1 < e.loop_count {
			e.suppress[i] = e.suppress[e.n_suppress - 1]
			e.n_suppress -= 1
		} else {
			i += 1
		}
	}
	if e.n_suppress < len(e.suppress) {
		e.suppress[e.n_suppress] = Suppress{pad, tick, loop}
		e.n_suppress += 1
	}
}

// fires everything due at the current tick position
@(private = "file")
seq_fire_due :: proc "contextless" (e: ^Engine) {
	pp := e.pattern
	length := pp != nil ? pp.length : f64(TICKS_PER_BAR)
	if e.tick_pos >= length - 1e-9 {
		e.tick_pos -= length
		e.loop_count += 1
		e.next_ev = 0
		e.metro_next = 0
	}
	if e.tick_pos >= -1e-9 && pp != nil {
		for e.next_ev < len(pp.events) && pp.events[e.next_ev].tick <= e.tick_pos + 1e-9 {
			ev := pp.events[e.next_ev]
			e.next_ev += 1
			if e.erase_until[ev.pad] > e.clock {
				ret_push(e, Ret_Event{kind = .Erase_Note, pad = ev.pad, tick = ev.src_tick})
				continue
			}
			if e.n_suppress > 0 && is_suppressed(e, ev.pad, ev.src_tick) do continue
			trigger_pad(e, ev.pad, ev.vel)
			ret_push(e, Ret_Event{kind = .Hit, pad = ev.pad, vel = ev.vel})
		}
	}
	if (e.metro_on || e.tick_pos < 0) && e.tick_pos >= e.metro_next - 1e-9 {
		beat := int(math.round(e.metro_next / PPQN))
		metro_click(e, beat % 4 == 0)
		e.metro_next += PPQN
	}
}

@(private = "file")
seq_frames_until_next :: proc "contextless" (e: ^Engine) -> int {
	pp := e.pattern
	length := pp != nil ? pp.length : f64(TICKS_PER_BAR)
	target := length
	if e.tick_pos >= 0 && pp != nil && e.next_ev < len(pp.events) do target = min(target, pp.events[e.next_ev].tick)
	if e.metro_on || e.tick_pos < 0 do target = min(target, e.metro_next)
	if e.tick_pos < 0 do target = min(target, 0)
	k := math.ceil((target - e.tick_pos) / e.tpf - 1e-9)
	if k < 1 do return 1
	if k > 1 << 30 do return 1 << 30
	return int(k)
}

@(private = "file")
handle_event :: proc "contextless" (e: ^Engine, ev: ^Engine_Event, t0: i64, n: int, pending_acks: ^[16]u64, n_acks: ^int) {
	switch ev.kind {
	case .None:
	case .Trigger:
		pad := ev.pad
		if pad < 0 || int(pad) >= NUM_PADS do return
		if ev.t_read != 0 {
			h := e.lat_head
			e.lat_ring[h % LAT_RING] = Lat_Sample{ev.t_read, ev.t_queued, t0}
			sync.atomic_store_explicit(&e.lat_head, h + 1, .Release)
		}
		trigger_pad(e, pad, ev.vel)
		if e.rec && e.playing && e.tick_pos >= 0 && e.pattern != nil {
			// line the hit up with what the player heard
			age := ev.t_read != 0 ? f64(t0 - ev.t_read) * SAMPLE_RATE / 1e9 : 0
			hit := e.tick_pos - (age + f64(e.out_latency)) * e.tpf
			length := e.pattern.length
			q := f64(quantize_tick(hit, e.quantize))
			loop := e.loop_count
			if q < 0 {
				q += length
				loop -= 1
			}
			if q >= length {
				q -= length
				loop += 1
			}
			tick := i32(q)
			ret_push(e, Ret_Event{kind = .Rec_Note, pad = pad, vel = ev.vel, tick = tick})
			// rounded forward into the part not played yet: don't play it twice
			if (loop == e.loop_count && q > e.tick_pos) || loop > e.loop_count {
				add_suppress(e, pad, tick, loop)
			}
		}
	case .Release:
		if ev.pad >= 0 && int(ev.pad) < NUM_PADS do release_pad(e, ev.pad)
	case .Set_Pad:
		if ev.pad >= 0 && int(ev.pad) < NUM_PADS do e.pads[ev.pad].params = ev.params
	case .Set_Sample:
		if ev.pad >= 0 && int(ev.pad) < NUM_PADS {
			// voices still reading the old sample must finish inside this callback
			fade_voices_of_pad(e, ev.pad, 1 / f32(max(n, 1)))
			e.pads[ev.pad].sample = (^Sample)(ev.ptr)
			e.pads[ev.pad].params = ev.params
		}
	case .Play:
		if !e.playing {
			e.playing = true
			e.loop_count = 0
			e.n_suppress = 0
			e.tick_pos = ev.flag ? -f64(TICKS_PER_BAR) : 0
			e.metro_next = math.ceil(e.tick_pos / PPQN) * PPQN
			seq_reset_index(e)
			e.next_ev = 0
		}
	case .Stop:
		e.playing = false
		e.tick_pos = 0
		e.n_suppress = 0
	case .Set_Pattern:
		e.pattern = (^Play_Pattern)(ev.ptr)
		if e.pattern != nil && e.tick_pos >= e.pattern.length do e.tick_pos = math.mod(e.tick_pos, e.pattern.length)
		seq_reset_index(e)
		if e.pattern != nil && !e.playing do e.next_ev = 0
	case .Set_Tempo:
		engine_set_bpm_direct(e, clamp(ev.f, 20, 300))
	case .Rec:
		e.rec = ev.flag
	case .Quantize:
		e.quantize = Quantize(clamp(int(ev.pad), 0, int(max(Quantize))))
	case .Metro:
		e.metro_on = ev.flag
		e.metro_vol = f32(ev.f)
		e.metro_next = math.ceil(e.tick_pos / PPQN) * PPQN
	case .Stop_All:
		for &v in e.voices {
			if v.state != .Off {
				v.state = .Kill
				v.rel_dec = max(v.rel_dec, 1 / f32(max(n, 1)))
			}
		}
	case .Erase:
		if ev.pad >= 0 && int(ev.pad) < NUM_PADS {
			if ev.flag {
				e.erase_until[ev.pad] = ev.f > 0 ? e.clock + u64(ev.f) : max(u64)
			} else {
				e.erase_until[ev.pad] = 0
			}
		}
	case .Master:
		e.master_gain = f32(ev.f)
	case .Barrier:
		if n_acks^ < 16 {
			pending_acks[n_acks^] = ev.seq
			n_acks^ += 1
		}
	case .Preview:
		p := PAD_DEFAULTS
		p.vel_sens = 0
		start_voice(e, -2, (^Sample)(ev.ptr), p, 127, 0.9)
	case .Locate:
		e.tick_pos = ev.f
		seq_reset_index(e)
		e.metro_next = math.ceil(e.tick_pos / PPQN) * PPQN
	}
}

// Rounds a tick to the nearest line of the quantize grid. Contextless so the
// audio thread can use it when recording.
quantize_tick :: proc "contextless" (tick: f64, q: Quantize) -> int {
	qt: f64 = 1
	switch q {
	case .Off: return int(math.round(tick))
	case .Q8: qt = PPQN / 2
	case .Q16: qt = PPQN / 4
	case .Q16T: qt = PPQN / 6
	case .Q32: qt = PPQN / 8
	}
	return int(math.round(tick / qt) * qt)
}

@(private = "file")
render_voices :: proc "contextless" (e: ^Engine, out: []f32, f0, f1: int) {
	for &v in e.voices {
		if v.state == .Off do continue
		s := v.sample
		d := s.data
		last := s.frames - 1
		f := f0
		for f < f1 {
			// fast path: unity pitch, steady envelope, integer position
			if v.state == .Sustain && v.step == 1 && !v.loop && v.pos == math.floor(v.pos) {
				ip := int(v.pos)
				m := min(f1 - f, int(v.hi) - ip)
				if m <= 0 do break
				gl := v.gl * v.env
				gr := v.gr * v.env
				g := #simd[4]f32{gl, gr, gl, gr}
				k := 0
				for ; k + 2 <= m; k += 2 {
					src := intrinsics.unaligned_load((^#simd[4]f32)(&d[(ip + k) * 2]))
					dst := (^#simd[4]f32)(&out[(f + k) * 2])
					intrinsics.unaligned_store(dst, intrinsics.unaligned_load(dst) + src * g)
				}
				for ; k < m; k += 1 {
					out[(f + k) * 2] += d[(ip + k) * 2] * gl
					out[(f + k) * 2 + 1] += d[(ip + k) * 2 + 1] * gr
				}
				v.pos += f64(m)
				f += m
				if v.pos >= v.hi do v.state = .Off
				continue
			}
			// general path
			switch v.state {
			case .Attack:
				v.env += v.att_inc
				if v.env >= 1 {
					v.env = 1
					v.state = .Sustain
				}
			case .Release, .Kill:
				v.env -= v.rel_dec
				if v.env <= 0 {
					v.env = 0
					v.state = .Off
				}
			case .Sustain, .Off:
			}
			if v.state == .Off do break
			ip := int(v.pos)
			fr := f32(v.pos - f64(ip))
			ip = clamp(ip, 0, last)
			i1 := min(ip + 1, last)
			l := d[ip * 2] + (d[i1 * 2] - d[ip * 2]) * fr
			r := d[ip * 2 + 1] + (d[i1 * 2 + 1] - d[ip * 2 + 1]) * fr
			out[f * 2] += l * v.gl * v.env
			out[f * 2 + 1] += r * v.gr * v.env
			v.pos += v.step
			if v.pos >= v.hi || v.pos < v.lo {
				if v.loop {
					span := v.hi - v.lo
					if v.step > 0 {
						v.pos -= span
					} else {
						v.pos += span
					}
				} else {
					v.state = .Off
				}
			}
			f += 1
		}
	}
}

@(private = "file")
soft_clip :: #force_inline proc "contextless" (x: f32) -> f32 {
	T :: 0.9
	a := abs(x)
	if a <= T do return x
	y := T + (1 - T) * math.tanh((a - T) / (1 - T))
	return x < 0 ? -y : y
}

// Processes n stereo frames into out (interleaved, len >= n*2).
engine_process :: proc "contextless" (e: ^Engine, out: []f32, n: int) {
	t0 := now_ns()
	// lateness check (possible xrun)
	if e.last_cb_ns != 0 && e.stat_frames > 0 {
		gap := t0 - e.last_cb_ns
		expect := i64(e.stat_frames) * 1_000_000_000 / SAMPLE_RATE
		if gap > expect * 2 + 1_000_000 do e.stat_late += 1
	}
	e.last_cb_ns = t0

	acks: [16]u64
	n_acks := 0
	for {
		ev, ok := spsc_pop(&e.q_input)
		if !ok do break
		handle_event(e, &ev, t0, n, &acks, &n_acks)
	}
	for {
		ev, ok := spsc_pop(&e.q_midi)
		if !ok do break
		handle_event(e, &ev, t0, n, &acks, &n_acks)
	}
	for {
		ev, ok := spsc_pop(&e.q_main)
		if !ok do break
		handle_event(e, &ev, t0, n, &acks, &n_acks)
	}

	for i in 0 ..< n * 2 do out[i] = 0

	frame := 0
	for frame < n {
		if e.playing do seq_fire_due(e)
		k := n - frame
		if e.playing do k = min(k, seq_frames_until_next(e))
		render_voices(e, out, frame, frame + k)
		if e.playing do e.tick_pos += f64(k) * e.tpf
		e.clock += u64(k)
		frame += k
	}

	// master, meters, scope
	pl, pr: f32
	g := e.master_gain
	for i in 0 ..< n {
		l := soft_clip(out[i * 2] * g)
		r := soft_clip(out[i * 2 + 1] * g)
		out[i * 2] = l
		out[i * 2 + 1] = r
		pl = max(pl, abs(l))
		pr = max(pr, abs(r))
		scope_write(&e.scope, (l + r) * 0.5)
	}
	cur_l := transmute(f32)sync.atomic_load_explicit(&e.pub_peak_l, .Relaxed)
	cur_r := transmute(f32)sync.atomic_load_explicit(&e.pub_peak_r, .Relaxed)
	sync.atomic_store_explicit(&e.pub_peak_l, transmute(u32)max(cur_l, pl), .Relaxed)
	sync.atomic_store_explicit(&e.pub_peak_r, transmute(u32)max(cur_r, pr), .Relaxed)

	active: i32 = 0
	for &v, i in e.voices {
		val: u64 = 0
		if v.state != .Off && v.pad >= 0 {
			env := u64(clamp(v.env, 0, 1) * 255)
			val = env << 56 | u64(v.pad + 1) << 48 | (u64(max(v.pos, 0)) & 0xFFFF_FFFF_FFFF)
			active += 1
		}
		sync.atomic_store_explicit(&e.pub_voices[i], val, .Relaxed)
	}
	sync.atomic_store_explicit(&e.pub_active, active, .Relaxed)
	sync.atomic_store_explicit(&e.pub_tick, transmute(u64)e.tick_pos, .Relaxed)
	sync.atomic_store_explicit(&e.pub_playing, e.playing, .Relaxed)
	sync.atomic_store_explicit(&e.pub_rec, e.rec, .Relaxed)

	for i in 0 ..< n_acks do ret_push(e, Ret_Event{kind = .Ack, seq = acks[i]})

	// stats
	dt := u64(max(now_ns() - t0, 0))
	e.stat_calls += 1
	e.stat_ns_sum += dt
	if dt > sync.atomic_load_explicit(&e.stat_ns_max, .Relaxed) do sync.atomic_store_explicit(&e.stat_ns_max, dt, .Relaxed)
	if n > 0 && dt > u64(n) * 1_000_000_000 / SAMPLE_RATE do e.stat_overruns += 1
	e.stat_frames = u64(n)
}

// ---------------------------------------------------------------- UI helpers (main thread)

engine_take_peaks :: proc(e: ^Engine) -> (l, r: f32) {
	l = transmute(f32)sync.atomic_exchange(&e.pub_peak_l, 0)
	r = transmute(f32)sync.atomic_exchange(&e.pub_peak_r, 0)
	return
}

engine_tick :: proc(e: ^Engine) -> f64 {
	return transmute(f64)sync.atomic_load_explicit(&e.pub_tick, .Relaxed)
}

Voice_View :: struct {
	pad: int,
	pos: int,
	env: f32,
}

engine_voices :: proc(e: ^Engine, out: []Voice_View) -> int {
	n := 0
	for i in 0 ..< MAX_VOICES {
		v := sync.atomic_load_explicit(&e.pub_voices[i], .Relaxed)
		if v == 0 || n >= len(out) do continue
		out[n] = Voice_View{int((v >> 48) & 0xFF) - 1, int(v & 0xFFFF_FFFF_FFFF), f32(v >> 56) / 255}
		n += 1
	}
	return n
}
