package zzla

import "core:fmt"
import "core:strings"
import "core:sync"

// ---------------------------------------------------------------- recording

PREROLL_FRAMES :: SAMPLE_RATE / 50 // 20 ms kept from before the threshold

rec_source_ptr :: proc(app: ^App) -> ^Capture_Source {
	if app.rec_src_idx < 0 || app.rec_src_idx >= len(app.rec_sources) do return nil
	return &app.rec_sources[app.rec_src_idx]
}

rec_source_name :: proc(app: ^App) -> string {
	s := rec_source_ptr(app)
	if s == nil do return tr("Default input (microphone)", "預設輸入（麥克風）")
	return s.name
}

refresh_rec_sources :: proc(app: ^App) {
	for &s in app.rec_sources do delete(s.name)
	delete(app.rec_sources)
	app.rec_sources = capture_list_sources()
	app.rec_src_idx = -1
	if app.cfg.rec_source != "" {
		for s, i in app.rec_sources do if s.name == app.cfg.rec_source do app.rec_src_idx = i
	}
}

// Ctrl+R in the SAMPLE view
sample_record_toggle :: proc(app: ^App) {
	if app.rec_state != .Idle {
		sample_record_stop(app)
		return
	}
	if len(app.rec_sources) == 0 do refresh_rec_sources(app)
	ok, err := audio_in_open(&app.ain, rec_source_ptr(app))
	if !ok {
		toast(app, err, true)
		return
	}
	clear(&app.rec_buf)
	clear(&app.rec_pre)
	clear(&app.rec_view)
	app.rec_target = app.selected
	app.rec_state = .Armed
	app.rec_started = now_ns()
	toastf(app, tr("Recording armed: starts when the sound goes above %.0f dBFS (source: %s)", "錄音待命：聲音超過 %.0f dBFS 就開始（來源：%s）"), app.cfg.rec_threshold, rec_source_name(app))
	app.need_draw = true
}

recording_update :: proc(app: ^App) {
	if !app.ain.open do return
	tmp: [8192]f32
	thr := db_to_lin(app.cfg.rec_threshold)
	max_frames := int(app.cfg.rec_max_sec * SAMPLE_RATE)
	for {
		n := float_ring_read(&app.ain.ring, tmp[:])
		if n == 0 do break
		data := tmp[:n]
		// display: one value per 64 frames
		for i := 0; i + 128 <= len(data); i += 128 {
			m: f32 = 0
			for k in 0 ..< 64 do m = max(m, abs(data[i + k * 2]), abs(data[i + k * 2 + 1]))
			append(&app.rec_view, m)
		}
		if len(app.rec_view) > 4096 do remove_range(&app.rec_view, 0, len(app.rec_view) - 4096)
		switch app.rec_state {
		case .Idle:
		case .Armed:
			start := -1
			for i := 0; i < len(data); i += 2 {
				if abs(data[i]) > thr || abs(data[i + 1]) > thr {
					start = i
					break
				}
			}
			if start < 0 {
				append(&app.rec_pre, ..data)
				if len(app.rec_pre) > PREROLL_FRAMES * 2 do remove_range(&app.rec_pre, 0, len(app.rec_pre) - PREROLL_FRAMES * 2)
			} else {
				append(&app.rec_pre, ..data[:start])
				if len(app.rec_pre) > PREROLL_FRAMES * 2 do remove_range(&app.rec_pre, 0, len(app.rec_pre) - PREROLL_FRAMES * 2)
				append(&app.rec_buf, ..app.rec_pre[:])
				append(&app.rec_buf, ..data[start:])
				app.rec_state = .Recording
				app.rec_started = now_ns()
				control_event(&app.ctl, "sample.record", `{"state":"recording"}`)
			}
		case .Recording:
			append(&app.rec_buf, ..data)
		}
	}
	lv := transmute(f32)sync.atomic_exchange(&app.ain.level, 0)
	app.rec_level = max(lv, app.rec_level * 0.85)
	if app.rec_state == .Recording && len(app.rec_buf) / 2 >= max_frames {
		toastf(app, tr("Reached the maximum recording length (%.0f s)", "已達到最長錄音時間 %.0f 秒"), app.cfg.rec_max_sec)
		sample_record_stop(app)
	}
}

sample_record_stop :: proc(app: ^App) {
	state := app.rec_state
	recording_update(app)
	audio_in_close(&app.ain)
	app.rec_state = .Idle
	app.need_draw = true
	if state != .Recording || len(app.rec_buf) < 4 {
		toast(app, tr("Recording cancelled (no sound detected)", "錄音已取消（沒有偵測到聲音）"))
		control_event(&app.ctl, "sample.record", `{"state":"cancelled"}`)
		return
	}
	raw := sample_make(len(app.rec_buf) / 2, "rec")
	copy(raw.data, app.rec_buf[:])
	sample_finalize(raw)
	s := sample_trim_silence(raw, app.cfg.rec_threshold - 20, app.cfg.rec_threshold - 10)
	sample_free(raw)
	clear(&app.rec_buf)
	if s.frames < SAMPLE_RATE / 100 {
		sample_free(s)
		toast(app, tr("The recording was too short and was discarded", "錄到的聲音太短，已丟棄"))
		return
	}
	name := fmt.tprintf("rec %s", time_stamp()[9:])
	assign_user_sample(app, app.rec_target, s, name, tr("Record", "錄音"))
	// save right away into the project
	if ensure_dir(path_join(app.project_dir, "samples", allocator = context.temp_allocator)) {
		rel := fmt.aprintf("samples/rec-%s.wav", time_stamp())
		if sample_save_wav(s, path_join(app.project_dir, rel, allocator = context.temp_allocator)) {
			p := &app.pads[app.rec_target]
			delete(p.saved_path)
			p.saved_path = rel
			toastf(app, tr("Recorded %.2f s → %s, saved as %s", "錄音 %.2f 秒 → %s，已存為 %s"), f64(s.frames) / SAMPLE_RATE, pad_id(app.rec_target), rel)
		}
	}
	control_event(&app.ctl, "sample.record", fmt.tprintf(`{{"state":"done","pad":"%s","seconds":%.3f}}`, pad_id(app.rec_target), f64(s.frames) / SAMPLE_RATE))
}

// ---------------------------------------------------------------- assigning / importing

assign_user_sample :: proc(app: ^App, pad: int, s: ^Sample, name: string, undo_label: string) {
	push_undo_pad(app, pad, undo_label)
	p := &app.pads[pad]
	params := PAD_DEFAULTS
	params.gain_db = p.params.gain_db
	params.pan = p.params.pan
	params.choke = p.params.choke
	delete(p.name)
	p.name = strings.clone(name)
	p.user = true
	p.from_kit = false
	p.saved_path = ""
	p.role = role_guess(name)
	if p.role == .None || p.role == .Perc do p.role = .Fx
	set_pad_sample(app, pad, s, params)
	app.dirty = true
	app.need_draw = true
}

import_file :: proc(app: ^App, path: string, pad: int) -> bool {
	s, err := sample_load_file(path)
	if s == nil {
		toast(app, err, true)
		return false
	}
	trimmed := sample_trim_silence(s, -60, -90)
	sample_free(s)
	name := strings.trim_suffix(base_name(path), ".wav")
	name = strings.trim_suffix(name, ".mp3")
	name = strings.trim_suffix(name, ".flac")
	assign_user_sample(app, pad, trimmed, name, tr("Import", "匯入"))
	toastf(app, tr("Loaded %s → %s (%.2f s)", "已載入 %s → %s（%.2f 秒）"), base_name(path), pad_id(pad), f64(trimmed.frames) / SAMPLE_RATE)
	return true
}

// dropped files arrive as pasted text: 'path', "path", file:///path or plain
paste_to_path :: proc(text: string) -> string {
	t := strings.trim_space(text)
	if strings.contains(t, "\n") do t = strings.trim_space(t[:strings.index_byte(t, '\n')])
	if len(t) >= 2 && ((t[0] == '\'' && t[len(t) - 1] == '\'') || (t[0] == '"' && t[len(t) - 1] == '"')) do t = t[1:len(t) - 1]
	if strings.has_prefix(t, "file://") do t = t[7:]
	// undo percent-encoding of spaces and backslash escapes
	out, _ := strings.replace_all(t, "%20", " ", context.temp_allocator)
	out, _ = strings.replace_all(out, "\\ ", " ", context.temp_allocator)
	return expand_home(out)
}

// ---------------------------------------------------------------- edits on the selected pad

Edit_Kind :: enum { Normalize, Reverse, Fade_In, Fade_Out, Crop }

edit_pad :: proc(app: ^App, pad: int, kind: Edit_Kind) {
	p := &app.pads[pad]
	if p.sample == nil {
		toast(app, tr("This pad has no sound", "這個墊子沒有聲音"))
		return
	}
	lo, hi := pad_sample_range(p)
	if kind == .Reverse {
		push_undo_pad(app, pad, tr("Reverse", "反向"))
		p.params.reverse = !p.params.reverse
		sync_pad(app, pad)
		toastf(app, tr("%s reverse: %s", "%s 反向播放：%s"), pad_id(pad), p.params.reverse ? tr("on", "開") : tr("off", "關"))
		app.dirty = true
		return
	}
	push_undo_pad(app, pad, tr("Edit", "編輯"))
	ns: ^Sample
	params := p.params
	label := ""
	switch kind {
	case .Normalize:
		ns = sample_normalized(p.sample, lo, hi)
		label = tr("Normalize to -1 dBFS", "標準化到 -1 dBFS")
	case .Fade_In:
		ns = sample_faded(p.sample, lo, hi, true)
		label = tr("Fade in", "淡入")
	case .Fade_Out:
		ns = sample_faded(p.sample, lo, hi, false)
		label = tr("Fade out", "淡出")
	case .Crop:
		ns = sample_clone(p.sample, lo, hi)
		params.start = 0
		params.end = -1
		label = tr("Crop to the markers", "裁切到選取範圍")
	case .Reverse:
	}
	delete(ns.name)
	ns.name = strings.clone(p.name)
	p.user = true
	p.from_kit = false
	delete(p.saved_path)
	p.saved_path = ""
	set_pad_sample(app, pad, ns, params)
	if kind == .Crop {
		app.smp_view0 = 0
		app.smp_view1 = ns.frames
	}
	toastf(app, tr("%s: %s", "%s：%s"), pad_id(pad), label)
	app.dirty = true
	app.need_draw = true
}

// cuts the pad's selection into pieces on consecutive pads
slice_pad :: proc(app: ^App, pad: int, count: int, transients: bool, sensitivity: f32 = 0.5) -> int {
	p := &app.pads[pad]
	if p.sample == nil {
		toast(app, tr("This pad has no sound", "這個墊子沒有聲音"))
		return 0
	}
	lo, hi := pad_sample_range(p)
	cuts := make([dynamic]int, context.temp_allocator)
	if transients {
		ons := detect_onsets(p.sample, lo, hi, sensitivity, context.temp_allocator)
		append(&cuts, lo)
		for o in ons do if o - cuts[len(cuts) - 1] > SAMPLE_RATE / 40 do append(&cuts, o)
		if len(cuts) > 16 do resize(&cuts, 16)
	} else {
		for i in 0 ..< count do append(&cuts, lo + (hi - lo) * i / count)
	}
	src := p.sample
	src_name := strings.clone(p.name, context.temp_allocator)
	n := 0
	for i in 0 ..< len(cuts) {
		target := pad + i
		if target >= NUM_PADS do break
		a := cuts[i]
		b := i + 1 < len(cuts) ? cuts[i + 1] : hi
		if b - a < 64 do continue
		piece := sample_slice_copy(src, a, b, fmt.tprintf("%s #%d", src_name, i + 1))
		assign_user_sample(app, target, piece, piece.name, tr("Slice", "切片"))
		n += 1
	}
	clear(&app.slice_marks)
	toastf(app, tr("Sliced into %d → %s to %s", "切成 %d 片 → %s 到 %s"), n, pad_id(pad), pad_id(min(pad + n - 1, NUM_PADS - 1)))
	return n
}
