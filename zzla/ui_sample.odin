// The SAMPLE view: a zoomable waveform editor for the selected pad (start/end
// markers, slices) and the live input display while recording.
package zzla

import "core:fmt"
import "core:math"

// width of the big waveform in the last frame (marker steps are one column)
g_smp_wave_w := 100

smp_fix_view :: proc(app: ^App) {
	p := &app.pads[app.selected]
	if p.sample == nil {
		app.smp_view0 = 0
		app.smp_view1 = 0
		return
	}
	n := p.sample.frames
	if app.smp_view1 <= app.smp_view0 || app.smp_view1 > n || app.smp_view0 < 0 {
		app.smp_view0 = 0
		app.smp_view1 = n
	}
	min_span := min(n, 256)
	if app.smp_view1 - app.smp_view0 < min_span {
		app.smp_view1 = min(app.smp_view0 + min_span, n)
		app.smp_view0 = app.smp_view1 - min_span
	}
}

select_pad :: proc(app: ^App, idx: int) {
	if idx == app.selected do return
	app.selected = clamp(idx, 0, NUM_PADS - 1)
	if app.selected / 16 != app.bank do set_bank(app, app.selected / 16)
	app.smp_view0 = 0
	app.smp_view1 = 0
	clear(&app.slice_marks)
	app.need_draw = true
}

smp_zoom :: proc(app: ^App, zoom_in: bool) {
	p := &app.pads[app.selected]
	if p.sample == nil do return
	smp_fix_view(app)
	lo, hi := pad_sample_range(p)
	centre := app.smp_marker == 0 ? lo : hi
	span := app.smp_view1 - app.smp_view0
	ns := zoom_in ? span / 2 : span * 2
	ns = clamp(ns, min(256, p.sample.frames), p.sample.frames)
	v0 := centre - ns / 2
	v0 = clamp(v0, 0, p.sample.frames - ns)
	app.smp_view0 = v0
	app.smp_view1 = v0 + ns
	app.need_draw = true
}

smp_scroll :: proc(app: ^App, dir: int) {
	p := &app.pads[app.selected]
	if p.sample == nil do return
	smp_fix_view(app)
	span := app.smp_view1 - app.smp_view0
	v0 := clamp(app.smp_view0 + dir * span / 2, 0, p.sample.frames - span)
	app.smp_view0 = v0
	app.smp_view1 = v0 + span
	app.need_draw = true
}

// moves the active marker by `cols` waveform columns
smp_move_marker :: proc(app: ^App, cols: int) {
	p := &app.pads[app.selected]
	if p.sample == nil do return
	smp_fix_view(app)
	span := app.smp_view1 - app.smp_view0
	step := max(span / max(g_smp_wave_w, 1), 1)
	param_undo(app, app.selected)
	lo, hi := pad_sample_range(p)
	if app.smp_marker == 0 {
		lo = clamp(lo + cols * step, 0, hi - 64)
		p.params.start = i32(lo)
	} else {
		hi = clamp(hi + cols * step, lo + 64, p.sample.frames)
		p.params.end = hi >= p.sample.frames ? -1 : i32(hi)
	}
	// keep the marker visible
	m := app.smp_marker == 0 ? lo : hi
	if m < app.smp_view0 || m > app.smp_view1 {
		v0 := clamp(m - span / 2, 0, p.sample.frames - span)
		app.smp_view0 = v0
		app.smp_view1 = v0 + span
	}
	sync_pad(app, app.selected)
	app.dirty = true
	app.need_draw = true
}

draw_sample_view :: proc(app: ^App, r: Rect, now: i64) {
	s := &app.screen
	th := &app.theme
	idx := app.selected
	p := &app.pads[idx]
	cat := cat_color(app, idx)
	in_r := inset(r, 2, 0)

	// title
	x := chip(s, in_r.x, in_r.y, pad_id(idx), th.base, cat)
	x = text_max(s, x + 1, in_r.y, p.name != "" ? p.name : tr("(empty pad)", "（空墊子）"), 30, th.fg, COLOR_KEEP, {.Bold})
	if p.sample != nil {
		lo, hi := pad_sample_range(p)
		x = text(s, x + 2, in_r.y, fmt.tprintf("%.3f s / %.3f s", f64(hi - lo) / SAMPLE_RATE, f64(p.sample.frames) / SAMPLE_RATE), th.dim)
		if p.user do x = text(s, x + 2, in_r.y, p.saved_path != "" ? base_name(p.saved_path) : tr("unsaved", "未儲存"), th.faint)
	}
	text_right_fit(s, x + 3, in_r.x + in_r.w, in_r.y, fmt.tprintf(tr("Recording source: %s", "錄音來源：%s"), rec_source_name(app)), th.faint)

	body := Rect{in_r.x, in_r.y + 2, in_r.w, in_r.h - 2}
	if app.rec_state != .Idle {
		draw_recording_panel(app, body, now)
		return
	}
	if p.sample == nil {
		cy := body.y + body.h / 2 - 2
		text_center(s, body, cy, tr("This pad has no sound", "這個墊子沒有聲音"), th.dim)
		text_center(s, body, cy + 2, tr("Ctrl+R to record (microphone or computer audio)", "Ctrl+R 錄音（麥克風或電腦播放的聲音）"), th.faint)
		text_center(s, body, cy + 3, tr("Ctrl+O to open a file, or drag one onto the terminal", "Ctrl+O 開啟檔案，或直接把檔案拖進終端"), th.faint)
		return
	}
	smp_fix_view(app)
	lo, hi := pad_sample_range(p)

	// overview: whole sample with the visible window
	ov := Rect{body.x, body.y, body.w, 1}
	vx0 := ov.x + app.smp_view0 * ov.w / max(p.sample.frames, 1)
	vx1 := ov.x + (app.smp_view1 * ov.w + p.sample.frames - 1) / max(p.sample.frames, 1)
	for xx in vx0 ..< max(vx1, vx0 + 1) do set_bg(s, xx, ov.y, mix(th.base, th.accent, 0.12))
	draw_mini_wave(s, ov.x, ov.y, ov.w, 1, p.sample, 0, p.sample.frames, mix(th.base, cat, 0.5), cat)

	// big waveform
	footer_h := 3
	wave := Rect{body.x, body.y + 2, body.w, body.h - 2 - footer_h}
	g_smp_wave_w = wave.w
	heads := make([dynamic]int, context.temp_allocator)
	for v in g_voices[:g_nvoices] {
		if v.pad == idx {
			append(&heads, v.pos)
		}
	}
	o := Big_Wave_Opts{
		view_f0 = app.smp_view0, view_f1 = app.smp_view1, sel_f0 = lo, sel_f1 = hi,
		color = cat, sel_bg = mix(th.base, cat, 0.08), marker = th.accent, marker_active = app.smp_marker,
		playheads = heads[:], playhead_color = th.fg, slices = app.slice_marks[:], slice_color = th.warn,
		normalize = false,
	}
	if wave.h >= 2 do draw_big_wave(s, wave, p.sample, th, o)

	// ruler
	ry := wave.y + wave.h
	span := app.smp_view1 - app.smp_view0
	span_ms := f64(span) * 1000 / SAMPLE_RATE
	steps := [?]f64{1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000}
	tick_ms := steps[len(steps) - 1]
	for st in steps {
		if span_ms / st <= f64(wave.w) / 12 {
			tick_ms = st
			break
		}
	}
	t0_ms := f64(app.smp_view0) * 1000 / SAMPLE_RATE
	first := math.ceil(t0_ms / tick_ms) * tick_ms
	for t := first; t < t0_ms + span_ms; t += tick_ms {
		xx := wave.x + int((t - t0_ms) / span_ms * f64(wave.w))
		put(s, xx, ry, '╵', th.faint)
		lbl := t >= 1000 ? fmt.tprintf("%.2fs", t / 1000) : fmt.tprintf("%.0fms", t)
		if xx + 1 + text_width(lbl) < wave.x + wave.w do text(s, xx + 1, ry, lbl, th.faint)
	}

	// marker info + hints
	iy := ry + 1
	x = text(s, body.x, iy, tr("▏start ", "▏起點 "), app.smp_marker == 0 ? th.accent : th.dim)
	x = text(s, x, iy, fmt.tprintf("%.1f ms", f64(lo) * 1000 / SAMPLE_RATE), app.smp_marker == 0 ? th.fg : th.dim, COLOR_KEEP, app.smp_marker == 0 ? {.Bold} : {})
	x = text(s, x + 3, iy, tr("end▕ ", "終點▕ "), app.smp_marker == 1 ? th.accent : th.dim)
	x = text(s, x, iy, fmt.tprintf("%.1f ms", f64(hi) * 1000 / SAMPLE_RATE), app.smp_marker == 1 ? th.fg : th.dim, COLOR_KEEP, app.smp_marker == 1 ? {.Bold} : {})
	zoom := f64(p.sample.frames) / f64(max(span, 1))
	x = text(s, x + 3, iy, fmt.tprintf(tr("zoom ×%.1f", "縮放 ×%.1f"), zoom), th.faint)
	if len(app.slice_marks) > 0 do x = text(s, x + 3, iy, fmt.tprintf(tr("%d slice points", "%d 個切點"), len(app.slice_marks)), th.warn)
	if p.params.reverse do x = text(s, x + 3, iy, tr("⇆ reversed", "⇆ 反向"), th.warn)
	text_right_fit(s, x + 3, body.x + body.w, iy, tr("⏎ actions: normalize / reverse / fades / crop / slice / export", "⏎ 動作選單：標準化 / 反向 / 淡入淡出 / 裁切 / 切片 / 匯出"), th.faint)
}

draw_recording_panel :: proc(app: ^App, r: Rect, now: i64) {
	s := &app.screen
	th := &app.theme
	armed := app.rec_state == .Armed
	blink := (now / 350_000_000) % 2 == 0
	head := armed ? tr("● armed: waiting for sound above the threshold", "● 待命：等聲音超過閾值") : tr("● recording", "● 錄音中")
	col := armed ? (blink ? th.warn : mix(th.base, th.warn, 0.5)) : (blink ? th.rec : mix(th.base, th.rec, 0.6))
	x := text(s, r.x, r.y, head, col, COLOR_KEEP, {.Bold})
	if !armed {
		secs := f64(len(app.rec_buf) / 2) / SAMPLE_RATE
		x = text(s, x + 2, r.y, fmt.tprintf("%.1f s / %.0f s", secs, app.cfg.rec_max_sec), th.fg)
	}
	x = text(s, x + 3, r.y, fmt.tprintf("→ %s", pad_id(app.rec_target)), th.dim)
	text_right_fit(s, x + 3, r.x + r.w, r.y, tr("Ctrl+R stop  Esc cancel", "Ctrl+R 停止  Esc 取消"), th.faint)

	// input meter with threshold
	my := r.y + 2
	text(s, r.x, my, "IN", th.faint)
	mw := r.w - 4
	draw_meter_h(s, r.x + 3, my, mw, app.rec_level, app.rec_level, th)
	// threshold mark on the dB scale used by draw_meter_h (-48..0)
	tpos := clampf((app.cfg.rec_threshold + 48) / 48, 0, 1)
	tx := r.x + 3 + int(tpos * f32(mw - 1))
	put(s, tx, my - 1, '▼', th.warn)
	text(s, tx + 2, my - 1, fmt.tprintf(tr("threshold %.0f dB", "閾值 %.0f dB"), app.cfg.rec_threshold), th.warn)

	// scrolling input waveform (newest on the right)
	wr := Rect{r.x, my + 2, r.w, r.h - 4}
	if wr.h < 2 do return
	half := wr.h / 2
	cy := wr.y + half
	thr := db_to_lin(app.cfg.rec_threshold)
	n := len(app.rec_view)
	for cx in 0 ..< wr.w {
		i := n - wr.w + cx
		if i < 0 do continue
		v := clampf(math.sqrt(app.rec_view[i]), 0, 1)
		e := int(math.round(v * f32(half * 8)))
		c := app.rec_view[i] >= thr ? (armed ? th.warn : th.rec) : th.dim
		for k in 0 ..< half {
			fe := clamp(e - k * 8, 0, 8)
			if fe == 0 do break
			put(s, wr.x + cx, cy - 1 - k, EIGHTHS_UP[fe], c)
			if fe == 8 {
				put(s, wr.x + cx, cy + k, '█', c)
			} else {
				put(s, wr.x + cx, cy + k, EIGHTHS_UP[8 - fe], th.base, c)
			}
		}
	}
	// threshold lines
	tl := int(math.sqrt(thr) * f32(half))
	if tl < half {
		for cx in 0 ..< wr.w {
			c := get_cell(s, wr.x + cx, cy - 1 - tl)
			if c != nil && c.r == ' ' do put(s, wr.x + cx, cy - 1 - tl, '╌', mix(th.base, th.warn, 0.5))
			c2 := get_cell(s, wr.x + cx, cy + tl)
			if c2 != nil && c2.r == ' ' do put(s, wr.x + cx, cy + tl, '╌', mix(th.base, th.warn, 0.5))
		}
	}
}
