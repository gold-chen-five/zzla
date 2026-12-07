package zzla

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

// ---------------------------------------------------------------- recipe model

Src_Kind :: enum { Osc, Noise, FM, Crackle }
Osc_Wave :: enum { Sine, Tri, Square, Saw }
Filter_Kind :: enum { None, LP, HP, BP }

Layer :: struct {
	src:        Src_Kind,
	wave:       Osc_Wave,
	pink:       bool,
	// pitch (Osc): p0 -> p1 over p_time with p_curve
	p0, p1:     f32,
	p_curve:    f32,
	p_time:     f32, // ms
	// fm
	fm_mod:     f32,
	fm_index:   f32,
	// crackle
	density:    f32,
	// filter
	filt:       Filter_Kind,
	f0, f1:     f32,
	q:          f32,
	f_time:     f32, // ms, 0 = static
	// amp envelope
	attack:     f32, // ms
	decay:      f32, // ms
	a_curve:    f32,
	gate:       f32, // ms, > 0 -> gate mode
	delay:      f32, // ms
	gain_db:    f32,
}

Lofi :: struct {
	bits:     f32, // 0 = off
	rate:     f32, // Hz, 0 = off
	saturate: f32, // 0..1
	lowpass:  f32, // Hz, 0 = off
	wow:      f32, // 0..1
	noise_db: f32, // -120 = off
}

LOFI_OFF :: Lofi{bits = 0, rate = 0, saturate = 0, lowpass = 0, wow = 0, noise_db = -120}

Lofi_Set :: bit_set[enum { Bits, Rate, Saturate, Lowpass, Wow, Noise }]

Recipe :: struct {
	name:      string,
	line:      int,
	length:    f32, // ms, 0 = auto
	drive:     f32,
	gain_db:   f32,
	loop:      bool,
	layers:    [4]Layer,
	n_layers:  int,
	lofi:      Lofi,     // only fields in lofi_set override the kit
	lofi_set:  Lofi_Set,
}

layer_default :: proc() -> Layer {
	return Layer{
		src = .Osc, wave = .Sine, p0 = 220, p1 = 220, p_curve = 0.5, p_time = 0,
		q = 0.707, attack = 0.3, decay = 300, a_curve = 0.7, gain_db = 0,
	}
}

// ---------------------------------------------------------------- recipe parsing

@(private = "file")
Tok :: struct {
	toks: []string,
	i:    int,
}

@(private = "file")
tok_next :: proc(t: ^Tok) -> (string, bool) {
	if t.i >= len(t.toks) do return "", false
	s := t.toks[t.i]
	t.i += 1
	return s, true
}

@(private = "file")
tok_peek :: proc(t: ^Tok) -> string {
	if t.i >= len(t.toks) do return ""
	return t.toks[t.i]
}

// "110Hz->42Hz" or "110Hz" -> (a, b)
@(private = "file")
parse_range_hz :: proc(s: string) -> (a, b: f32, is_range: bool, ok: bool) {
	if i := strings.index(s, "->"); i >= 0 {
		x, ok1 := parse_hz(s[:i])
		y, ok2 := parse_hz(s[i + 2:])
		return x, y, true, ok1 && ok2
	}
	x, ok1 := parse_hz(s)
	return x, x, false, ok1
}

@(private = "file")
is_clause_word :: proc(w: string) -> bool {
	switch w {
	case "pitch", "lp", "hp", "bp", "amp", "delay", "gain": return true
	}
	return false
}

// Parses one "layerN = ..." value.
parse_layer :: proc(value: string) -> (L: Layer, err: string) {
	L = layer_default()
	// normalise "a -> b" into "a->b"
	v, _ := strings.replace_all(value, " -> ", "->", context.temp_allocator)
	v, _ = strings.replace_all(v, " ->", "->", context.temp_allocator)
	v, _ = strings.replace_all(v, "-> ", "->", context.temp_allocator)
	fields := strings.fields(v, context.temp_allocator)
	t := Tok{fields, 0}

	src, ok := tok_next(&t)
	if !ok do return L, "empty layer (expected: osc | noise | fm | crackle)"
	switch strings.to_lower(src, context.temp_allocator) {
	case "osc":
		L.src = .Osc
		w, _ := tok_next(&t)
		switch strings.to_lower(w, context.temp_allocator) {
		case "sine": L.wave = .Sine
		case "tri", "triangle": L.wave = .Tri
		case "square", "sq": L.wave = .Square
		case "saw": L.wave = .Saw
		case: return L, fmt.tprintf("osc: unknown wave '%s' (expected sine|tri|square|saw)", w)
		}
		// optional bare pitch: "osc sine 220Hz"
		if p := tok_peek(&t); p != "" && !is_clause_word(p) {
			a, b, _, pok := parse_range_hz(p)
			if pok {
				L.p0, L.p1 = a, b
				t.i += 1
			}
		}
	case "noise":
		L.src = .Noise
		if p := tok_peek(&t); p == "white" || p == "pink" {
			L.pink = p == "pink"
			t.i += 1
		}
	case "fm":
		L.src = .FM
		cs, _ := tok_next(&t)
		ms, _ := tok_next(&t)
		is, _ := tok_next(&t)
		c, ok1 := parse_hz(cs)
		m, ok2 := parse_hz(ms)
		idx, ok3 := strconv.parse_f32(is)
		if !ok1 || !ok2 || !ok3 do return L, "fm: expected 'fm <carrierHz> <modHz> <index>'"
		L.p0, L.p1 = c, c
		L.fm_mod = m
		L.fm_index = idx
	case "crackle":
		L.src = .Crackle
		ds, _ := tok_next(&t)
		d, dok := parse_plain(ds)
		if !dok do return L, "crackle: expected 'crackle <clicks-per-second>'"
		L.density = d
	case:
		return L, fmt.tprintf("unknown source '%s' (expected osc | noise | fm | crackle)", src)
	}

	clause := ""
	for {
		w, more := tok_next(&t)
		if !more do break
		lw := strings.to_lower(w, context.temp_allocator)
		switch lw {
		case "pitch":
			clause = "pitch"
			ps, _ := tok_next(&t)
			a, b, _, pok := parse_range_hz(ps)
			if !pok do return L, fmt.tprintf("pitch: bad value '%s' (expected e.g. 110Hz or 110Hz->42Hz)", ps)
			L.p0, L.p1 = a, b
		case "lp", "hp", "bp":
			clause = "filter"
			L.filt = lw == "lp" ? .LP : (lw == "hp" ? .HP : .BP)
			fs, _ := tok_next(&t)
			a, b, rng, fok := parse_range_hz(fs)
			if !fok do return L, fmt.tprintf("%s: bad cutoff '%s'", lw, fs)
			L.f0, L.f1 = a, b
			if rng && L.f_time == 0 do L.f_time = 50
		case "env":
			if clause != "filter" do return L, "'env' must follow a filter (lp/hp/bp)"
			es, _ := tok_next(&t)
			a, b, _, eok := parse_range_hz(es)
			if !eok do return L, fmt.tprintf("env: bad value '%s' (expected e.g. 8000Hz->800Hz)", es)
			L.f0, L.f1 = a, b
			if L.f_time == 0 do L.f_time = 50
		case "q":
			if clause != "filter" do return L, "'q' must follow a filter (lp/hp/bp)"
			qs, _ := tok_next(&t)
			q, qok := parse_plain(qs)
			if !qok || q < 0.1 || q > 20 do return L, fmt.tprintf("q: bad value '%s' (0.1..20)", qs)
			L.q = q
		case "amp":
			clause = "amp"
		case "attack":
			if clause != "amp" do return L, "'attack' must follow 'amp'"
			s, _ := tok_next(&t)
			ms, mok := parse_ms(s)
			if !mok do return L, fmt.tprintf("attack: bad time '%s'", s)
			L.attack = ms
		case "decay":
			if clause != "amp" do return L, "'decay' must follow 'amp'"
			s, _ := tok_next(&t)
			ms, mok := parse_ms(s)
			if !mok || ms <= 0 do return L, fmt.tprintf("decay: bad time '%s'", s)
			L.decay = ms
		case "gate":
			if clause != "amp" do return L, "'gate' must follow 'amp'"
			s, _ := tok_next(&t)
			ms, mok := parse_ms(s)
			if !mok || ms <= 0 do return L, fmt.tprintf("gate: bad time '%s'", s)
			L.gate = ms
		case "curve":
			s, _ := tok_next(&t)
			c, cok := parse_plain(s)
			if !cok || c < 0 || c > 1 do return L, fmt.tprintf("curve: bad value '%s' (0..1)", s)
			switch clause {
			case "pitch": L.p_curve = c
			case "amp":   L.a_curve = c
			case: return L, "'curve' must follow 'pitch' or 'amp'"
			}
		case "time":
			s, _ := tok_next(&t)
			ms, mok := parse_ms(s)
			if !mok do return L, fmt.tprintf("time: bad value '%s'", s)
			switch clause {
			case "pitch":  L.p_time = ms
			case "filter": L.f_time = ms
			case: return L, "'time' must follow 'pitch' or a filter"
			}
		case "delay":
			s, _ := tok_next(&t)
			ms, mok := parse_ms(s)
			if !mok || ms < 0 do return L, fmt.tprintf("delay: bad time '%s'", s)
			L.delay = ms
		case "gain":
			s, _ := tok_next(&t)
			db, dok := parse_db(s)
			if !dok do return L, fmt.tprintf("gain: bad value '%s' (e.g. -6dB)", s)
			L.gain_db = db
		case:
			return L, fmt.tprintf("unknown word '%s' (expected pitch | lp | hp | bp | q | env | amp | attack | decay | gate | curve | time | delay | gain)", w)
		}
	}
	if L.src == .Osc && L.p_time == 0 && L.p0 != L.p1 do L.p_time = 50
	return L, ""
}

// applies a lofi key to a Lofi struct; returns false if key unknown
lofi_apply_key :: proc(lf: ^Lofi, set: ^Lofi_Set, key, value: string) -> (known: bool, err: string) {
	switch strings.to_lower(key, context.temp_allocator) {
	case "bits":
		if b, ok := parse_bool(value); ok && !b { lf.bits = 0; set^ += {.Bits}; return true, "" }
		v, ok := parse_plain(value)
		if !ok || v < 2 || v > 24 do return true, "bits: expected 2..24 or off"
		lf.bits = v; set^ += {.Bits}
	case "rate":
		if b, ok := parse_bool(value); ok && !b { lf.rate = 0; set^ += {.Rate}; return true, "" }
		v, ok := parse_hz(value)
		if !ok || v < 1000 || v > 48000 do return true, "rate: expected 1000..48000 Hz or off"
		lf.rate = v; set^ += {.Rate}
	case "saturate":
		v, ok := parse_plain(value)
		if !ok || v < 0 || v > 1 do return true, "saturate: expected 0..1"
		lf.saturate = v; set^ += {.Saturate}
	case "lowpass":
		if b, ok := parse_bool(value); ok && !b { lf.lowpass = 0; set^ += {.Lowpass}; return true, "" }
		v, ok := parse_hz(value)
		if !ok || v < 100 || v > 24000 do return true, "lowpass: expected 100..24000 Hz or off"
		lf.lowpass = v; set^ += {.Lowpass}
	case "wow":
		v, ok := parse_plain(value)
		if !ok || v < 0 || v > 1 do return true, "wow: expected 0..1"
		lf.wow = v; set^ += {.Wow}
	case "noise":
		if b, ok := parse_bool(value); ok && !b { lf.noise_db = -120; set^ += {.Noise}; return true, "" }
		v, ok := parse_db(value)
		if !ok || v > -10 do return true, "noise: expected dBFS below -10 (e.g. -54) or off"
		lf.noise_db = v; set^ += {.Noise}
	case:
		return false, ""
	}
	return true, ""
}

lofi_merge :: proc(base: Lofi, over: Lofi, set: Lofi_Set) -> Lofi {
	r := base
	if .Bits in set do r.bits = over.bits
	if .Rate in set do r.rate = over.rate
	if .Saturate in set do r.saturate = over.saturate
	if .Lowpass in set do r.lowpass = over.lowpass
	if .Wow in set do r.wow = over.wow
	if .Noise in set do r.noise_db = over.noise_db
	return r
}

// ---------------------------------------------------------------- DSP helpers

Biquad :: struct {
	b0, b1, b2, a1, a2: f32,
	z1, z2:             f32,
}

biquad_set :: proc(bq: ^Biquad, kind: Filter_Kind, freq, q: f32) {
	f := clampf(freq, 10, SAMPLE_RATE * 0.49)
	w0 := 2 * math.PI * f / SAMPLE_RATE
	cw := math.cos(w0)
	sw := math.sin(w0)
	alpha := sw / (2 * max(q, 0.05))
	b0, b1, b2, a0, a1, a2: f32
	switch kind {
	case .LP:
		b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
	case .HP:
		b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
	case .BP:
		b0 = alpha; b1 = 0; b2 = -alpha
	case .None:
		bq.b0 = 1; bq.b1 = 0; bq.b2 = 0; bq.a1 = 0; bq.a2 = 0
		return
	}
	a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
	bq.b0 = b0 / a0; bq.b1 = b1 / a0; bq.b2 = b2 / a0
	bq.a1 = a1 / a0; bq.a2 = a2 / a0
}

biquad_run :: #force_inline proc "contextless" (bq: ^Biquad, x: f32) -> f32 {
	y := bq.b0 * x + bq.z1
	bq.z1 = bq.b1 * x - bq.a1 * y + bq.z2
	bq.z2 = bq.b2 * x - bq.a2 * y
	return y
}

// 1 at x=0 falling to 0 at x=1; curve 0 = linear, 1 = strongly exponential
env_fall :: #force_inline proc "contextless" (x, curve: f32) -> f32 {
	if x >= 1 do return 0
	if x <= 0 do return 1
	lin := 1 - x
	expo := math.exp(-6.9 * x) * (1 - x) // reaches exactly 0 at x=1
	return lerpf(lin, expo, curve)
}

// ---------------------------------------------------------------- rendering

recipe_length_frames :: proc(r: ^Recipe) -> int {
	if r.length > 0 do return int(r.length * SAMPLE_RATE / 1000)
	ms: f32 = 50
	for i in 0 ..< r.n_layers {
		L := &r.layers[i]
		end := L.delay + L.attack + (L.gate > 0 ? L.gate + 15 : L.decay)
		ms = max(ms, end)
	}
	return int((ms + 10) * SAMPLE_RATE / 1000)
}

@(private = "file")
render_layer :: proc(L: ^Layer, out: []f32, rng: ^Rng) {
	n := len(out)
	start := int(L.delay * SAMPLE_RATE / 1000)
	if start >= n do return
	phase: f64 = 0
	mphase: f64 = 0
	pink_b: [7]f32
	bq: Biquad
	if L.filt != .None do biquad_set(&bq, L.filt, L.f0, L.q)
	g := db_to_lin(L.gain_db)
	attack_f := max(L.attack * SAMPLE_RATE / 1000, 1)
	decay_f := max(L.decay * SAMPLE_RATE / 1000, 1)
	gate_f := L.gate * SAMPLE_RATE / 1000
	ptime_f := max(L.p_time * SAMPLE_RATE / 1000, 1)
	ftime_f := max(L.f_time * SAMPLE_RATE / 1000, 1)
	crackle_v: f32 = 0
	for i in start ..< n {
		t := f32(i - start)
		// amplitude envelope
		env: f32
		if t < attack_f {
			env = t / attack_f
		} else if L.gate > 0 {
			rel_f: f32 = SAMPLE_RATE * 0.012
			tg := t - attack_f
			if tg < gate_f {
				env = 1
			} else {
				env = 1 - (tg - gate_f) / rel_f
				if env <= 0 do break
			}
		} else {
			x := (t - attack_f) / decay_f
			if x >= 1 do break
			env = env_fall(x, L.a_curve)
		}

		// source
		s: f32
		switch L.src {
		case .Osc, .FM:
			freq := L.p1
			if L.p0 != L.p1 {
				x := t / ptime_f
				k := env_fall(x, L.p_curve)
				freq = L.p1 + (L.p0 - L.p1) * k
			}
			if L.src == .FM {
				mphase += f64(L.fm_mod) / SAMPLE_RATE
				mod := math.sin(2 * math.PI * mphase) * f64(L.fm_index * env)
				phase += f64(freq) / SAMPLE_RATE
				s = f32(math.sin(2 * math.PI * phase + mod))
			} else {
				phase += f64(freq) / SAMPLE_RATE
				ph := phase - math.floor(phase)
				switch L.wave {
				case .Sine:   s = f32(math.sin(2 * math.PI * phase))
				case .Tri:    s = f32(4 * abs(ph - 0.5) - 1)
				case .Square: s = ph < 0.5 ? 0.8 : -0.8
				case .Saw:    s = f32(2 * ph - 1) * 0.8
				}
			}
		case .Noise:
			w := rng_bi(rng)
			if L.pink {
				// Paul Kellet's refined pink filter
				pink_b[0] = 0.99886 * pink_b[0] + w * 0.0555179
				pink_b[1] = 0.99332 * pink_b[1] + w * 0.0750759
				pink_b[2] = 0.96900 * pink_b[2] + w * 0.1538520
				pink_b[3] = 0.86650 * pink_b[3] + w * 0.3104856
				pink_b[4] = 0.55000 * pink_b[4] + w * 0.5329522
				pink_b[5] = -0.7616 * pink_b[5] - w * 0.0168980
				s = (pink_b[0] + pink_b[1] + pink_b[2] + pink_b[3] + pink_b[4] + pink_b[5] + pink_b[6] + w * 0.5362) * 0.11
				pink_b[6] = w * 0.115926
			} else {
				s = w
			}
		case .Crackle:
			if rng_uni(rng) < L.density / SAMPLE_RATE {
				amp := 0.25 + 0.75 * rng_uni(rng) * rng_uni(rng)
				crackle_v = rng_bi(rng) < 0 ? -amp : amp
			}
			s = crackle_v
			crackle_v *= 0.55
		}

		// filter (with optional cutoff sweep, coefficients updated every 32 samples)
		if L.filt != .None {
			if L.f0 != L.f1 && (i - start) % 32 == 0 {
				x := min(t / ftime_f, 1)
				f := L.f0 * math.pow(L.f1 / L.f0, x)
				biquad_set(&bq, L.filt, f, L.q)
			}
			s = biquad_run(&bq, s)
		}
		out[i] += s * env * g
	}
}

// Renders a recipe through the lofi chain into a new Sample.
synth_render :: proc(r: ^Recipe, kit_lofi: Lofi, seed: u64, name: string) -> ^Sample {
	n := recipe_length_frames(r)
	mono := make([]f32, n)
	defer delete(mono)
	base_seed := seed ~ fnv1a(r.name)
	for li in 0 ..< r.n_layers {
		rng := rng_make(base_seed + u64(li) * 7919)
		render_layer(&r.layers[li], mono, &rng)
	}

	// drive (normalised tanh)
	if r.drive > 0 {
		k := 1 + r.drive * 6
		norm := 1 / math.tanh(k)
		for &v in mono do v = math.tanh(v * k) * norm
	}

	lf := lofi_merge(kit_lofi, r.lofi, r.lofi_set)
	rng := rng_make(base_seed ~ 0xABCDEF)

	// sample-rate reduction (sample & hold)
	if lf.rate > 0 && lf.rate < SAMPLE_RATE {
		step := f64(lf.rate) / SAMPLE_RATE
		acc: f64 = 1
		held: f32 = 0
		for &v in mono {
			acc += step
			if acc >= 1 {
				acc -= 1
				held = v
			}
			v = held
		}
	}
	// bit reduction (pre-normalised so that quantisation is relative to the sound)
	if lf.bits > 0 {
		pk: f32 = 0
		for v in mono do pk = max(pk, abs(v))
		if pk > 1e-6 {
			q := math.pow(2, lf.bits - 1)
			for &v in mono do v = math.round(v / pk * q) / q * pk
		}
	}
	// tape saturation
	if lf.saturate > 0 {
		pk: f32 = 0
		for v in mono do pk = max(pk, abs(v))
		if pk > 1e-6 {
			k := 1 + lf.saturate * 3
			norm := 1 / math.tanh(k)
			for &v in mono {
				x := v / pk
				// slight asymmetry gives the even harmonics of tape
				y := math.tanh(k * (x + 0.08 * lf.saturate * x * x)) * norm
				v = y * pk
			}
		}
	}
	// lowpass (2 cascaded biquads = 24 dB/oct)
	if lf.lowpass > 0 && lf.lowpass < SAMPLE_RATE / 2 {
		b1, b2: Biquad
		biquad_set(&b1, .LP, lf.lowpass, 0.54)
		biquad_set(&b2, .LP, lf.lowpass, 1.31)
		for &v in mono do v = biquad_run(&b2, biquad_run(&b1, v))
	}
	// wow: slowly modulated read position
	if lf.wow > 0 {
		src := make([]f32, n)
		defer delete(src)
		copy(src, mono)
		depth := f64(lf.wow) * 0.0025 * SAMPLE_RATE // up to 2.5 ms
		rate := 0.6 + f64(rng_uni(&rng)) * 0.5
		ph0 := f64(rng_uni(&rng)) * 2 * math.PI
		for i in 0 ..< n {
			off := depth * (1 + math.sin(ph0 + 2 * math.PI * rate * f64(i) / SAMPLE_RATE)) * 0.5
			p := f64(i) - off
			if p < 0 do p = 0
			i0 := int(p)
			fr := f32(p - f64(i0))
			a := src[min(i0, n - 1)]
			b := src[min(i0 + 1, n - 1)]
			mono[i] = a + (b - a) * fr
		}
	}
	// DC blocker (the asymmetric saturation adds a little offset)
	{
		R :: 0.9995
		x1, y1: f32
		for &v in mono {
			y := v - x1 + R * y1
			x1 = v
			y1 = y
			v = y
		}
	}
	// normalise to -1 dBFS, then apply the recipe gain
	pk: f32 = 0
	for v in mono do pk = max(pk, abs(v))
	if pk > 1e-9 {
		g := db_to_lin(-1) / pk * db_to_lin(r.gain_db)
		for &v in mono do v *= g
	}
	// tape hiss that follows the sound
	if lf.noise_db > -110 {
		hiss := db_to_lin(lf.noise_db)
		envf: f32 = 0
		rel := f32(math.exp(-1 / (0.06 * f64(SAMPLE_RATE))))
		ref := db_to_lin(-1) * db_to_lin(r.gain_db)
		lp: f32 = 0
		for &v in mono {
			a := abs(v)
			envf = a > envf ? a : envf * rel
			w := rng_bi(&rng)
			lp = lp + 0.35 * (w - lp)
			v += lp * hiss * clampf(envf / max(ref, 1e-6) * 2, 0, 1)
		}
	}
	// loopable sounds: crossfade the tail into the head
	if r.loop && n > SAMPLE_RATE / 5 {
		xf := SAMPLE_RATE / 10
		for i in 0 ..< xf {
			g := f32(i) / f32(xf)
			mono[i] = mono[i] * g + mono[n - xf + i] * (1 - g)
		}
		n2 := n - xf
		s := sample_make(n2, name)
		for i in 0 ..< n2 {
			s.data[i * 2] = mono[i]
			s.data[i * 2 + 1] = mono[i]
		}
		sample_finalize(s)
		return s
	}
	// short fade-out so nothing ends with a click
	fo := min(n, SAMPLE_RATE / 500)
	for i in 0 ..< fo do mono[n - 1 - i] *= f32(i) / f32(fo)

	s := sample_make(n, name)
	for i in 0 ..< n {
		s.data[i * 2] = mono[i]
		s.data[i * 2 + 1] = mono[i]
	}
	sample_finalize(s)
	return s
}
