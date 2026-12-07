// Shared TUI drawing: the frame layout (header, meters + scope strip, view,
// footer), toasts, and small widgets used by every view.
package zzla

import "core:fmt"
import "core:math"
import "core:sync"

// per-frame snapshot of the voices (for playheads)
g_voices: [MAX_VOICES]Voice_View
g_nvoices: int

pad_flash :: proc(app: ^App, idx: int, now: i64) -> f32 {
	p := &app.pads[idx]
	if p.held do return max(p.hit_vel, 0.6)
	age := f32(now - p.hit_t) / 1e9
	if age < 0 || age > 0.25 do return 0
	t := age / 0.25
	return (1 - t) * (1 - t) * max(p.hit_vel, 0.35)
}

// first playing voice position of a pad (-1 if silent)
pad_playhead :: proc(idx: int) -> (pos: int, env: f32) {
	best := -1
	be: f32 = 0
	for i in 0 ..< g_nvoices {
		v := g_voices[i]
		if v.pad == idx && v.env > be {
			best = v.pos
			be = v.env
		}
	}
	return best, be
}

cat_color :: proc(app: ^App, idx: int) -> Color {
	r := app.pads[idx].role
	return app.theme.cat[r] if r != .None else app.theme.dim
}

chip :: proc(s: ^Screen, x, y: int, str: string, fg, bg: Color, attr: Attrs = {.Bold}) -> int {
	put(s, x, y, ' ', fg, bg)
	e := text(s, x + 1, y, str, fg, bg, attr)
	put(s, e, y, ' ', fg, bg)
	return e + 1
}

// centred floating panel; returns the inner rect
overlay_panel :: proc(app: ^App, w, h: int, title: string) -> Rect {
	s := &app.screen
	th := &app.theme
	ww := min(w, s.w - 2)
	hh := min(h, s.h - 2)
	r := Rect{(s.w - ww) / 2, (s.h - hh) / 2, ww, hh}
	// drop shadow
	for y in r.y + 1 ..< r.y + r.h + 1 {
		if y < s.h && r.x + r.w < s.w do set_bg(s, r.x + r.w, y, mix(th.base, hex(0), 0.35))
	}
	for x in r.x + 1 ..< r.x + r.w + 1 {
		if r.y + r.h < s.h && x < s.w do set_bg(s, x, r.y + r.h, mix(th.base, hex(0), 0.35))
	}
	fill(s, r, ' ', th.fg, th.panel2)
	box(s, r, th.border_hi, th.panel2)
	if title != "" do chip(s, r.x + 2, r.y, title, th.base, th.accent)
	return inset(r, 2, 1)
}

draw_frame :: proc(app: ^App) {
	t0 := now_ns()
	s := &app.screen
	th := &app.theme
	screen_clear(s, th.fg, th.bg)
	g_nvoices = engine_voices(app.engine, g_voices[:])
	now := now_ns()
	W := s.w
	H := s.h
	if W < 60 || H < 16 {
		text_center(s, Rect{0, 0, W, H}, H / 2, tr("zzla: the terminal is too small (needs 60×16)", "zzla：終端太小了（至少 60×16）"), th.fg)
		text_center(s, Rect{0, 0, W, H}, H / 2 + 1, fmt.tprintf(tr("now %d×%d", "現在 %d×%d"), W, H), th.dim)
	} else {
		draw_header(app, now)
		strip_h := H >= 34 ? 3 : (H >= 22 ? 2 : 1)
		draw_top_strip(app, Rect{0, 1, W, strip_h})
		main := Rect{0, 1 + strip_h, W, H - 2 - strip_h}
		switch app.view {
		case .Pads: draw_pads_view(app, main, now)
		case .Sample: draw_sample_view(app, main, now)
		case .Seq: draw_seq_view(app, main, now)
		case .Kits: draw_kits_view(app, main)
		case .Settings: draw_settings_view(app, main)
		}
		draw_footer(app)
		draw_overlay(app, now)
		draw_toasts(app, now)
	}
	out := screen_flush(s)
	term_write(&app.term, string(out))
	dt := now_ns() - t0
	app.frames_drawn += 1
	app.frame_ns_avg = app.frame_ns_avg * 0.95 + f64(dt) * 0.05
	if dt > app.frame_ns_max do app.frame_ns_max = dt
	app.fps_count += 1
	if now - app.fps_t0 >= 1_000_000_000 {
		app.fps = f32(app.fps_count) * 1e9 / f32(now - app.fps_t0)
		app.fps_count = 0
		app.fps_t0 = now
	}
}

draw_header :: proc(app: ^App, now: i64) {
	s := &app.screen
	th := &app.theme
	fill(s, Rect{0, 0, s.w, 1}, ' ', th.fg, th.panel)
	x := chip(s, 0, 0, "◉ zzla", th.base, th.accent)
	x = text(s, x + 1, 0, app.kit.name, th.fg, th.panel, {.Bold})
	if app.kit_ref.builtin do x = text(s, x + 1, 0, tr("built-in", "內建"), th.faint, th.panel)
	x = text(s, x + 2, 0, fmt.tprintf("Bank %c", 'A' + app.bank), th.dim, th.panel)
	x = text(s, x + 2, 0, fmt.tprintf("P%02d", app.cur_pat + 1), th.dim, th.panel)
	if app.dirty do x = text(s, x + 2, 0, tr("● unsaved", "● 未儲存"), mix(th.panel, th.warn, 0.8), th.panel)

	// right side, built from the right edge
	p := cur_pattern(app)
	tick := engine_tick(app.engine)
	playing := sync.atomic_load(&app.engine.pub_playing)
	rx := s.w - 1
	rx = text_right(s, rx, 0, fmt.tprintf("q %s", quantize_name(app.cfg.quantize)), th.dim, th.panel) - 2
	if app.metro do rx = text_right(s, rx, 0, tr("♩ metro", "♩ 節拍器"), th.dim, th.panel) - 2
	pos := "1.1.1"
	if playing {
		if tick < 0 {
			pos = fmt.tprintf("-%d", int(math.ceil(-tick / PPQN)))
		} else {
			bar := int(tick) / TICKS_PER_BAR + 1
			beat := (int(tick) % TICKS_PER_BAR) / PPQN + 1
			six := (int(tick) % PPQN) / 24 + 1
			pos = fmt.tprintf("%d.%d.%d", bar, beat, six)
		}
	}
	rx = text_right(s, rx, 0, pos, th.fg, th.panel, {.Bold}) - 1
	if app.rec {
		blink := (now / 400_000_000) % 2 == 0
		rx = text_right(s, rx, 0, "● REC", blink ? th.rec : mix(th.panel, th.rec, 0.5), th.panel, {.Bold}) - 2
	}
	if app.erase_mode do rx = chip(s, rx - 8, 0, "ERASE", th.base, th.warn) - 10
	rx = text_right(s, rx, 0, playing ? "▶" : "■", playing ? th.ok : th.dim, th.panel) - 2
	rx = text_right(s, rx, 0, fmt.tprintf("%s BPM", fmt_num(p.bpm)), th.fg, th.panel, {.Bold}) - 1
	dot := mix(mix(th.panel, th.accent, 0.25), th.accent, app.beat_flash)
	if app.last_beat % 4 == 0 && app.beat_flash > 0.05 do dot = mix(dot, th.rec, app.beat_flash * 0.6)
	text_right(s, rx, 0, "●", playing ? dot : th.faint, th.panel)
}

draw_top_strip :: proc(app: ^App, r: Rect) {
	s := &app.screen
	th := &app.theme
	mw := min(30, r.w / 3)
	// meters
	text(s, r.x + 1, r.y, "L", th.faint)
	draw_meter_h(s, r.x + 3, r.y, mw - 4, app.meter_l, app.hold_l, th)
	if r.h >= 2 {
		text(s, r.x + 1, r.y + 1, "R", th.faint)
		draw_meter_h(s, r.x + 3, r.y + 1, mw - 4, app.meter_r, app.hold_r, th)
	}
	if r.h >= 3 {
		active := sync.atomic_load(&app.engine.pub_active)
		text(s, r.x + 1, r.y + 2, fmt.tprintf(tr(active == 1 ? "%d voice  %s" : "%d voices  %s", "%d 個聲音  %s"), active, lin_to_db(max(app.hold_l, app.hold_r)) > -60 ? fmt.tprintf("%.1f dB", lin_to_db(max(app.hold_l, app.hold_r))) : "-∞ dB"), th.faint)
	}
	vline(s, r.x + mw, r.y, r.h, th.border, '│')
	rest := Rect{r.x + mw + 2, r.y, r.w - mw - 3, r.h}
	scope_read_latest(&app.engine.scope, app.scope_buf[:])
	show_both := r.w >= 160
	if app.cfg.top == .Scope || show_both {
		sr := rest
		if show_both do sr.w = rest.w * 3 / 5
		draw_scope(s, sr, app.scope_buf[:], mix(th.base, th.accent2, 0.85), th.faint, 1.6)
		rest.x += sr.w + 1
		rest.w -= sr.w + 1
		if show_both do vline(s, rest.x - 1, r.y, r.h, th.border, '│')
	}
	if app.cfg.top == .Spectrum || show_both {
		bands: [48]f32
		spectrum_bands(app.scope_buf[:], bands[:])
		for i in 0 ..< len(bands) {
			app.spectrum[i] = max(bands[i], app.spectrum[i] * 0.82)
			if app.spectrum[i] < 0.01 do app.spectrum[i] = 0
		}
		nb := min(rest.w, len(app.spectrum))
		draw_bars(s, Rect{rest.x, rest.y, nb, r.h}, app.spectrum[:], mix(th.base, th.accent2, 0.7), th.accent)
	}
}

VIEW_HINTS := [View]Bilingual{
	.Pads     = {"↑↓ param  ←→ adjust  ⏎ audition  ^←→ pad", "↑↓ 參數  ←→ 調整  ⏎ 試聽  ^←→ 選墊子"},
	.Sample   = {"↑↓ start/end  ←→ move  ^↑↓ zoom  ⏎ actions  ^R record  ^O import", "↑↓ 起點/終點  ←→ 移動  ^↑↓ 縮放  ⏎ 動作  ^R 錄音  ^O 匯入"},
	.Seq      = {"arrows move  ⏎ add note  ⌫ delete  ^↑↓ field  ^←→ adjust", "方向鍵 移動  ⏎ 加音符  ⌫ 清除  ^↑↓ 欄位  ^←→ 調整"},
	.Kits     = {"↑↓ select  ⏎ load", "↑↓ 選擇  ⏎ 載入"},
	.Settings = {"↑↓ select  ←→ change  ⏎ run", "↑↓ 選擇  ←→ 修改  ⏎ 執行"},
}

draw_footer :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	y := s.h - 1
	fill(s, Rect{0, y, s.w, 1}, ' ', th.fg, th.panel)
	x := 0
	for v in View {
		if v == app.view {
			x = chip(s, x, y, VIEW_NAMES[v], th.base, th.accent)
		} else {
			x = text(s, x + 1, y, VIEW_NAMES[v], th.dim, th.panel) + 1
		}
	}
	x += 2
	// status on the right
	rs := ""
	if app.audio.open {
		ms := f64(app.audio.period) * 1000 / SAMPLE_RATE
		xr := sync.atomic_load(&app.engine.stat_overruns) + sync.atomic_load(&app.engine.stat_late)
		rs = fmt.tprintf("%s %df %.1fms · xrun %d", app.audio.backend, app.audio.period, ms, xr)
		col := xr > 0 ? th.warn : th.faint
		rx := text_right(s, s.w - 1, y, rs, col, th.panel)
		if app.bluetooth do chip(s, rx - 14, y, tr("BT!", "藍牙!"), th.base, th.rec)
		if app.midi.devices > 0 do text_right(s, rx - 1, y, fmt.tprintf("MIDI×%d ", app.midi.devices), th.dim, th.panel)
	} else {
		rs = tr("no audio output", "無音訊輸出")
		chip(s, s.w - 12, y, rs, th.base, th.rec)
	}
	hint := fmt.tprintf(tr("%s  ·  ^Space play  F1 help", "%s  ·  ^Space 播放  F1 說明"), tr(VIEW_HINTS[app.view]))
	max_w := s.w - x - text_width(rs) - 4
	text_max(s, x, y, hint, max_w, th.faint, th.panel)
}

draw_toasts :: proc(app: ^App, now: i64) {
	s := &app.screen
	th := &app.theme
	// drop expired
	for len(app.toasts) > 0 && now - app.toasts[0].t > 4_500_000_000 {
		delete(app.toasts[0].text)
		ordered_remove(&app.toasts, 0)
	}
	y := s.h - 2
	for i := len(app.toasts) - 1; i >= 0; i -= 1 {
		t := app.toasts[i]
		age := f32(now - t.t) / 1e9
		fade := clampf((4.5 - age) / 0.6, 0, 1)
		w := min(text_width(t.text) + 4, s.w - 4)
		x := s.w - w - 1
		bg := mix(th.base, t.error ? mix(th.panel2, th.rec, 0.25) : th.panel2, fade)
		fg := mix(th.base, th.fg, fade)
		bar := mix(th.base, t.error ? th.rec : th.accent, fade)
		fill(s, Rect{x, y, w, 1}, ' ', fg, bg)
		put(s, x, y, '▌', bar, bg)
		text_max(s, x + 2, y, t.text, w - 3, fg, bg)
		y -= 1
		if y < 2 do break
	}
}

// A row of a list in a view: when selected, a highlight from x-1 to x+w and a ▸
// at x. Text goes at x + 2, in the returned colour and attributes.
list_row :: proc(s: ^Screen, th: ^Theme, x, y, w: int, sel: bool) -> (fg: Color, attr: Attrs) {
	if !sel {
		return th.dim, {}
	}
	fill(s, Rect{x - 1, y, w + 2, 1}, ' ', th.fg, th.panel2)
	put(s, x, y, '▸', th.accent)
	return th.fg, {.Bold}
}

// A row of a popup list: when selected, filled with the accent colour.
// Returns the colours for the row's main and secondary text.
popup_row :: proc(s: ^Screen, th: ^Theme, x, y, w: int, sel: bool) -> (fg, faint: Color) {
	if !sel {
		return th.fg, th.faint
	}
	fill(s, Rect{x - 1, y, w + 2, 1}, ' ', th.base, th.accent)
	return th.base, th.base
}

// A value that ←→ changes, "◂ value ▸". Without arrows the value keeps its column.
draw_stepper :: proc(s: ^Screen, th: ^Theme, x, y: int, value: string, fg: Color, arrows := true) -> int {
	if !arrows {
		return text(s, x + 2, y, value, fg)
	}
	cx := text(s, x, y, "◂ ", th.faint)
	cx = text(s, cx, y, value, fg, COLOR_KEEP, {.Bold})
	return text(s, cx, y, " ▸", th.faint)
}

// a horizontal value bar used by the parameter lists
draw_value_bar :: proc(s: ^Screen, x, y, w: int, t: f32, col, bg_col: Color, centered := false) {
	if w <= 0 do return
	tt := clampf(t, 0, 1)
	if centered {
		mid := f32(w) / 2
		pos := tt * f32(w)
		for i in 0 ..< w {
			fi := f32(i)
			on := (pos >= mid && fi >= mid && fi < pos) || (pos < mid && fi >= pos && fi < mid)
			put(s, x + i, y, on ? '━' : '─', on ? col : bg_col)
		}
		put(s, x + int(mid), y, '┃', col)
		return
	}
	full := tt * f32(w)
	for i in 0 ..< w {
		f := clampf(full - f32(i), 0, 1)
		if f >= 0.5 {
			put(s, x + i, y, '━', col)
		} else {
			put(s, x + i, y, '─', bg_col)
		}
	}
}
