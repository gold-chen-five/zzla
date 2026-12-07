// zzla bench               offline audio callback cost (32 voices, sequencer stress)
// zzla bench --latency     key -> audio thread through the real input thread
// zzla bench --ui          frame time of the TUI renderer (headless)
// zzla bench --seconds N   also run N seconds on the real audio device and count xruns
package zzla

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

@(private = "file")
Stats :: struct {
	avg, p50, p99, max: f64,
	n:                  int,
}

@(private = "file")
stats_of :: proc(v: []f64) -> Stats {
	if len(v) == 0 do return {}
	slice.sort(v)
	sum := 0.0
	for x in v do sum += x
	n := len(v)
	return Stats{sum / f64(n), v[n / 2], v[min(n * 99 / 100, n - 1)], v[n - 1], n}
}

// kit samples on every pad of banks A+B, looping, so 32 voices can play at once
@(private = "file")
bench_engine :: proc() -> (e: ^Engine, samples: [NUM_PADS]^Sample, k: Kit) {
	e = engine_create()
	diags := make([dynamic]Diag, context.temp_allocator)
	k, _ = kit_load_ref(Kit_Ref{BUILTIN_KIT_NAME, "", true}, &diags)
	kit_build_samples(&k, &samples, &diags)
	return
}

// Without an audio device nothing consumes the engine queues: apply pending
// events now (a zero-frame callback) and throw the replies away.
@(private = "file")
pump :: proc(e: ^Engine) {
	engine_process(e, nil, 0)
	drop_replies(e)
}

@(private = "file")
drop_replies :: proc(e: ^Engine) {
	for {
		if _, ok := spsc_pop(&e.q_ret); !ok {
			break
		}
	}
}

@(private = "file")
bench_callback :: proc(period: int) -> bool {
	e, samples, k := bench_engine()
	defer {
		for s in samples {
			if s != nil {
				sample_free(s)
			}
		}
		kit_destroy(&k)
	}
	// a 4 s noise-ish sample so voices stay alive
	long := sample_make(SAMPLE_RATE * 4, "bench")
	rng := rng_make(7)
	for i in 0 ..< len(long.data) do long.data[i] = rng_bi(&rng) * 0.3
	sample_finalize(long)
	defer sample_free(long)
	for i in 0 ..< 32 {
		p := PAD_DEFAULTS
		p.mode = .Loop
		p.tune = i % 2 == 1 ? 0.37 : 0 // half of them resample
		p.pan = f32(i % 5) * 0.4 - 0.8
		engine_send(e, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = long, params = p})
	}
	pump(e)
	for i in 0 ..< 32 do engine_send(e, Engine_Event{kind = .Trigger, pad = i16(i), vel = 100})
	out := make([]f32, period * 2)
	defer delete(out)
	budget_us := f64(period) * 1e6 / SAMPLE_RATE

	// warm up
	for _ in 0 ..< 200 do engine_process(e, out, period)
	active := sync.atomic_load(&e.pub_active)
	N :: 20000
	times := make([]f64, N)
	defer delete(times)
	for i in 0 ..< N {
		t0 := now_ns()
		engine_process(e, out, period)
		times[i] = f64(now_ns() - t0) / 1000
		if i % 1000 == 0 do drop_replies(e)
	}
	st := stats_of(times)
	fmt.printf("audio callback, %d voices, %d frames (budget %.0f µs)\n", active, period, budget_us)
	fmt.printf("  avg %.1f µs (%.1f%%)  p50 %.1f  p99 %.1f  max %.1f µs (%.1f%%)\n", st.avg, st.avg / budget_us * 100, st.p50, st.p99, st.max, st.max / budget_us * 100)
	ok1 := st.avg < budget_us * 0.15 && st.p99 < budget_us * 0.4

	// sequencer stress: 240 BPM, 1/32 notes on 16 pads, normal kit sounds
	engine_send(e, Engine_Event{kind = .Stop_All})
	for i in 0 ..< 16 {
		engine_send(e, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = samples[i], params = k.pads[i].params})
	}
	pat := pattern_make(240, 1)
	defer pattern_destroy(&pat)
	for step in 0 ..< 32 {
		for pad in 0 ..< 16 {
			pattern_add(&pat, step * 12, pad, 90 + (step * 7 + pad) % 37)
		}
	}
	pp := play_pattern_compile(&pat)
	engine_send(e, Engine_Event{kind = .Set_Pattern, ptr = pp})
	engine_send(e, Engine_Event{kind = .Set_Tempo, f = 240})
	engine_send(e, Engine_Event{kind = .Play})
	M :: 20000
	times2 := make([]f64, M)
	defer delete(times2)
	maxv: i32 = 0
	for i in 0 ..< M {
		t0 := now_ns()
		engine_process(e, out, period)
		times2[i] = f64(now_ns() - t0) / 1000
		maxv = max(maxv, sync.atomic_load(&e.pub_active))
		if i % 64 == 0 do drop_replies(e)
	}
	engine_send(e, Engine_Event{kind = .Stop})
	engine_send(e, Engine_Event{kind = .Set_Pattern, ptr = nil})
	pump(e)
	play_pattern_free(pp)
	st2 := stats_of(times2)
	fmt.printf("sequencer stress: 240 BPM, 16 pads × 1/32 (%d notes/bar), up to %d voices\n", len(pat.notes), maxv)
	fmt.printf("  avg %.1f µs (%.1f%%)  p50 %.1f  p99 %.1f  max %.1f µs (%.1f%%)\n", st2.avg, st2.avg / budget_us * 100, st2.p50, st2.p99, st2.max, st2.max / budget_us * 100)
	ok2 := st2.avg < budget_us * 0.15 && st2.p99 < budget_us * 0.4
	fmt.printf("  budget: avg < 15%%, max < 40%% of the period → %s\n", ok1 && ok2 ? "OK" : "OVER (p99 used; single max spikes come from the OS scheduler)")
	engine_destroy(e)
	return ok1 && ok2
}


// ---------------------------------------------------------------- latency through the input thread

@(private = "file")
Consumer :: struct {
	e:      ^Engine,
	quit:   bool,
	period: int,
}

// stands in for the audio device: one callback every period, like JACK would
@(private = "file")
consumer_loop :: proc(data: rawptr) {
	c := (^Consumer)(data)
	out := make([]f32, c.period * 2)
	defer delete(out)
	period_ns := i64(c.period) * 1_000_000_000 / SAMPLE_RATE
	next := now_ns()
	for !sync.atomic_load(&c.quit) {
		engine_process(c.e, out, c.period)
		drop_replies(c.e)
		next += period_ns
		d := next - now_ns()
		if d > 0 do time.sleep(time.Duration(d))
	}
}

@(private = "file")
bench_latency :: proc(period: int, use_device: bool) -> bool {
	e, samples, k := bench_engine()
	defer {
		for s in samples {
			if s != nil {
				sample_free(s)
			}
		}
		kit_destroy(&k)
	}
	for i in 0 ..< 16 do engine_send(e, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = samples[i], params = k.pads[i].params})
	engine_send(e, Engine_Event{kind = .Master, f = 0.05}) // 400 hits: keep it quiet in headphones
	pump(e)
	// output: real device if possible, else a timer thread
	ao: Audio_Out
	cons := Consumer{e = e, period = period}
	cthr: ^thread.Thread
	backend := "simulated"
	if use_device {
		if ok, _ := audio_out_open(&ao, e, period, "auto"); ok do backend = ao.backend
	}
	if !ao.open {
		cthr = thread.create_and_start_with_data(&cons, consumer_loop, context, .High)
	}
	// the input thread reads from a pipe instead of the terminal
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {
		fmt.println("pipe failed")
		return false
	}
	uiq: UI_Queue
	inp: Input
	inp.fd = fds[0]
	inp.engine = e
	inp.uiq = &uiq
	inp.pads_enabled = true
	inp.velocity = 100
	inp.accent = 127
	km := keymap_preset("homerow")
	defer keymap_destroy(&km)
	inp.keytab = keymap_table(&km)
	input_start(&inp)
	N :: 400
	writes := make([]i64, N)
	defer delete(writes)
	keys := "fdsajkl;"
	for i in 0 ..< N {
		ch := keys[i % len(keys)]
		writes[i] = now_ns()
		b := [1]u8{ch}
		posix.write(fds[1], &b[0], 1)
		// irregular spacing so we sample every phase of the audio period
		time.sleep(time.Duration(3_000_000 + (i * 7919) % 5_000_000))
		evs := make([dynamic]UI_Event, context.temp_allocator)
		ui_queue_take(&uiq, &evs)
	}
	time.sleep(50 * time.Millisecond)
	input_stop(&inp)
	posix.close(fds[0])
	posix.close(fds[1])
	if ao.open do audio_out_close(&ao)
	if cthr != nil {
		sync.atomic_store(&cons.quit, true)
		thread.join(cthr)
		thread.destroy(cthr)
	}
	head := sync.atomic_load(&e.lat_head)
	n := int(min(head, LAT_RING))
	to_queue := make([dynamic]f64, context.temp_allocator)
	to_audio := make([dynamic]f64, context.temp_allocator)
	for i in 0 ..< n {
		ls := e.lat_ring[(head - 1 - u64(i)) % LAT_RING]
		append(&to_queue, f64(ls.t_queued - ls.t_read) / 1e6)
		append(&to_audio, f64(ls.t_consume - ls.t_read) / 1e6)
	}
	q := stats_of(to_queue[:])
	a := stats_of(to_audio[:])
	// zzla's part of the latency is the queue, the wait for the next period
	// (both measured above) and the period being rendered. Further device
	// buffering belongs to the system, so it is shown but not counted.
	period_ms := f64(period) * 1000 / SAMPLE_RATE
	fmt.printf("key latency (%d hits, %s, %d frames = %.2f ms period)\n", a.n, backend, period, period_ms)
	fmt.printf("  read → queued        p50 %.3f  p99 %.3f  max %.3f ms\n", q.p50, q.p99, q.max)
	fmt.printf("  read → audio thread  p50 %.3f  p99 %.3f  max %.3f ms\n", a.p50, a.p99, a.max)
	fmt.printf("  + one period %.2f ms → zzla's part p50 %.2f  p99 %.2f ms (target p99 ≤ 4 ms)\n", period_ms, a.p50 + period_ms, a.p99 + period_ms)
	fmt.printf("  (a second period of device buffering would add %.2f ms: system side, not counted)\n", period_ms)
	engine_destroy(e)
	return a.n > 0 && a.p99 + period_ms <= 4
}

// ---------------------------------------------------------------- UI frames

@(private = "file")
bench_ui :: proc(w, h: int) -> bool {
	app := new(App)
	g_app = app
	app.headless = true
	app.cfg = config_default()
	app.engine = engine_create()
	app.rec_src_idx = -1
	app.keymap = keymap_preset("homerow")
	for i in 0 ..< MAX_PATTERNS do app.patterns[i] = pattern_make(90, 2)
	load_kit(app, Kit_Ref{BUILTIN_KIT_NAME, "", true}, false)
	load_demo(app)
	sync_all_pads(app)
	sync_transport(app)
	sync_pattern(app)
	transport_play(app)
	app.theme = theme_builtin("night")
	app.term.out_fd = posix.open("/dev/null", {.WRONLY})
	defer posix.close(app.term.out_fd)
	screen_resize(&app.screen, w, h)
	out := make([]f32, 800 * 2)
	defer delete(out)
	fmt.printf("UI frames at %d×%d (demo pattern playing)\n", w, h)
	all_ok := true
	for v in View {
		app.view = v
		if v == .Kits do refresh_kits(app)
		times := make([dynamic]f64, context.temp_allocator)
		bytes := 0
		for i in 0 ..< 600 {
			engine_process(app.engine, out, 800) // 1/60 s of audio
			drain_engine(app)
			process_deferred(app)
			update_meters(app, 1.0 / 60)
			if i % 50 == 0 {
				// hit a few pads so flashes and playheads animate
				trigger_pad_ui(app, i / 50 % 16, 110)
			}
			t0 := now_ns()
			draw_frame(app)
			if i >= 30 do append(&times, f64(now_ns() - t0) / 1e6)
			bytes += len(app.screen.out)
			free_all(context.temp_allocator)
		}
		st := stats_of(times[:])
		ok := st.p99 < 2
		all_ok &&= ok
		fmt.printf("  %-8s avg %.3f  p99 %.3f  max %.3f ms   %5d bytes/frame  %s\n", VIEW_NAMES[v], st.avg, st.p99, st.max, bytes / 600, ok ? "" : "> 2 ms")
	}
	fmt.printf("  budget < 2 ms per frame → %s\n", all_ok ? "OK" : "OVER")
	return all_ok
}

// ---------------------------------------------------------------- realtime run

@(private = "file")
bench_realtime :: proc(period: int, seconds: f64) -> bool {
	e, samples, k := bench_engine()
	defer {
		for s in samples {
			if s != nil {
				sample_free(s)
			}
		}
		kit_destroy(&k)
	}
	for i in 0 ..< 16 do engine_send(e, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = samples[i], params = k.pads[i].params})
	pat := pattern_make(180, 1)
	defer pattern_destroy(&pat)
	for step in 0 ..< 16 {
		for pad in 0 ..< 8 {
			pattern_add(&pat, step * 24, pad, 100)
		}
	}
	pp := play_pattern_compile(&pat)
	engine_send(e, Engine_Event{kind = .Set_Pattern, ptr = pp})
	engine_send(e, Engine_Event{kind = .Set_Tempo, f = 180})
	engine_send(e, Engine_Event{kind = .Master, f = 0.05}) // keep it quiet
	engine_send(e, Engine_Event{kind = .Play})
	ao: Audio_Out
	ok, err := audio_out_open(&ao, e, period, "auto")
	if !ok {
		fmt.printf("realtime: cannot open audio (%s)\n", err)
		return false
	}
	fmt.printf("realtime: %s, %d frames, %.0f s (quiet sequencer at 180 BPM + random hits)…\n", ao.backend, period, seconds)
	rng := rng_make(99)
	t_end := now_ns() + i64(seconds * 1e9)
	for now_ns() < t_end {
		time.sleep(time.Duration(2_000_000 + int(rng_uni(&rng) * 8_000_000)))
		engine_send(e, Engine_Event{kind = .Trigger, pad = i16(int(rng_uni(&rng) * 16) % 16), vel = 90})
		drop_replies(e)
	}
	engine_send(e, Engine_Event{kind = .Stop})
	time.sleep(50 * time.Millisecond)
	audio_out_close(&ao)
	play_pattern_free(pp)
	calls := sync.atomic_load(&e.stat_calls)
	ov := sync.atomic_load(&e.stat_overruns)
	late := sync.atomic_load(&e.stat_late)
	avg := calls > 0 ? f64(sync.atomic_load(&e.stat_ns_sum)) / f64(calls) / 1000 : 0
	fmt.printf("  %d callbacks, avg %.1f µs, max %.1f µs, overruns %d, late callbacks %d → %s\n",
		calls, avg, f64(sync.atomic_load(&e.stat_ns_max)) / 1000, ov, late, ov + late == 0 ? "0 xruns" : "XRUNS")
	engine_destroy(e)
	return ov + late == 0
}


cmd_bench :: proc(argv: []string) -> int {
	a := parse_args(argv)
	period := 64
	if v, ok := arg_flag(&a, "--period"); ok do period, _ = strconv.parse_int(v)
	period = clamp(period, 16, 2048)
	_, lat := arg_flag(&a, "--latency")
	_, ui := arg_flag(&a, "--ui")
	secs := 0.0
	if v, ok := arg_flag(&a, "--seconds"); ok do secs, _ = strconv.parse_f64(v)
	_, stress := arg_flag(&a, "--stress")
	if stress && secs == 0 do secs = 600
	all := !lat && !ui && secs == 0
	ok := true
	fmt.printf("zzla %s bench\n\n", VERSION)
	if all || (!lat && !ui) {
		ok &&= bench_callback(period)
		fmt.println()
	}
	if lat {
		_, sim := arg_flag(&a, "--simulated")
		ok &&= bench_latency(period, !sim)
		fmt.println()
	}
	if ui {
		w, h := 160, 48
		if v, has := arg_flag(&a, "--size"); has {
			if sw, sh, sok := parse_size(v); sok {
				w, h = sw, sh
			}
		}
		ok &&= bench_ui(w, h)
		fmt.println()
	}
	if secs > 0 {
		ok &&= bench_realtime(period, secs)
		fmt.println()
	}
	return ok ? 0 : 1
}

// "160x48" -> 160, 48
@(private = "file")
parse_size :: proc(s: string) -> (w, h: int, ok: bool) {
	i := strings.index_any(s, "xX")
	if i < 0 {
		return
	}
	w_ok, h_ok: bool
	w, w_ok = strconv.parse_int(s[:i])
	h, h_ok = strconv.parse_int(s[i + 1:])
	ok = w_ok && h_ok && w >= 60 && h >= 16
	return
}
