// The PADS view: the 4×4 pad grid of the current bank, and the inspector for
// the selected pad (big waveform + parameters). Also the pad parameter model
// shared with the control socket.
package zzla

import "core:fmt"
import "core:math"

// ================================================================ pad parameters

Param_Id :: enum u8 {
	Gain,
	Pan,
	Tune,
	Mode,
	Choke,
	Attack,
	Release,
	Reverse,
	Vel_Sens,
	Start,
	End,
}

PARAM_LABELS := [Param_Id]string{
	.Gain     = "gain",
	.Pan      = "pan",
	.Tune     = "tune",
	.Mode     = "mode",
	.Choke    = "choke",
	.Attack   = "attack",
	.Release  = "release",
	.Reverse  = "reverse",
	.Vel_Sens = "vel sens",
	.Start    = "start",
	.End      = "end",
}

frames_to_ms :: proc(frames: int) -> f64 {
	return f64(frames) * 1000 / SAMPLE_RATE
}

// The value of a parameter as shown in the inspector.
param_value_text :: proc(p: ^App_Pad, id: Param_Id) -> string {
	pp := &p.params
	switch id {
	case .Gain:
		if pp.gain_db <= -60 {
			return "-∞ dB"
		}
		return fmt.tprintf("%+.1f dB", pp.gain_db)
	case .Pan:
		if abs(pp.pan) < 0.005 {
			return "C"
		}
		side := pp.pan < 0 ? "L" : "R"
		return fmt.tprintf("%s %d", side, int(math.round(abs(pp.pan) * 100)))
	case .Tune:
		return fmt.tprintf("%+.2f st", pp.tune)
	case .Mode:
		return pad_mode_name(pp.mode)
	case .Choke:
		if pp.choke == 0 {
			return "–"
		}
		return fmt.tprintf(tr("group %d", "第 %d 組"), pp.choke)
	case .Attack:
		return fmt.tprintf("%.0f ms", pp.attack_ms)
	case .Release:
		return fmt.tprintf("%.0f ms", pp.release_ms)
	case .Reverse:
		return pp.reverse ? tr("on", "開") : tr("off", "關")
	case .Vel_Sens:
		return fmt.tprintf("%.2f", pp.vel_sens)
	case .Start:
		return fmt.tprintf("%.1f ms", frames_to_ms(int(pp.start)))
	case .End:
		_, hi := pad_sample_range(p)
		if pp.end < 0 {
			return fmt.tprintf(tr("%.1f ms (end)", "%.1f ms 到尾"), frames_to_ms(hi))
		}
		return fmt.tprintf("%.1f ms", frames_to_ms(hi))
	}
	return ""
}

// Where a parameter sits in its range (0..1) for the little bar next to it.
// `centered` bars grow from the middle (pan, tune); `show` is false for
// parameters that are a choice rather than an amount.
param_bar :: proc(p: ^App_Pad, id: Param_Id) -> (t: f32, centered: bool, show: bool) {
	pp := &p.params
	switch id {
	case .Gain:     return (pp.gain_db + 48) / 54, false, true
	case .Pan:      return (pp.pan + 1) / 2, true, true
	case .Tune:     return (pp.tune + 24) / 48, true, true
	case .Attack:   return math.sqrt(pp.attack_ms / 500), false, true
	case .Release:  return math.sqrt(pp.release_ms / 2000), false, true
	case .Vel_Sens: return pp.vel_sens, false, true
	case .Start, .End:
		if p.sample == nil || p.sample.frames == 0 {
			return 0, false, false
		}
		lo, hi := pad_sample_range(p)
		v := id == .Start ? lo : hi
		return f32(v) / f32(p.sample.frames), false, true
	case .Mode, .Choke, .Reverse:
	}
	return 0, false, false
}

// Saves the pad for undo, unless this tweak continues the previous one.
param_undo :: proc(app: ^App, pad: int) {
	if !undo_can_merge(app, .Pad, pad) {
		push_undo_pad(app, pad, tr("Parameter", "參數"))
	}
}

// One step of a parameter in direction `dir` (-1 or +1); `big` is the Shift step.
adjust_param :: proc(app: ^App, pad: int, id: Param_Id, dir: int, big: bool) {
	p := &app.pads[pad]
	if p.sample == nil {
		toast(app, tr("This pad has no sound", "這個墊子沒有聲音"))
		return
	}
	param_undo(app, pad)

	pp := &p.params
	d := f32(dir)
	switch id {
	case .Gain:
		pp.gain_db = clampf(pp.gain_db + d * (big ? 3 : 0.5), -60, 6)
	case .Pan:
		pan := pp.pan + d * (big ? 0.25 : 0.05)
		pp.pan = clampf(math.round(pan * 100) / 100, -1, 1)
	case .Tune:
		pp.tune = clampf(math.round(pp.tune + d * (big ? 12 : 1)), -24, 24)
	case .Mode:
		pp.mode = Pad_Mode((int(pp.mode) + dir + len(Pad_Mode)) % len(Pad_Mode))
	case .Choke:
		pp.choke = u8(clamp(int(pp.choke) + dir, 0, 8))
	case .Attack:
		pp.attack_ms = clampf(pp.attack_ms + d * (big ? 10 : 1), 0, 500)
	case .Release:
		pp.release_ms = clampf(pp.release_ms + d * (big ? 50 : 5), 0, 2000)
	case .Reverse:
		pp.reverse = !pp.reverse
	case .Vel_Sens:
		sens := pp.vel_sens + d * (big ? 0.2 : 0.05)
		pp.vel_sens = clampf(math.round(sens * 100) / 100, 0, 1)
	case .Start, .End:
		lo, hi := pad_sample_range(p)
		step := (big ? 20 : 1) * SAMPLE_RATE / 1000 // 1 ms, or 20 ms
		if id == .Start {
			pp.start = i32(clamp(lo + dir * step, 0, hi - 64))
		} else {
			end := clamp(hi + dir * step, lo + 64, p.sample.frames)
			pp.end = end >= p.sample.frames ? -1 : i32(end)
		}
	}

	sync_pad(app, pad)
	app.dirty = true
	app.need_draw = true
	control_event(&app.ctl, "pad.changed", fmt.tprintf(`{{"pad":"%s","param":"%s"}}`, pad_id(pad), PARAM_LABELS[id]))
}

// ================================================================ the view

// Pads are laid out like an MPC: slot 1 (A01) is bottom-left, slot 16 top-right.
grid_slot :: proc(row, col: int) -> int {
	return (3 - row) * 4 + col
}

draw_pads_view :: proc(app: ^App, r: Rect, now: i64) {
	grid := r
	if r.w >= 120 {
		// wide: pads on the left, inspector on the right
		inspector_w := clamp(r.w * 38 / 100, 44, 72)
		grid.w = r.w - inspector_w
		draw_pad_grid(app, inset(grid, 1, 0), now)
		draw_pad_inspector(app, inset(Rect{r.x + grid.w, r.y, inspector_w, r.h}, 1, 0), now)
		return
	}
	if r.h >= 12 {
		// narrow: one line under the pads for the selected parameter
		grid.h -= 1
		draw_param_line(app, Rect{r.x + 1, r.y + r.h - 1, r.w - 2, 1})
	}
	draw_pad_grid(app, inset(grid, 1, 0), now)
}

draw_pad_grid :: proc(app: ^App, r: Rect, now: i64) {
	gap := r.w >= 70 ? 1 : 0
	card_w := (r.w - gap * 3) / 4
	card_h := r.h / 4
	if card_w < 8 || card_h < 2 {
		return
	}
	for row in 0 ..< 4 {
		for col in 0 ..< 4 {
			slot := grid_slot(row, col)
			card := Rect{r.x + col * (card_w + gap), r.y + row * card_h, card_w, card_h}
			draw_pad_card(app, card, app.bank * 16 + slot, slot, now)
		}
	}
}

// A pad: key cap and id in the border, name, and a mini waveform that the
// playhead sweeps across. Hitting it flashes the whole card in its role colour.
draw_pad_card :: proc(app: ^App, r: Rect, idx, slot: int, now: i64) {
	s  := &app.screen
	th := &app.theme
	p  := &app.pads[idx]

	cat      := cat_color(app, idx)
	flash    := pad_flash(app, idx, now)
	selected := idx == app.selected
	empty    := p.sample == nil

	bg := th.panel
	border := th.border
	if selected {
		border = th.accent
	} else if !empty {
		border = mix(th.border, cat, 0.35)
	}
	if flash > 0 {
		bg = mix(th.panel, cat, 0.18 + flash * 0.55)
		border = mix(border, mix(cat, th.fg, 0.4), flash)
	}
	fill(s, r, ' ', th.fg, bg)
	if r.h >= 3 {
		box(s, r, border, bg, selected ? .Heavy : .Rounded)
	}

	// title: key cap, pad id, mode badge
	x := r.x + 2
	if key, ok := keymap_first_key(&app.keymap, slot); ok {
		cap_fg, cap_bg := th.fg, mix(th.panel2, th.fg, 0.12)
		if selected {
			cap_fg, cap_bg = th.base, th.accent
		}
		if flash > 0.3 {
			cap_fg, cap_bg = th.base, mix(cat, th.fg, 0.3)
		}
		x = chip(s, x, r.y, key_label(key), cap_fg, cap_bg) + 1
	}
	text(s, x, r.y, pad_id(idx), selected ? th.accent : th.dim, COLOR_KEEP, selected ? {.Bold} : {})
	if !empty {
		badge := pad_badge(p)
		if badge != "" {
			text_right(s, r.x + r.w - 2, r.y, badge, mix(bg, th.fg, 0.55))
		}
	}

	inner := inset(r, 2, 1)
	if r.h < 3 {
		inner = Rect{r.x + 1, r.y + 1, r.w - 2, r.h - 1}
	}
	if inner.h <= 0 {
		return
	}
	if empty {
		text_max(s, inner.x, inner.y, "—", inner.w, th.faint)
		return
	}

	name_col := mix(th.fg, cat, 0.25)
	if flash > 0.3 {
		name_col = mix(name_col, th.fg, flash)
	}
	text_max(s, inner.x, inner.y, p.name, inner.w, name_col, COLOR_KEEP, flash > 0.5 ? {.Bold} : {})

	wave_rows := min(inner.h - 1, 8) // draw_mini_wave draws at most 8 rows
	if wave_rows <= 0 {
		return
	}
	lo, hi := pad_sample_range(p)
	played_x := -1
	if pos, _ := pad_playhead(idx); pos >= 0 && hi > lo {
		offset := p.params.reverse ? hi - pos : pos - lo
		played_x = int(i64(clamp(offset, 0, hi - lo)) * i64(inner.w) / i64(hi - lo))
	}
	draw_mini_wave(s, inner.x, inner.y + 1, inner.w, wave_rows, p.sample, lo, hi, mix(bg, cat, 0.6), mix(cat, th.fg, 0.45), played_x)
}

// Short note in the card title: playback mode and choke group.
pad_badge :: proc(p: ^App_Pad) -> string {
	mode := ""
	switch p.params.mode {
	case .Oneshot:
	case .Hold: mode = "hold"
	case .Loop: mode = "∞"
	}
	if p.params.choke == 0 {
		return mode
	}
	return fmt.tprintf("%s c%d", mode, p.params.choke)
}

draw_pad_inspector :: proc(app: ^App, r: Rect, now: i64) {
	s   := &app.screen
	th  := &app.theme
	idx := app.selected
	p   := &app.pads[idx]
	cat := cat_color(app, idx)

	box(s, r, th.border)
	x := chip(s, r.x + 2, r.y, pad_id(idx), th.base, cat)
	text_max(s, x + 1, r.y, p.name != "" ? p.name : tr("(empty)", "（空）"), r.w - (x - r.x) - 4, th.fg, COLOR_KEEP, {.Bold})
	if p.role != .None {
		text_right(s, r.x + r.w - 3, r.y, role_name(p.role), mix(th.base, cat, 0.8))
	}

	in_r := inset(r, 2, 1)
	if p.sample == nil {
		text(s, in_r.x, in_r.y + 1, tr("This pad has no sound yet.", "這個墊子還沒有聲音。"), th.dim)
		text(s, in_r.x, in_r.y + 3, tr("· drag an audio file onto the terminal", "· 拖一個音訊檔案到終端上"), th.faint)
		text(s, in_r.x, in_r.y + 4, tr("· Ctrl+O to open a file", "· Ctrl+O 開啟檔案"), th.faint)
		text(s, in_r.x, in_r.y + 5, tr("· Ctrl+R in the SAMPLE view to record", "· 到 SAMPLE 檢視按 Ctrl+R 錄音"), th.faint)
		return
	}

	// vertical budget: waveform, one info line, (mini sequencer), parameters
	n_params   := len(Param_Id)
	param_rows := min(n_params, max(in_r.h - 6, 3))
	wave_h     := in_r.h - param_rows - 2
	MINI_SEQ_H :: 5
	show_mini_seq := app.screen.w >= 160 && wave_h >= 12
	if show_mini_seq {
		wave_h -= MINI_SEQ_H
	}

	lo, hi := pad_sample_range(p)
	heads: [1]int
	opts := Big_Wave_Opts{
		view_f0        = 0,
		view_f1        = p.sample.frames,
		sel_f0         = lo,
		sel_f1         = hi,
		color          = cat,
		sel_bg         = mix(th.base, cat, 0.07),
		marker         = th.accent,
		marker_active  = -1,
		playhead_color = th.fg,
		slice_color    = th.faint,
		normalize      = true,
	}
	if pos, _ := pad_playhead(idx); pos >= 0 {
		heads[0] = pos
		opts.playheads = heads[:]
	}
	if wave_h >= 2 {
		draw_big_wave(s, Rect{in_r.x, in_r.y, in_r.w, wave_h}, p.sample, th, opts)
	}

	y := in_r.y + max(wave_h, 0)
	info := fmt.tprintf(tr("%.3f s · peak %.1f dB", "%.3f 秒 · 峰值 %.1f dB"), f64(hi - lo) / SAMPLE_RATE, lin_to_db(p.sample.peak))
	text_max(s, in_r.x, y, info, in_r.w, th.faint)
	y += 1
	if show_mini_seq {
		draw_mini_seq(app, Rect{in_r.x, y, in_r.w, MINI_SEQ_H})
		y += MINI_SEQ_H
	}

	// parameter list, scrolled so the selection stays visible
	first := clamp(app.param_sel - param_rows + 1, 0, n_params - param_rows)
	first = min(first, app.param_sel)
	LABEL_W :: 10
	VALUE_W :: 15
	for i in 0 ..< param_rows {
		pi := first + i
		if pi >= n_params {
			break
		}
		id := Param_Id(pi)
		row_y := y + 1 + i
		selected := pi == app.param_sel
		if selected {
			fill(s, Rect{in_r.x - 1, row_y, in_r.w + 2, 1}, ' ', th.fg, th.panel2)
			put(s, in_r.x, row_y, '▸', th.accent)
		}
		text(s, in_r.x + 2, row_y, PARAM_LABELS[id], selected ? th.fg : th.dim)
		value_x := in_r.x + 2 + LABEL_W
		text(s, value_x, row_y, param_value_text(p, id), selected ? th.fg : th.dim, COLOR_KEEP, selected ? {.Bold} : {})

		t, centered, show := param_bar(p, id)
		bar_x := value_x + VALUE_W
		bar_w := in_r.x + in_r.w - bar_x
		if show && bar_w >= 6 {
			bar_col := selected ? mix(cat, th.fg, 0.2) : mix(th.base, cat, 0.7)
			draw_value_bar(s, bar_x, row_y, bar_w, t, bar_col, th.border, centered)
		}
	}
}

// Narrow terminals: the selected pad and parameter on one line.
draw_param_line :: proc(app: ^App, r: Rect) {
	s  := &app.screen
	th := &app.theme
	p  := &app.pads[app.selected]

	x := chip(s, r.x, r.y, pad_id(app.selected), th.base, cat_color(app, app.selected))
	x = text_max(s, x + 1, r.y, p.name, 16, th.fg) + 2
	if p.sample == nil {
		return
	}
	id := Param_Id(app.param_sel)
	x = text(s, x, r.y, "↑↓", th.faint) + 1
	x = text(s, x, r.y, PARAM_LABELS[id], th.dim) + 1
	x = text(s, x, r.y, "◂ ", th.faint)
	x = text(s, x, r.y, param_value_text(p, id), th.fg, COLOR_KEEP, {.Bold})
	text(s, x, r.y, " ▸", th.faint)
}

// Overview of the current pattern for this bank (shown at ≥ 160 columns).
// The 16 pads are folded into half-block lanes, two lanes per text row,
// A01 at the bottom; brighter = louder.
draw_mini_seq :: proc(app: ^App, r: Rect) {
	s   := &app.screen
	th  := &app.theme
	pat := cur_pattern(app)
	length := pattern_length(pat)
	rows := r.h - 1
	cols := r.w
	if length <= 0 || cols < 8 || rows < 1 {
		return
	}
	text(s, r.x, r.y, fmt.tprintf(tr("P%02d · %d bars", "P%02d · %d 小節"), app.cur_pat + 1, pat.bars), th.faint)

	// loudest note per (lane, column), and which pad it belongs to
	Cell :: struct {
		vel: f32,
		pad: int,
	}
	lanes := rows * 2
	cells := make([]Cell, lanes * cols, context.temp_allocator)
	for n in pat.notes {
		slot := int(n.pad) - app.bank * 16
		if slot < 0 || slot >= 16 {
			continue
		}
		lane := slot * lanes / 16
		col := clamp(int(n.tick) * cols / length, 0, cols - 1)
		c := &cells[lane * cols + col]
		v := f32(n.vel) / 127
		if v > c.vel {
			c^ = Cell{v, int(n.pad)}
		}
	}

	tick := engine_tick(app.engine)
	for row in 0 ..< rows {
		// lane 2k+1 is the upper half of a row, lane 2k the lower half
		upper_lane := (rows - 1 - row) * 2 + 1
		lower_lane := upper_lane - 1
		for col in 0 ..< cols {
			t0 := length * col / cols
			t1 := length * (col + 1) / cols
			bg := th.base
			if app.playing && tick >= f64(t0) && tick < f64(t1) {
				bg = mix(th.base, th.accent, 0.25)
			}
			up := cells[upper_lane * cols + col]
			lo := cells[lower_lane * cols + col]
			x, y := r.x + col, r.y + 1 + row
			if up.vel == 0 && lo.vel == 0 {
				on_beat := t0 % PPQN == 0 || t0 / PPQN != (t1 - 1) / PPQN
				put(s, x, y, on_beat ? '·' : ' ', th.border, bg)
				continue
			}
			fg := bg
			if up.vel > 0 {
				fg = mix(th.base, cat_color(app, up.pad), 0.4 + up.vel * 0.6)
			}
			lower_bg := bg
			if lo.vel > 0 {
				lower_bg = mix(th.base, cat_color(app, lo.pad), 0.4 + lo.vel * 0.6)
			}
			put(s, x, y, '▀', fg, lower_bg)
		}
	}
}
