// Turns input events into actions: global shortcuts first, then the open
// overlay, then the current view. Pad keys never come here: the input thread
// sends them straight to the audio engine and only reports them for display.
package zzla

import "core:fmt"
import "core:os"

handle_ui_event :: proc(app: ^App, ev: ^UI_Event) {
	switch ev.kind {
	case .Pad_Hit:
		p := &app.pads[ev.pad]
		p.hit_t = now_ns()
		p.hit_vel = f32(ev.vel) / 127
		p.held = !ev.midi && p.params.mode == .Hold
		on_pad_hit_select(app, ev.pad)
		source := ev.midi ? "midi" : "keyboard"
		control_event(&app.ctl, "pad.hit", fmt.tprintf(`{{"pad":"%s","vel":%d,"source":"%s"}}`, pad_id(ev.pad), ev.vel, source))
		app.need_draw = true
	case .Pad_Release:
		app.pads[ev.pad].held = false
		app.need_draw = true
	case .Erase_Hit:
		app.pads[ev.pad].hit_t = now_ns()
		app.pads[ev.pad].hit_vel = 0.3
		app.need_draw = true
	case .Paste:
		if app.overlay == .Prompt {
			prompt_paste(app, ev.str)
			return
		}
		path := paste_to_path(ev.str)
		if os.exists(path) && !os.is_dir(path) {
			if app.overlay != .None do close_overlay(app)
			import_file(app, path, app.selected)
		} else if os.is_dir(path) {
			if app.overlay != .None do close_overlay(app)
			delete(g_last_browse_dir)
			g_last_browse_dir = fmt.aprint(path)
			open_files(app, app.selected)
		} else {
			toast(app, tr("The pasted text is not an audio file path (drag a file onto the terminal to import it)", "貼上的不是音訊檔案路徑（把檔案拖進終端即可匯入）"))
		}
	case .Key:
		handle_key(app, ev.key)
	}
}

on_pad_hit_select :: proc(app: ^App, pad: int) {
	switch app.view {
	case .Pads, .Sample:
		if app.rec_state == .Idle do select_pad(app, pad)
	case .Seq:
		if pad / 16 == app.bank do app.seq_row = pad % 16
		app.selected = pad
	case .Kits, .Settings:
		app.selected = pad
	}
}

request_quit :: proc(app: ^App) {
	now := now_ns()
	if app.dirty && now - app.quit_armed_t > 2_500_000_000 {
		app.quit_armed_t = now
		toast(app, tr("Unsaved changes: press Ctrl+Q again to quit, or Ctrl+S to save", "有未儲存的修改：再按一次 Ctrl+Q 退出，或 Ctrl+S 儲存"), true)
		return
	}
	app.quit = true
}

is_nav_key :: proc(k: Key) -> bool {
	switch k {
	case KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_PGUP, KEY_PGDN, KEY_BACKSPACE:
		return true
	}
	return false
}

handle_key :: proc(app: ^App, k: Key_Event) {
	if key_is_modifier(k.key) && app.overlay != .Key_Test do return
	if app.overlay == .Key_Test {
		// the test wants press and release of everything except our own shortcut
		mods := mods_without_locks(k.mods)
		if k.key == 'k' && .Ctrl in mods {
			if k.kind == .Press do close_overlay(app)
			return
		}
		key_test_key(app, k)
		return
	}
	if k.kind == .Release do return
	if k.kind == .Repeat && !is_nav_key(k.key) do return
	app.need_draw = true
	mods := mods_without_locks(k.mods)
	ctrl := .Ctrl in mods
	shift := .Shift in mods

	// modal overlays first
	switch app.overlay {
	case .None, .Perf, .Key_Test:
	case .Help:
		help_key(app, k)
		return
	case .Learn:
		learn_key(app, k)
		return
	case .Menu:
		menu_key(app, k)
		return
	case .Files:
		files_key(app, k)
		return
	case .Prompt:
		prompt_key(app, k)
		return
	}

	// ---- global shortcuts
	if ctrl {
		switch k.key {
		case 'q', 'c':
			request_quit(app)
			return
		case KEY_SPACE:
			toggle_play(app)
			return
		case 'r':
			if app.view == .Sample {
				sample_record_toggle(app)
			} else {
				toggle_seq_record(app)
			}
			return
		case 'b':
			set_bank(app, app.bank + (shift ? -1 : 1))
			toastf(app, "Bank %c", 'A' + app.bank)
			return
		case '1', '2', '3', '4':
			set_bank(app, int(k.key - '1'))
			toastf(app, "Bank %c", 'A' + app.bank)
			return
		case 'z':
			if shift do do_redo(app)
			else do do_undo(app)
			return
		case 'y':
			do_redo(app)
			return
		case 's':
			project_save(app)
			return
		case 'l':
			open_learn(app)
			return
		case 'k':
			open_key_test(app)
			return
		case 'm':
			set_metronome(app, !app.metro)
			toastf(app, tr("Metronome: %s", "節拍器：%s"), app.metro ? tr("on", "開") : tr("off", "關"))
			return
		case 'o':
			open_files(app, app.selected)
			return
		case 'e':
			app.erase_mode = !app.erase_mode
			update_input_mode(app)
			toast(app, app.erase_mode ? tr("Erase mode: hold a pad to erase its notes as they pass (Ctrl+E to turn off)", "擦除模式：按住墊子會擦掉正在經過的音符（再按 Ctrl+E 關閉）") : tr("Erase mode off", "擦除模式關閉"))
			return
		case 't':
			tap_tempo(app)
			return
		}
	}
	switch k.key {
	case KEY_TAB:
		n := len(View)
		app.view = View((int(app.view) + (shift ? n - 1 : 1)) % n)
		if app.view == .Kits do refresh_kits(app)
		return
	case KEY_F1:
		app.help_scroll = 0
		open_overlay(app, .Help)
		return
	case KEY_F1 + 1:
		app.cfg.top = app.cfg.top == .Scope ? .Spectrum : .Scope
		config_save(&app.cfg)
		return
	case KEY_F1 + 2:
		open_menu(app)
		return
	case KEY_F1 + 4:
		toggle_play(app)
		return
	case KEY_F1 + 11:
		if app.overlay == .Perf do close_overlay(app)
		else do open_overlay(app, .Perf)
		return
	case KEY_ESC:
		if app.overlay == .Perf {
			close_overlay(app)
		} else if app.rec_state != .Idle {
			cancel_sample_recording(app)
		} else if app.rec {
			set_record(app, false)
			toast(app, tr("Recording stopped", "錄音結束"))
		} else if app.erase_mode {
			app.erase_mode = false
			update_input_mode(app)
		}
		return
	}

	// ---- per view
	switch app.view {
	case .Pads: pads_key(app, k, ctrl, shift)
	case .Sample: sample_key(app, k, ctrl, shift)
	case .Seq: seq_key(app, k, ctrl, shift)
	case .Kits: kits_key(app, k)
	case .Settings: settings_key(app, k, shift)
	}
}

toggle_play :: proc(app: ^App) {
	if app.playing do transport_stop(app)
	else do transport_play(app)
}

toggle_seq_record :: proc(app: ^App) {
	if app.rec {
		set_record(app, false)
		toast(app, tr("Recording stopped (Ctrl+Z undoes this pass)", "錄音結束（Ctrl+Z 復原這一輪）"))
		return
	}
	set_record(app, true)
	if !app.playing {
		transport_play(app)
		toast(app, app.cfg.count_in ? tr("Recording starts after one bar of count-in", "預備拍一小節後開始錄音") : tr("Recording", "開始錄音"))
	} else {
		toast(app, tr("Overdubbing", "疊錄中"))
	}
}

cancel_sample_recording :: proc(app: ^App) {
	audio_in_close(&app.ain)
	app.rec_state = .Idle
	clear(&app.rec_buf)
	toast(app, tr("Recording cancelled", "錄音已取消"))
	control_event(&app.ctl, "sample.record", `{"state":"cancelled"}`)
}

select_pad_rel :: proc(app: ^App, d: int) {
	select_pad(app, (app.selected + d + NUM_PADS) % NUM_PADS)
}

pads_key :: proc(app: ^App, k: Key_Event, ctrl, shift: bool) {
	n := len(Param_Id)
	if ctrl {
		switch k.key {
		case KEY_LEFT: select_pad_rel(app, -1)
		case KEY_RIGHT: select_pad_rel(app, 1)
		case KEY_UP: select_pad_rel(app, 4)
		case KEY_DOWN: select_pad_rel(app, -4)
		}
		return
	}
	switch k.key {
	case KEY_UP: app.param_sel = (app.param_sel - 1 + n) % n
	case KEY_DOWN: app.param_sel = (app.param_sel + 1) % n
	case KEY_LEFT: adjust_param(app, app.selected, Param_Id(app.param_sel), -1, shift)
	case KEY_RIGHT: adjust_param(app, app.selected, Param_Id(app.param_sel), 1, shift)
	case KEY_ENTER, KEY_KP_ENTER: trigger_pad_ui(app, app.selected, shift ? app.cfg.accent : app.cfg.velocity)
	}
}

sample_key :: proc(app: ^App, k: Key_Event, ctrl, shift: bool) {
	if ctrl {
		switch k.key {
		case KEY_UP: smp_zoom(app, true)
		case KEY_DOWN: smp_zoom(app, false)
		case KEY_LEFT: select_pad_rel(app, -1)
		case KEY_RIGHT: select_pad_rel(app, 1)
		}
		return
	}
	switch k.key {
	case KEY_UP: app.smp_marker = 0
	case KEY_DOWN: app.smp_marker = 1
	case KEY_LEFT: smp_move_marker(app, shift ? -10 : -1)
	case KEY_RIGHT: smp_move_marker(app, shift ? 10 : 1)
	case KEY_PGUP: smp_scroll(app, -1)
	case KEY_PGDN: smp_scroll(app, 1)
	case KEY_HOME, KEY_END:
		app.smp_view0 = 0
		app.smp_view1 = 0
		smp_fix_view(app)
	case KEY_ENTER, KEY_KP_ENTER: open_menu(app)
	}
}

seq_key :: proc(app: ^App, k: Key_Event, ctrl, shift: bool) {
	p := cur_pattern(app)
	nf := len(Seq_Field)
	if ctrl {
		switch k.key {
		case KEY_UP:
			app.seq_field = (app.seq_field - 1 + nf) % nf
		case KEY_DOWN:
			app.seq_field = (app.seq_field + 1) % nf
		case KEY_LEFT: seq_adjust_field(app, -1, shift)
		case KEY_RIGHT: seq_adjust_field(app, 1, shift)
		}
		return
	}
	switch k.key {
	case KEY_UP:
		if shift do seq_velocity(app, 8)
		else do seq_move(app, -1, 0)
	case KEY_DOWN:
		if shift do seq_velocity(app, -8)
		else do seq_move(app, 1, 0)
	case KEY_LEFT: seq_move(app, 0, shift ? -4 : -1)
	case KEY_RIGHT: seq_move(app, 0, shift ? 4 : 1)
	case KEY_HOME: app.seq_step = 0
	case KEY_END: app.seq_step = p.bars * 16 - 1
	case KEY_PGUP: seq_move(app, 0, -16)
	case KEY_PGDN: seq_move(app, 0, 16)
	case KEY_ENTER, KEY_KP_ENTER: seq_toggle(app, shift)
	case KEY_BACKSPACE, KEY_DELETE: seq_clear_cell(app)
	}
}

kits_key :: proc(app: ^App, k: Key_Event) {
	n := len(app.kits)
	if n == 0 do return
	old := app.kits_sel
	switch k.key {
	case KEY_UP: app.kits_sel = (app.kits_sel - 1 + n) % n
	case KEY_DOWN: app.kits_sel = (app.kits_sel + 1) % n
	case KEY_PGUP: app.kits_sel = max(app.kits_sel - 10, 0)
	case KEY_PGDN: app.kits_sel = min(app.kits_sel + 10, n - 1)
	case KEY_HOME: app.kits_sel = 0
	case KEY_END: app.kits_sel = n - 1
	case KEY_ENTER, KEY_KP_ENTER: kits_load_selected(app)
	}
	if app.kits_sel != old do app.kit_preview.want_t = now_ns()
}

settings_key :: proc(app: ^App, k: Key_Event, shift: bool) {
	n := len(Setting)
	switch k.key {
	case KEY_UP: app.set_sel = (app.set_sel - 1 + n) % n
	case KEY_DOWN: app.set_sel = (app.set_sel + 1) % n
	case KEY_LEFT: setting_adjust(app, Setting(app.set_sel), -1, shift)
	case KEY_RIGHT: setting_adjust(app, Setting(app.set_sel), 1, shift)
	case KEY_ENTER, KEY_KP_ENTER: setting_activate(app, Setting(app.set_sel))
	}
}
