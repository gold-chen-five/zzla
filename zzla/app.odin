package zzla

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"

View :: enum u8 { Pads, Sample, Seq, Kits, Settings }
VIEW_NAMES := [View]string{.Pads = "PADS", .Sample = "SAMPLE", .Seq = "SEQ", .Kits = "KITS", .Settings = "SETTINGS"}

Overlay :: enum u8 { None, Help, Perf, Learn, Key_Test, Menu, Files, Prompt }

App_Pad :: struct {
	sample:      ^Sample,
	params:      Pad_Params,
	name:        string,
	role:        Role,
	user:        bool,   // sound came from the user (recording / import / edit), saved with the project
	saved_path:  string, // where the user sample lives inside the project ("" = not saved yet)
	from_kit:    bool,
	hit_t:       i64,
	hit_vel:     f32,
	held:        bool,
}

Undo_Kind :: enum u8 { Pattern, Pad }

Undo_Entry :: struct {
	kind:    Undo_Kind,
	label:   string,
	index:   int,
	pattern: Pattern,
	pad:     App_Pad,
}

// Holding an arrow key sends many small edits; while they hit the same pad or
// pattern in quick succession they are merged into a single undo step.
Undo_Merge :: struct {
	kind:  Undo_Kind,
	index: int,
	t:     i64,
}

UNDO_MERGE_WINDOW :: 1_500_000_000 // ns

Deferred :: struct {
	seq:     u64,
	sample:  ^Sample,
	pattern: ^Play_Pattern,
}

Toast :: struct {
	text:  string,
	t:     i64,
	error: bool,
}

Rec_State :: enum u8 { Idle, Armed, Recording }

App :: struct {
	headless:     bool,
	demo:         bool,
	term:         Term,
	screen:       Screen,
	theme:        Theme,
	cfg:          Config,
	engine:       ^Engine,
	audio:        Audio_Out,
	audio_err:    string,
	input:        Input,
	midi:         Midi,
	uiq:          UI_Queue,
	keymap:       Keymap,
	old_tables:   [dynamic]^Keymap_Table,

	pads:         [NUM_PADS]App_Pad,
	kit:          Kit,
	kit_ref:      Kit_Ref,
	kit_mtime:    i64,
	kit_check_t:  i64,

	bank:         int,
	selected:     int,
	view:         View,
	overlay:      Overlay,

	patterns:     [MAX_PATTERNS]Pattern,
	cur_pat:      int,
	playing:      bool,
	rec:          bool,
	metro:        bool,
	erase_mode:   bool,

	undo:         [dynamic]Undo_Entry,
	redo:         [dynamic]Undo_Entry,
	rec_undo:     Pattern, // snapshot at record start
	rec_undo_ok:  bool,
	rec_changed:  bool,

	project_dir:  string,
	dirty:        bool,

	engine_pattern: ^Play_Pattern,
	barrier_seq:  u64,
	acked_seq:    u64,
	deferred:     [dynamic]Deferred,

	// per-view UI state
	param_sel:    int,
	seq_row:      int,
	seq_step:     int,
	seq_field:    int,
	seq_page:     int,
	smp_view0:    int,
	smp_view1:    int,
	smp_marker:   int,
	slice_marks:  [dynamic]int,
	kits:         [dynamic]Kit_Ref,
	kits_sel:     int,
	kit_preview:  Kit_Preview,
	set_sel:      int,
	menu:         Menu,
	files:        File_Browser,
	prompt:       Prompt,
	learn_slot:   int,
	learn_stage:  int,
	learn_fresh:  bool,
	kt_down:      [dynamic]Key,
	kt_max:       int,
	kt_log:       [dynamic]string,
	help_scroll:  int,

	toasts:       [dynamic]Toast,
	undo_merge:   Undo_Merge,

	// sample recording
	rec_state:    Rec_State,
	ain:          Audio_In,
	rec_buf:      [dynamic]f32,
	rec_pre:      [dynamic]f32,
	rec_level:    f32,
	rec_view:     [dynamic]f32, // recent input (mono) for the scrolling display
	rec_sources:  [dynamic]Capture_Source,
	rec_src_idx:  int, // -1 = default
	rec_target:   int,
	rec_started:  i64,

	// meters / display
	meter_l, meter_r: f32,
	hold_l, hold_r:   f32,
	hold_t:           i64,
	scope_buf:        [1024]f32,
	spectrum:         [48]f32,
	beat_flash:       f32,
	last_beat:        int,

	// timing / perf
	frame_ns_avg: f64,
	frame_ns_max: i64,
	frames_drawn: u64,
	last_draw_t:  i64,
	fps_t0:       i64,
	fps_count:    int,
	fps:          f32,
	tap_times:    [8]i64,
	n_taps:       int,
	animating:    bool,
	need_draw:    bool,

	quit:         bool,
	quit_armed_t: i64,
	sink_name:    string,
	bluetooth:    bool,
	ctl:          Control_Server,
	start_t:      i64,
}

g_app: ^App

// ---------------------------------------------------------------- helpers

toast :: proc(app: ^App, msg: string, error := false) {
	append(&app.toasts, Toast{strings.clone(msg), now_ns(), error})
	if len(app.toasts) > 4 {
		delete(app.toasts[0].text)
		ordered_remove(&app.toasts, 0)
	}
	app.need_draw = true
}

toastf :: proc(app: ^App, format: string, args: ..any) {
	toast(app, fmt.tprintf(format, ..args))
}

cur_pattern :: proc(app: ^App) -> ^Pattern {
	return &app.patterns[app.cur_pat]
}

pad_sample_range :: proc(p: ^App_Pad) -> (lo, hi: int) {
	if p.sample == nil do return 0, 0
	lo = clamp(int(p.params.start), 0, p.sample.frames)
	hi = p.params.end < 0 ? p.sample.frames : clamp(int(p.params.end), lo, p.sample.frames)
	return
}

// ---------------------------------------------------------------- engine sync

app_barrier :: proc(app: ^App) -> u64 {
	app.barrier_seq += 1
	engine_send(app.engine, Engine_Event{kind = .Barrier, seq = app.barrier_seq})
	return app.barrier_seq
}

// frees after the audio thread has confirmed it no longer uses it
defer_free_sample :: proc(app: ^App, s: ^Sample) {
	if s == nil do return
	for &d in app.deferred {
		if d.sample == s {
			d.seq = max(d.seq, app.barrier_seq + 1)
			return
		}
	}
	append(&app.deferred, Deferred{seq = app.barrier_seq + 1, sample = s})
}

defer_free_pattern :: proc(app: ^App, p: ^Play_Pattern) {
	if p == nil do return
	append(&app.deferred, Deferred{seq = app.barrier_seq + 1, pattern = p})
}

process_deferred :: proc(app: ^App) {
	w := 0
	for d in app.deferred {
		if d.seq <= app.acked_seq {
			if d.sample != nil && !sample_in_use(app, d.sample) do sample_free(d.sample)
			if d.pattern != nil do play_pattern_free(d.pattern)
			continue
		}
		app.deferred[w] = d
		w += 1
	}
	resize(&app.deferred, w)
}

// a sample may be referenced by a pad, an undo entry or the kit preview
sample_in_use :: proc(app: ^App, s: ^Sample) -> bool {
	for &p in app.pads do if p.sample == s do return true
	for &u in app.undo do if u.kind == .Pad && u.pad.sample == s do return true
	for &u in app.redo do if u.kind == .Pad && u.pad.sample == s do return true
	for ps in app.kit_preview.samples do if ps == s do return true
	return false
}

sync_pad :: proc(app: ^App, i: int) {
	p := &app.pads[i]
	engine_send(app.engine, Engine_Event{kind = .Set_Pad, pad = i16(i), params = p.params})
}

// replaces a pad's sound (old sample freed once the audio thread lets go)
set_pad_sample :: proc(app: ^App, i: int, s: ^Sample, params: Pad_Params) {
	p := &app.pads[i]
	old := p.sample
	p.sample = s
	p.params = params
	engine_send(app.engine, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = s, params = params})
	if old != nil && old != s do defer_free_sample(app, old)
	app_barrier(app)
}

sync_pattern :: proc(app: ^App) {
	pp := play_pattern_compile(cur_pattern(app))
	engine_send(app.engine, Engine_Event{kind = .Set_Pattern, ptr = pp})
	if old := app.engine_pattern; old != nil do defer_free_pattern(app, old)
	app.engine_pattern = pp
	app_barrier(app)
}

sync_transport :: proc(app: ^App) {
	p := cur_pattern(app)
	engine_send(app.engine, Engine_Event{kind = .Set_Tempo, f = f64(p.bpm)})
	engine_send(app.engine, Engine_Event{kind = .Quantize, pad = i16(app.cfg.quantize)})
	engine_send(app.engine, Engine_Event{kind = .Metro, flag = app.metro, f = f64(app.cfg.metro_volume)})
}

sync_all_pads :: proc(app: ^App) {
	for i in 0 ..< NUM_PADS {
		p := &app.pads[i]
		engine_send(app.engine, Engine_Event{kind = .Set_Sample, pad = i16(i), ptr = p.sample, params = p.params})
	}
	app_barrier(app)
}

// ---------------------------------------------------------------- input routing config

update_input_mode :: proc(app: ^App) {
	enabled := true
	switch app.overlay {
	case .Learn, .Key_Test, .Prompt, .Files, .Menu, .Help:
		enabled = false
	case .None, .Perf:
	}
	sync.atomic_store(&app.input.pads_enabled, enabled)
	sync.atomic_store(&app.input.erase_mode, app.erase_mode)
	sync.atomic_store(&app.input.bank, i32(app.bank))
	sync.atomic_store(&app.input.velocity, i32(app.cfg.velocity))
	sync.atomic_store(&app.input.accent, i32(app.cfg.accent))
}

apply_keymap :: proc(app: ^App) {
	t := keymap_table(&app.keymap)
	old := input_set_keytab(&app.input, t)
	if old != nil do append(&app.old_tables, old) // freed at exit (tiny)
}

// ---------------------------------------------------------------- init / shutdown

app_init :: proc(app: ^App, project_dir: string, headless, demo: bool) -> (ok: bool, err: string) {
	g_app = app
	app.headless = headless
	app.demo = demo
	app.start_t = now_ns()
	diags := make([dynamic]Diag, context.temp_allocator)
	app.cfg = config_load(&diags)
	g_lang = lang_resolve(app.cfg.language)
	app.metro = false
	app.rec_src_idx = -1
	app.engine = engine_create()
	app.input.engine = app.engine
	app.input.uiq = &app.uiq
	app.midi.engine = app.engine
	app.midi.uiq = &app.uiq

	for i in 0 ..< MAX_PATTERNS do app.patterns[i] = pattern_make(90, 2)
	app.selected = 0

	// keymap
	kdiags := make([dynamic]Diag, context.temp_allocator)
	app.keymap = keymap_load(path_join(config_dir(), "keymap.ini", allocator = context.temp_allocator), &kdiags)
	apply_keymap(app)

	// project (loads the kit too)
	app.project_dir = strings.clone(project_dir)
	if !project_load(app, project_dir) {
		load_kit(app, Kit_Ref{BUILTIN_KIT_NAME, "", true}, false)
	}
	if app.demo do load_demo(app)

	// keep what is loaded now (kit sounds, engine, queues) in RAM so the first hit never page-faults.
	// CURRENT only: FUTURE could make later allocations fail under a small RLIMIT_MEMLOCK.
	posix.mlockall({.CURRENT})

	// audio
	aok, aerr := audio_out_open(&app.audio, app.engine, app.cfg.period, app.cfg.backend)
	if !aok {
		app.audio_err = aerr
		toast(app, fmt.tprintf(tr("Cannot open audio: %s", "音訊無法開啟: %s"), aerr), true)
	}
	sync_all_pads(app)
	sync_transport(app)
	sync_pattern(app)

	if !headless {
		if !term_enter(&app.term) do return false, "zzla needs an interactive terminal (try `zzla serve` for headless use)"
		tname := app.cfg.theme
		tdiags := make([dynamic]Diag, context.temp_allocator)
		if ut, uok := theme_load_user(path_join(config_dir(), "theme.ini", allocator = context.temp_allocator), &app.term, &tdiags); uok && tname == "custom" {
			app.theme = ut
		} else {
			app.theme = theme_resolve(tname, &app.term)
		}
		app.input.fd = app.term.in_fd
		app.input.kitty = app.term.kitty_kb
		update_input_mode(app)
		input_start(&app.input)
		if !app.term.kitty_kb do toast(app, tr("No kitty keyboard protocol: key releases unseen (no hold mode)", "終端不支援 kitty 鍵盤協定：只能收到按下（hold 模式不可用）"), true)
	} else {
		app.theme = theme_builtin("tape")
	}
	for d in kdiags do toastf(app, "keymap.ini:%d %s", d.line, d.msg)
	for d in diags do toastf(app, "config.ini:%d %s", d.line, d.msg)
	midi_start(&app.midi)
	control_start(&app.ctl, app)

	// look at the output device in the background-ish (fast enough, ~10 ms)
	name, bt := detect_default_sink()
	app.sink_name = name
	app.bluetooth = bt
	if bt do toast(app, tr("Bluetooth output detected: it adds 100–200 ms of latency. Use wired headphones for drumming", "偵測到藍牙輸出：會多出 100–200 ms 延遲，打鼓請改用有線耳機"), true)
	app.dirty = false // loading the kit and the demo is not an edit
	app.need_draw = true
	return true, ""
}

app_shutdown :: proc(app: ^App) {
	control_stop(&app.ctl)
	midi_stop(&app.midi)
	if !app.headless {
		input_stop(&app.input)
		term_leave(&app.term)
	}
	if app.rec_state != .Idle do audio_in_close(&app.ain)
	audio_out_close(&app.audio)
}

// ---------------------------------------------------------------- main loop

app_run :: proc(app: ^App) {
	events := make([dynamic]UI_Event)
	defer delete(events)
	last := now_ns()
	for !app.quit {
		now := now_ns()
		dt := f32(now - last) / 1e9
		last = now

		ui_queue_take(&app.uiq, &events)
		for &ev in events do handle_ui_event(app, &ev)
		for &ev in events do if ev.str != "" do delete(ev.str)
		clear(&events)

		// without an audio device nobody consumes the engine queues: do it here
		if !app.audio.open do engine_process(app.engine, nil, 0)
		drain_engine(app)
		control_poll(&app.ctl, app)
		if sync.atomic_load(&g_quit_signal) do app.quit = true
		if app.rec_state != .Idle do recording_update(app)
		watch_kit_file(app)
		process_deferred(app)
		if app.quit do break

		if !app.headless {
			update_meters(app, dt)
			w, h := term_size(&app.term)
			if w != app.screen.w || h != app.screen.h {
				screen_resize(&app.screen, w, h)
				app.need_draw = true
			}
			app.animating = is_animating(app, now)
			interval := i64(1_000_000_000 / max(app.cfg.fps, 1))
			if app.need_draw || (app.animating && now - app.last_draw_t >= interval - 500_000) {
				app.need_draw = false
				draw_frame(app)
				app.last_draw_t = now_ns()
			}
			wait := app.animating ? max(interval - (now_ns() - app.last_draw_t), 1_000_000) : 250_000_000
			if app.need_draw do wait = min(wait, 30_000_000) // something asked for another frame while drawing
			sync.sema_wait_with_timeout(&app.uiq.wake, time.Duration(wait))
		} else {
			sync.sema_wait_with_timeout(&app.uiq.wake, 20 * time.Millisecond)
		}
		free_all(context.temp_allocator)
	}
}

drain_engine :: proc(app: ^App) {
	for {
		r, ok := spsc_pop(&app.engine.q_ret)
		if !ok do break
		switch r.kind {
		case .None:
		case .Hit:
			if r.pad >= 0 && int(r.pad) < NUM_PADS {
				app.pads[r.pad].hit_t = now_ns()
				app.pads[r.pad].hit_vel = f32(r.vel) / 127
			}
		case .Rec_Note:
			p := cur_pattern(app)
			pattern_add(p, int(r.tick), int(r.pad), int(r.vel))
			app.rec_changed = true
			app.dirty = true
			sync_pattern(app)
			control_event(&app.ctl, "pattern.changed", fmt.tprintf(`{{"pattern":%d,"pad":"%s","tick":%d}}`, app.cur_pat + 1, pad_id(int(r.pad)), r.tick))
		case .Erase_Note:
			p := cur_pattern(app)
			if pattern_remove_range(p, int(r.pad), int(r.tick), int(r.tick) + 1) > 0 {
				app.rec_changed = true
				app.dirty = true
				sync_pattern(app)
			}
		case .Ack:
			app.acked_seq = max(app.acked_seq, r.seq)
		case .Latency:
		}
	}
}

is_animating :: proc(app: ^App, now: i64) -> bool {
	if sync.atomic_load(&app.engine.pub_playing) do return true
	if sync.atomic_load(&app.engine.pub_active) > 0 do return true
	if app.rec_state != .Idle do return true
	for &p in app.pads do if now - p.hit_t < 300_000_000 do return true
	if app.meter_l > 0.001 || app.meter_r > 0.001 || app.hold_l > 0.001 || app.hold_r > 0.001 do return true
	if app.overlay == .Perf do return true
	for t in app.toasts do if now - t.t < 4_500_000_000 do return true
	if app.beat_flash > 0.01 do return true
	return false
}

update_meters :: proc(app: ^App, dt: f32) {
	l, r := engine_take_peaks(app.engine)
	fall := math.pow(f32(0.001), dt / 0.6) // -60 dB in 0.6 s
	app.meter_l = max(l, app.meter_l * fall)
	app.meter_r = max(r, app.meter_r * fall)
	now := now_ns()
	if l >= app.hold_l || r >= app.hold_r || now - app.hold_t > 1_200_000_000 {
		if l >= app.hold_l || r >= app.hold_r do app.hold_t = now
		app.hold_l = max(l, app.hold_l * (now - app.hold_t > 1_200_000_000 ? fall : 1))
		app.hold_r = max(r, app.hold_r * (now - app.hold_t > 1_200_000_000 ? fall : 1))
	}
	if app.meter_l < 1e-4 do app.meter_l = 0
	if app.meter_r < 1e-4 do app.meter_r = 0
	if app.hold_l < 1e-4 do app.hold_l = 0
	if app.hold_r < 1e-4 do app.hold_r = 0
	app.beat_flash *= math.pow(f32(0.02), dt / 0.25)
	if sync.atomic_load(&app.engine.pub_playing) {
		tick := engine_tick(app.engine)
		beat := int(math.floor(tick / PPQN))
		if beat != app.last_beat {
			app.last_beat = beat
			app.beat_flash = 1
		}
	}
}

// ---------------------------------------------------------------- kit / pads

load_kit :: proc(app: ^App, ref: Kit_Ref, keep_user := true) -> bool {
	diags := make([dynamic]Diag, context.temp_allocator)
	k, ok := kit_load_ref(ref, &diags)
	if !ok {
		for d in diags {
			if !d.warn {
				toastf(app, "%s:%d %s", ref.builtin ? ref.name : base_name(dir_of(ref.path)), d.line, d.msg)
				break
			}
		}
		kit_destroy(&k)
		return false
	}
	samples: [NUM_PADS]^Sample
	if !kit_build_samples(&k, &samples, &diags) {
		for d in diags do if !d.warn do toastf(app, "kit: %s", d.msg)
	}
	for i in 0 ..< NUM_PADS {
		p := &app.pads[i]
		if !k.pads[i].defined {
			if keep_user && p.user do continue
			if p.sample != nil do defer_free_sample(app, p.sample)
			delete(p.name)
			delete(p.saved_path)
			p^ = App_Pad{params = PAD_DEFAULTS}
			continue
		}
		if p.sample != nil do defer_free_sample(app, p.sample)
		delete(p.name)
		delete(p.saved_path)
		p^ = App_Pad{
			sample = samples[i], params = k.pads[i].params, name = strings.clone(k.pads[i].name),
			role = k.pads[i].role, from_kit = true,
		}
	}
	// pad undo entries refer to the old kit: drop them
	clear_pad_undo(app)
	kit_destroy(&app.kit)
	app.kit = k
	delete(app.kit_ref.name)
	delete(app.kit_ref.path)
	app.kit_ref = Kit_Ref{strings.clone(ref.name), strings.clone(ref.path), ref.builtin}
	app.kit_mtime = ref.builtin ? 0 : file_mtime(ref.path)
	if app.engine != nil {
		engine_send(app.engine, Engine_Event{kind = .Stop_All})
		sync_all_pads(app)
	}
	app.dirty = true
	app.need_draw = true
	control_event(&app.ctl, "kit.loaded", fmt.tprintf(`{{"kit":"%s"}}`, k.name))
	return true
}

clear_pad_undo :: proc(app: ^App) {
	for lst in ([]^[dynamic]Undo_Entry{&app.undo, &app.redo}) {
		w := 0
		for &u in lst^ {
			if u.kind == .Pad {
				if u.pad.sample != nil do defer_free_sample(app, u.pad.sample)
				delete(u.pad.name)
				continue
			}
			lst^[w] = u
			w += 1
		}
		resize(lst, w)
	}
}

watch_kit_file :: proc(app: ^App) {
	now := now_ns()
	if now - app.kit_check_t < 1_000_000_000 do return
	app.kit_check_t = now
	if app.kit_ref.builtin || app.kit_ref.path == "" do return
	m := file_mtime(app.kit_ref.path)
	if m != 0 && m != app.kit_mtime {
		app.kit_mtime = m
		ref := Kit_Ref{strings.clone(app.kit_ref.name, context.temp_allocator), strings.clone(app.kit_ref.path, context.temp_allocator), false}
		if load_kit(app, ref) do toastf(app, tr("Kit %s reloaded (the file changed)", "鼓組 %s 已自動重新載入（檔案有變動）"), ref.name)
	}
}

// ---------------------------------------------------------------- undo

push_undo_pattern :: proc(app: ^App, idx: int, snapshot: Pattern, label: string) {
	append(&app.undo, Undo_Entry{kind = .Pattern, label = label, index = idx, pattern = snapshot})
	clear_redo(app)
	trim_undo(app)
}

// Reports whether an edit of (kind, index) may join the previous undo step,
// and starts a new merge window either way.
undo_can_merge :: proc(app: ^App, kind: Undo_Kind, index: int) -> bool {
	now := now_ns()
	m := &app.undo_merge
	same := m.kind == kind && m.index == index && now - m.t < UNDO_MERGE_WINDOW
	last_matches := len(app.undo) > 0 && app.undo[len(app.undo) - 1].kind == kind && app.undo[len(app.undo) - 1].index == index
	m^ = Undo_Merge{kind, index, now}
	return same && last_matches
}

push_undo_pad :: proc(app: ^App, idx: int, label: string) {
	p := app.pads[idx]
	p.name = strings.clone(p.name)
	p.saved_path = strings.clone(p.saved_path)
	append(&app.undo, Undo_Entry{kind = .Pad, label = label, index = idx, pad = p})
	clear_redo(app)
	trim_undo(app)
}

clear_redo :: proc(app: ^App) {
	for &u in app.redo do undo_entry_free(app, &u)
	clear(&app.redo)
}

trim_undo :: proc(app: ^App) {
	for len(app.undo) > 64 {
		undo_entry_free(app, &app.undo[0])
		ordered_remove(&app.undo, 0)
	}
}

undo_entry_free :: proc(app: ^App, u: ^Undo_Entry) {
	switch u.kind {
	case .Pattern:
		pattern_destroy(&u.pattern)
	case .Pad:
		delete(u.pad.name)
		delete(u.pad.saved_path)
		if u.pad.sample != nil do defer_free_sample(app, u.pad.sample)
	}
}

// swaps the current state with the entry (so the same entry can redo)
@(private = "file")
undo_apply :: proc(app: ^App, u: ^Undo_Entry) {
	switch u.kind {
	case .Pattern:
		app.patterns[u.index], u.pattern = u.pattern, app.patterns[u.index]
		if u.index == app.cur_pat {
			sync_pattern(app)
			sync_transport(app)
		}
	case .Pad:
		cur := app.pads[u.index]
		restored := u.pad
		restored.hit_t = cur.hit_t
		app.pads[u.index] = restored
		u.pad = cur
		engine_send(app.engine, Engine_Event{kind = .Set_Sample, pad = i16(u.index), ptr = restored.sample, params = restored.params})
		app_barrier(app)
	}
	app.dirty = true
	app.need_draw = true
}

do_undo :: proc(app: ^App) {
	if len(app.undo) == 0 {
		toast(app, tr("Nothing to undo", "沒有可以復原的操作"))
		return
	}
	u := pop(&app.undo)
	undo_apply(app, &u)
	toastf(app, tr("Undo: %s", "復原：%s"), u.label)
	append(&app.redo, u)
}

do_redo :: proc(app: ^App) {
	if len(app.redo) == 0 {
		toast(app, tr("Nothing to redo", "沒有可以重做的操作"))
		return
	}
	u := pop(&app.redo)
	undo_apply(app, &u)
	toastf(app, tr("Redo: %s", "重做：%s"), u.label)
	append(&app.undo, u)
}

// ---------------------------------------------------------------- transport

transport_play :: proc(app: ^App) {
	if app.playing do return
	app.playing = true
	count := app.rec && app.cfg.count_in
	engine_send(app.engine, Engine_Event{kind = .Play, flag = count})
	control_event(&app.ctl, "transport", `{"playing":true}`)
	app.need_draw = true
}

transport_stop :: proc(app: ^App) {
	if !app.playing && !app.rec do return
	app.playing = false
	engine_send(app.engine, Engine_Event{kind = .Stop})
	if app.rec do set_record(app, false)
	control_event(&app.ctl, "transport", `{"playing":false}`)
	app.need_draw = true
}

set_record :: proc(app: ^App, on: bool) {
	if on == app.rec do return
	app.rec = on
	if on {
		app.rec_undo = pattern_clone(cur_pattern(app))
		app.rec_undo_ok = true
		app.rec_changed = false
	} else if app.rec_undo_ok {
		if app.rec_changed {
			push_undo_pattern(app, app.cur_pat, app.rec_undo, tr("Record", "錄音"))
		} else {
			pattern_destroy(&app.rec_undo)
		}
		app.rec_undo_ok = false
	}
	engine_send(app.engine, Engine_Event{kind = .Rec, flag = on})
	app.need_draw = true
}

set_bpm :: proc(app: ^App, bpm: f32) {
	p := cur_pattern(app)
	p.bpm = clampf(math.round(bpm * 10) / 10, 40, 240)
	engine_send(app.engine, Engine_Event{kind = .Set_Tempo, f = f64(p.bpm)})
	app.dirty = true
	app.need_draw = true
}

set_swing :: proc(app: ^App, sw: f32) {
	p := cur_pattern(app)
	p.swing = clampf(sw, 50, 75)
	sync_pattern(app)
	app.dirty = true
	app.need_draw = true
}

tap_tempo :: proc(app: ^App) {
	now := now_ns()
	if app.n_taps > 0 && now - app.tap_times[(app.n_taps - 1) % 8] > 2_000_000_000 do app.n_taps = 0
	app.tap_times[app.n_taps % 8] = now
	app.n_taps += 1
	n := min(app.n_taps, 8)
	if n >= 2 {
		first := app.tap_times[(app.n_taps - n) % 8]
		avg := f64(now - first) / f64(n - 1)
		set_bpm(app, f32(60e9 / avg))
		toastf(app, tr("Tap tempo: %.1f BPM", "Tap tempo：%.1f BPM"), cur_pattern(app).bpm)
	} else {
		toast(app, tr("Tap tempo: keep pressing Ctrl+T", "Tap tempo：繼續按 Ctrl+T"))
	}
}

select_pattern :: proc(app: ^App, idx: int) {
	app.cur_pat = clamp(idx, 0, MAX_PATTERNS - 1)
	sync_pattern(app)
	sync_transport(app)
	app.need_draw = true
}

set_metronome :: proc(app: ^App, on: bool) {
	app.metro = on
	engine_send(app.engine, Engine_Event{kind = .Metro, flag = on, f = f64(app.cfg.metro_volume)})
	app.need_draw = true
}

set_quantize :: proc(app: ^App, q: Quantize) {
	app.cfg.quantize = q
	engine_send(app.engine, Engine_Event{kind = .Quantize, pad = i16(q)})
	app.need_draw = true
}

set_bank :: proc(app: ^App, b: int) {
	app.bank = (b % NUM_BANKS + NUM_BANKS) % NUM_BANKS
	app.selected = app.bank * 16 + app.selected % 16
	update_input_mode(app)
	app.need_draw = true
}

// Plays a pad from the UI or the control socket (keyboard hits go straight
// from the input thread to the engine and never pass through here).
trigger_pad_ui :: proc(app: ^App, pad: int, vel: int) {
	vel := clamp(vel, 1, 127)
	engine_send(app.engine, Engine_Event{kind = .Trigger, pad = i16(pad), vel = u8(vel)})
	app.pads[pad].hit_t = now_ns()
	app.pads[pad].hit_vel = f32(vel) / 127
	app.need_draw = true
	control_event(&app.ctl, "pad.hit", fmt.tprintf(`{{"pad":"%s","vel":%d,"source":"app"}}`, pad_id(pad), vel))
}

// ---------------------------------------------------------------- demo

DEMO_PAT :: #load("../patterns/demo.pat", string)

load_demo :: proc(app: ^App) {
	diags := make([dynamic]Diag, context.temp_allocator)
	p, ok := pattern_parse(DEMO_PAT, &diags)
	if !ok do return
	pattern_destroy(&app.patterns[0])
	app.patterns[0] = p
	app.cur_pat = 0
	app.view = .Pads
	app.playing = false
}

// ---------------------------------------------------------------- entry from main

cmd_tui :: proc(argv: []string, demo, headless: bool) -> int {
	dir := ""
	for a in argv {
		if len(a) > 0 && a[0] != '-' {
			dir = a
			break
		}
	}
	if dir == "" do dir = path_join(data_dir(), "projects", "default")
	dir = abs_path(dir)
	app := new(App)
	ok, err := app_init(app, dir, headless, demo)
	if !ok {
		app_shutdown(app)
		eprintf("zzla: %s\n", err)
		return 1
	}
	if headless {
		fmt.printf("zzla serve: audio=%s (%d frames)  control=%s  project=%s\n", app.audio.open ? app.audio.backend : "none", app.audio.period, app.ctl.path, app.project_dir)
		install_quit_signals()
	} else {
		install_quit_signals()
	}
	if demo {
		transport_play(app)
	}
	app_run(app)
	app_shutdown(app)
	return 0
}

g_quit_signal: bool

@(private = "file")
on_quit_signal :: proc "c" (sig: posix.Signal) {
	sync.atomic_store(&g_quit_signal, true)
	if g_app != nil do sync.sema_post(&g_app.uiq.wake)
}

install_quit_signals :: proc() {
	posix.signal(.SIGTERM, on_quit_signal)
	posix.signal(.SIGHUP, on_quit_signal)
	posix.signal(.SIGINT, on_quit_signal)
	posix.sigignore(.SIGPIPE)
}
