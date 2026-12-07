// The SEQ view: a step grid of the current pattern (one row per pad of the
// bank), with the pattern fields (BPM, swing, bars, …) along the top.
package zzla

import "core:fmt"

STEP_TICKS :: TICKS_PER_BAR / 16

Seq_Field :: enum u8 { Pattern, Bpm, Swing, Bars, Quantize, Metro, Count_In }
SEQ_FIELD_NAMES := [Seq_Field]Bilingual{
	.Pattern  = {"Pattern", "Pattern"},
	.Bpm      = {"BPM", "BPM"},
	.Swing    = {"Swing", "Swing"},
	.Bars     = {"Bars", "小節"},
	.Quantize = {"Quantize", "量化"},
	.Metro    = {"Metronome", "節拍器"},
	.Count_In = {"Count-in", "預備拍"},
}

seq_field_value :: proc(app: ^App, f: Seq_Field) -> string {
	p := cur_pattern(app)
	switch f {
	case .Pattern: return fmt.tprintf("P%02d", app.cur_pat + 1)
	case .Bpm: return fmt_num(p.bpm)
	case .Swing: return fmt.tprintf("%.0f%%", p.swing)
	case .Bars: return fmt.tprintf("%d", p.bars)
	case .Quantize: return quantize_name(app.cfg.quantize)
	case .Metro: return app.metro ? tr("on", "開") : tr("off", "關")
	case .Count_In: return app.cfg.count_in ? tr("1 bar", "1 小節") : tr("off", "關")
	}
	return ""
}

seq_adjust_field :: proc(app: ^App, dir: int, big: bool) {
	p := cur_pattern(app)
	switch Seq_Field(app.seq_field) {
	case .Pattern:
		select_pattern(app, (app.cur_pat + dir + MAX_PATTERNS) % MAX_PATTERNS)
		toastf(app, tr("Pattern %02d (%d notes)", "Pattern %02d（%d 個音符）"), app.cur_pat + 1, len(cur_pattern(app).notes))
	case .Bpm:
		set_bpm(app, p.bpm + f32(dir) * (big ? 10 : 1))
	case .Swing:
		set_swing(app, p.swing + f32(dir) * (big ? 5 : 1))
	case .Bars:
		cur := 0
		for b, i in VALID_BARS {
			if b == p.bars {
				cur = i
			}
		}
		nb := VALID_BARS[clamp(cur + dir, 0, len(VALID_BARS) - 1)]
		if nb != p.bars {
			push_undo_pattern(app, app.cur_pat, pattern_clone(p), tr("Bars", "小節數"))
			pattern_set_bars(p, nb)
			sync_pattern(app)
			app.dirty = true
		}
	case .Quantize:
		q := (int(app.cfg.quantize) + dir + len(Quantize)) % len(Quantize)
		set_quantize(app, Quantize(q))
		config_save(&app.cfg)
	case .Metro:
		set_metronome(app, !app.metro)
	case .Count_In:
		app.cfg.count_in = !app.cfg.count_in
		config_save(&app.cfg)
	}
	app.need_draw = true
}

// toggles the note under the cursor
seq_toggle :: proc(app: ^App, accent: bool) {
	p := cur_pattern(app)
	pad := app.bank * 16 + app.seq_row
	t0 := app.seq_step * STEP_TICKS
	snap := pattern_clone(p)
	if pattern_find(p, pad, t0, t0 + STEP_TICKS) >= 0 {
		pattern_remove_range(p, pad, t0, t0 + STEP_TICKS)
		push_undo_pattern(app, app.cur_pat, snap, tr("Delete note", "刪除音符"))
	} else {
		vel := accent ? app.cfg.accent : app.cfg.velocity
		pattern_add(p, t0, pad, vel)
		push_undo_pattern(app, app.cur_pat, snap, tr("Add note", "加音符"))
		if app.pads[pad].sample != nil do trigger_pad_ui(app, pad, vel)
	}
	sync_pattern(app)
	app.dirty = true
	app.need_draw = true
	control_event(&app.ctl, "pattern.changed", fmt.tprintf(`{{"pattern":%d}}`, app.cur_pat + 1))
}

seq_clear_cell :: proc(app: ^App) {
	p := cur_pattern(app)
	pad := app.bank * 16 + app.seq_row
	t0 := app.seq_step * STEP_TICKS
	if pattern_find(p, pad, t0, t0 + STEP_TICKS) < 0 do return
	snap := pattern_clone(p)
	pattern_remove_range(p, pad, t0, t0 + STEP_TICKS)
	push_undo_pattern(app, app.cur_pat, snap, tr("Delete note", "刪除音符"))
	sync_pattern(app)
	app.dirty = true
	app.need_draw = true
}

seq_velocity :: proc(app: ^App, delta: int) {
	p := cur_pattern(app)
	pad := app.bank * 16 + app.seq_row
	t0 := app.seq_step * STEP_TICKS
	i := pattern_find(p, pad, t0, t0 + STEP_TICKS)
	if i < 0 do return
	if !undo_can_merge(app, .Pattern, app.cur_pat) {
		push_undo_pattern(app, app.cur_pat, pattern_clone(p), tr("Velocity", "力度"))
	}
	p.notes[i].vel = u8(clamp(int(p.notes[i].vel) + delta, 1, 127))
	sync_pattern(app)
	app.dirty = true
	app.need_draw = true
}

seq_move :: proc(app: ^App, drow, dstep: int) {
	p := cur_pattern(app)
	steps := p.bars * 16
	app.seq_row = clamp(app.seq_row + drow, 0, 15)
	app.seq_step = (app.seq_step + dstep + steps) % steps
	app.need_draw = true
}

draw_seq_view :: proc(app: ^App, r: Rect, now: i64) {
	s := &app.screen
	th := &app.theme
	p := cur_pattern(app)
	in_r := inset(r, 2, 0)
	steps := p.bars * 16
	app.seq_step = clamp(app.seq_step, 0, steps - 1)

	// fields line
	x := in_r.x
	for f in Seq_Field {
		selected := int(f) == app.seq_field
		lbl := tr(SEQ_FIELD_NAMES[f])
		val := seq_field_value(app, f)
		if selected {
			x = chip(s, x, in_r.y, fmt.tprintf("%s %s", lbl, val), th.base, th.accent)
		} else {
			x = text(s, x + 1, in_r.y, lbl, th.faint)
			x = text(s, x + 1, in_r.y, val, th.fg) + 1
		}
		x += 1
		if x > in_r.x + in_r.w - 10 do break
	}

	label_w := in_r.w >= 100 ? 16 : 10
	grid_x := in_r.x + label_w
	avail := in_r.w - label_w
	cw := 3
	bar_w :: proc(cw: int) -> int { return 16 * cw + 3 + 1 }
	if avail < bar_w(3) * min(p.bars, 2) do cw = 2
	bars_vis := clamp(avail / bar_w(cw), 1, p.bars)
	// keep the cursor's bar in view
	cur_bar := app.seq_step / 16
	if cur_bar < app.seq_page * bars_vis || cur_bar >= (app.seq_page + 1) * bars_vis do app.seq_page = cur_bar / bars_vis
	first_bar := app.seq_page * bars_vis
	pages := (p.bars + bars_vis - 1) / bars_vis

	step_x :: proc(grid_x, cw, local_step: int) -> int {
		bar := local_step / 16
		st := local_step % 16
		return grid_x + bar * (16 * cw + 4) + st * cw + st / 4
	}

	tick := engine_tick(app.engine)
	playing := app.playing
	play_step := -1
	if playing && tick >= 0 do play_step = int(tick) / STEP_TICKS

	// header: bar.beat numbers
	hy := in_r.y + 2
	hx := in_r.x
	for lb in 0 ..< bars_vis {
		bar := first_bar + lb
		if bar >= p.bars do break
		for beat in 0 ..< 4 {
			sx := step_x(grid_x, cw, lb * 16 + beat * 4)
			pulse := playing && play_step >= 0 && play_step / 4 == bar * 4 + beat
			col := beat == 0 ? th.dim : th.faint
			if pulse do col = mix(col, th.accent, 0.4 + app.beat_flash * 0.6)
			hx = text(s, sx, hy, fmt.tprintf("%d.%d", bar + 1, beat + 1), col, COLOR_KEEP, beat == 0 ? {.Bold} : {})
		}
	}
	if pages > 1 do text_right_fit(s, hx + 2, in_r.x + in_r.w, hy, fmt.tprintf(tr("page %d/%d  PgUp/PgDn", "頁 %d/%d  PgUp/PgDn"), app.seq_page + 1, pages), th.faint)

	// rows: as many pads as fit, scrolled to the cursor
	rows_y := hy + 1
	rows_h := in_r.h - (rows_y - in_r.y) - 2
	if rows_h < 1 do return
	nrows := min(16, rows_h)
	first_row := clamp(app.seq_row - nrows / 2, 0, 16 - nrows)
	// note lookup: per visible step, per row, max velocity and whether off-grid
	Cell_Info :: struct { vel: u8, off: bool }
	cells := make([]Cell_Info, 16 * steps, context.temp_allocator)
	for n in p.notes {
		slot := int(n.pad) - app.bank * 16
		if slot < 0 || slot >= 16 do continue
		st := int(n.tick) / STEP_TICKS
		if st < 0 || st >= steps do continue
		c := &cells[slot * steps + st]
		c.vel = max(c.vel, n.vel)
		if int(n.tick) % STEP_TICKS != 0 do c.off = true
	}
	for i in 0 ..< nrows {
		row := first_row + i
		pad := app.bank * 16 + row
		y := rows_y + i
		cat := cat_color(app, pad)
		is_cur := row == app.seq_row
		flash := pad_flash(app, pad, now)
		lcol := is_cur ? th.fg : th.dim
		if flash > 0 do lcol = mix(lcol, cat, flash)
		put(s, in_r.x, y, '▌', mix(th.base, cat, app.pads[pad].sample != nil ? 0.9 : 0.25))
		text(s, in_r.x + 2, y, pad_id(pad), lcol, COLOR_KEEP, is_cur ? {.Bold} : {})
		if label_w > 10 do text_max(s, in_r.x + 6, y, app.pads[pad].name, label_w - 7, is_cur ? th.fg : th.faint)
		for lb in 0 ..< bars_vis {
			bar := first_bar + lb
			if bar >= p.bars do break
			for st in 0 ..< 16 {
				gs := bar * 16 + st
				sx := step_x(grid_x, cw, lb * 16 + st)
				c := cells[row * steps + gs]
				bgc := COLOR_KEEP
				if gs == play_step do bgc = mix(th.base, th.accent, 0.16)
				if is_cur && gs == app.seq_step do bgc = mix(th.base, th.accent, 0.45)
				if c.vel > 0 {
					v := f32(c.vel) / 127
					col := mix(th.base, cat, 0.3 + 0.7 * v)
					if gs == play_step do col = mix(col, th.fg, 0.35)
					for k in 0 ..< cw - 1 do put(s, sx + k, y, c.off ? '▌' : '█', col, bgc)
					put(s, sx + cw - 1, y, ' ', th.fg, bgc)
				} else {
					dot := st % 4 == 0 ? '·' : '∙'
					dcol := st % 4 == 0 ? th.faint : th.border
					put(s, sx, y, st % 4 == 0 ? dot : '·', dcol, bgc)
					for k in 1 ..< cw do put(s, sx + k, y, ' ', th.fg, bgc)
				}
			}
			// bar separator
			if lb < bars_vis - 1 do put(s, step_x(grid_x, cw, lb * 16 + 15) + cw, y, '│', th.border)
		}
	}
	if first_row > 0 do text(s, in_r.x + 2, rows_y - 1, "▲", th.faint)
	if first_row + nrows < 16 do text(s, in_r.x + 2, rows_y + nrows, "▼", th.faint)

	// cursor info
	iy := in_r.y + in_r.h - 1
	pad := app.bank * 16 + app.seq_row
	bar := app.seq_step / 16 + 1
	beat := (app.seq_step % 16) / 4 + 1
	six := app.seq_step % 4 + 1
	x = text(s, in_r.x, iy, fmt.tprintf("%s %s", pad_id(pad), app.pads[pad].name), th.dim)
	x = text(s, x + 2, iy, fmt.tprintf("%d.%d.%d", bar, beat, six), th.fg)
	if i := pattern_find(p, pad, app.seq_step * STEP_TICKS, (app.seq_step + 1) * STEP_TICKS); i >= 0 {
		x = text(s, x + 2, iy, fmt.tprintf(tr("velocity %d", "力度 %d"), p.notes[i].vel), th.fg)
	}
	x = text(s, x + 2, iy, fmt.tprintf(tr("%d notes", "%d 個音符"), len(p.notes)), th.faint)
	if app.rec do x = text(s, x + 2, iy, tr("recording: your hits go into the pattern", "錄音中：敲墊子就會寫進來"), th.rec)
	if app.erase_mode do x = text(s, x + 2, iy, tr("erase mode: hold a pad to erase its notes as they pass", "擦除模式：按住墊子會擦掉經過的音符"), th.warn)
	text_right_fit(s, x + 3, in_r.x + in_r.w, iy, tr("⏎ add/del  ⇧⏎ accent  ⇧↑↓ velocity  F3 menu", "⏎ 加/刪  ⇧⏎ 重音  ⇧↑↓ 力度  F3 選單"), th.faint)
}
