// Windows drawn over the views: action menu, file browser, text prompt,
// help, performance panel (F12), key learning (Ctrl+L) and key test (Ctrl+K).
package zzla

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

// ================================================================ overlay plumbing

open_overlay :: proc(app: ^App, o: Overlay) {
	app.overlay = o
	update_input_mode(app)
	app.need_draw = true
}

close_overlay :: proc(app: ^App) {
	#partial switch app.overlay {
	case .Menu: menu_clear(&app.menu)
	case .Files: files_clear(&app.files)
	case .Prompt: prompt_clear(&app.prompt)
	case .Key_Test:
		clear(&app.kt_down)
		for l in app.kt_log do delete(l)
		clear(&app.kt_log)
	}
	app.overlay = .None
	update_input_mode(app)
	app.need_draw = true
}

draw_overlay :: proc(app: ^App, now: i64) {
	switch app.overlay {
	case .None:
	case .Help: draw_help(app)
	case .Perf: draw_perf(app)
	case .Learn: draw_learn(app, now)
	case .Key_Test: draw_key_test(app)
	case .Menu: draw_menu(app)
	case .Files: draw_files(app)
	case .Prompt: draw_prompt(app)
	}
}

// ================================================================ menu

Menu_Action :: enum u8 {
	None, Audition, Import, Clear_Pad, Copy_Pad_Next, Normalize, Reverse, Fade_In, Fade_Out, Crop,
	Slice, Slice_Transient, Clear_Slices, Export16, Export32, Rec_Source_Menu, Set_Rec_Source, Record,
	Pattern_Clear, Pattern_Clear_Pad, Pattern_Copy_Next, Pattern_Double, Bpm_Prompt, Render,
	Kit_Load, Kit_Rescan, Kit_New, Save, Quit,
}

Menu_Item :: struct {
	label:  string,
	hint:   string,
	action: Menu_Action,
	arg:    int,
	sep:    bool, // separator line before this item
}

Menu :: struct {
	title: string,
	items: [dynamic]Menu_Item,
	sel:   int,
}

menu_clear :: proc(m: ^Menu) {
	for it in m.items {
		delete(it.label)
		delete(it.hint)
	}
	clear(&m.items)
	delete(m.title)
	m.title = ""
	m.sel = 0
}

menu_add :: proc(m: ^Menu, label: string, action: Menu_Action, arg := 0, hint := "", sep := false) {
	append(&m.items, Menu_Item{strings.clone(label), strings.clone(hint), action, arg, sep})
}

open_menu :: proc(app: ^App) {
	m := &app.menu
	menu_clear(m)
	p := &app.pads[app.selected]
	pid := pad_id(app.selected)
	switch app.view {
	case .Pads:
		m.title = strings.clone(fmt.tprintf("%s %s", pid, p.name))
		menu_add(m, tr("Audition", "試聽"), .Audition, 0, "⏎")
		menu_add(m, tr("Import audio file…", "匯入音訊檔案…"), .Import, 0, "^O")
		menu_add(m, tr("Copy to the next pad", "複製到下一個墊子"), .Copy_Pad_Next)
		menu_add(m, tr("Clear this pad", "清空這個墊子"), .Clear_Pad)
	case .Sample:
		m.title = strings.clone(fmt.tprintf("SAMPLE · %s", pid))
		menu_add(m, tr("Audition", "試聽"), .Audition)
		menu_add(m, tr("Record", "錄音"), .Record, 0, "^R")
		menu_add(m, tr("Recording source…", "錄音來源…"), .Rec_Source_Menu)
		menu_add(m, tr("Import audio file…", "匯入音訊檔案…"), .Import, 0, "^O")
		menu_add(m, tr("Normalize (-1 dBFS)", "標準化（-1 dBFS）"), .Normalize, 0, "", true)
		menu_add(m, tr("Reverse (on/off)", "反向播放（開/關）"), .Reverse)
		menu_add(m, tr("Fade in", "淡入"), .Fade_In)
		menu_add(m, tr("Fade out", "淡出"), .Fade_Out)
		menu_add(m, tr("Crop to the markers", "裁切到選取範圍"), .Crop)
		menu_add(m, tr("Slice into 2 equal parts", "平均切成 2 片"), .Slice, 2, "", true)
		menu_add(m, tr("Slice into 4 equal parts", "平均切成 4 片"), .Slice, 4)
		menu_add(m, tr("Slice into 8 equal parts", "平均切成 8 片"), .Slice, 8)
		menu_add(m, tr("Slice into 16 equal parts", "平均切成 16 片"), .Slice, 16)
		menu_add(m, tr("Slice at transients (low sensitivity)", "按鼓點切片（靈敏度 低）"), .Slice_Transient, 25)
		menu_add(m, tr("Slice at transients (medium sensitivity)", "按鼓點切片（靈敏度 中）"), .Slice_Transient, 50)
		menu_add(m, tr("Slice at transients (high sensitivity)", "按鼓點切片（靈敏度 高）"), .Slice_Transient, 80)
		menu_add(m, tr("Export WAV (32-bit float)", "匯出 WAV（32-bit float）"), .Export32, 0, "", true)
		menu_add(m, tr("Export WAV (16-bit)", "匯出 WAV（16-bit）"), .Export16)
	case .Seq:
		m.title = strings.clone(fmt.tprintf("Pattern %02d", app.cur_pat + 1))
		menu_add(m, tr("Enter BPM…", "輸入 BPM…"), .Bpm_Prompt)
		menu_add(m, fmt.tprintf(tr("Clear the notes of %s", "清空 %s 的音符"), pad_id(app.bank * 16 + app.seq_row)), .Pattern_Clear_Pad)
		menu_add(m, tr("Clear the whole pattern", "清空整個 pattern"), .Pattern_Clear)
		menu_add(m, tr("Double the length (copy the notes)", "小節數加倍（複製內容）"), .Pattern_Double)
		menu_add(m, tr("Copy to the next pattern", "複製到下一個 pattern"), .Pattern_Copy_Next)
		menu_add(m, tr("Render to WAV (renders/)", "渲染成 WAV（renders/）"), .Render, 0, "", true)
	case .Kits:
		m.title = strings.clone(tr("Kits", "鼓組"))
		menu_add(m, tr("Load", "載入"), .Kit_Load, 0, "⏎")
		menu_add(m, tr("Rescan the kit folder", "重新掃描鼓組目錄"), .Kit_Rescan)
		menu_add(m, tr("New kit (a copy of basic)…", "新增鼓組（從 basic 複製）…"), .Kit_New)
	case .Settings:
		m.title = strings.clone("zzla")
	}
	menu_add(m, tr("Save project", "儲存專案"), .Save, 0, "^S", true)
	menu_add(m, tr("Quit", "退出"), .Quit, 0, "^Q")
	open_overlay(app, .Menu)
}

open_rec_source_menu :: proc(app: ^App) {
	m := &app.menu
	menu_clear(m)
	refresh_rec_sources(app)
	m.title = strings.clone(tr("Recording source", "錄音來源"))
	menu_add(m, tr("Default input (microphone)", "預設輸入（麥克風）"), .Set_Rec_Source, -1)
	for src, i in app.rec_sources {
		menu_add(m, src.name, .Set_Rec_Source, i, src.monitor ? tr("computer audio", "電腦播放的聲音") : "")
	}
	for it, i in m.items {
		if it.arg == app.rec_src_idx {
			m.sel = i
		}
	}
	open_overlay(app, .Menu)
}

menu_run :: proc(app: ^App, it: Menu_Item) {
	pad := app.selected
	close_menu_first := true
	#partial switch it.action {
	case .Rec_Source_Menu, .Bpm_Prompt, .Import, .Kit_New:
		close_menu_first = false
	}
	if close_menu_first do close_overlay(app)
	switch it.action {
	case .None:
	case .Audition: trigger_pad_ui(app, pad, app.cfg.velocity)
	case .Import:
		menu_clear(&app.menu)
		open_files(app, pad)
	case .Clear_Pad:
		if app.pads[pad].sample == nil do return
		push_undo_pad(app, pad, tr("Clear pad", "清空墊子"))
		p := &app.pads[pad]
		old := p.sample
		delete(p.name)
		p.name = ""
		p.saved_path = ""
		p.user = false
		p.from_kit = false
		p.role = .None
		p.sample = nil
		p.params = PAD_DEFAULTS
		engine_send(app.engine, Engine_Event{kind = .Set_Sample, pad = i16(pad), ptr = nil, params = PAD_DEFAULTS})
		defer_free_sample(app, old)
		app_barrier(app)
		app.dirty = true
		toastf(app, tr("%s cleared (Ctrl+Z to undo)", "%s 已清空（Ctrl+Z 可以復原）"), pad_id(pad))
	case .Copy_Pad_Next:
		src := &app.pads[pad]
		if src.sample == nil || pad + 1 >= NUM_PADS do return
		dst := pad + 1
		copy_s := sample_clone(src.sample)
		assign_user_sample(app, dst, copy_s, src.name, tr("Copy pad", "複製墊子"))
		app.pads[dst].params = src.params
		app.pads[dst].role = src.role
		sync_pad(app, dst)
		toastf(app, tr("%s copied to %s", "%s 複製到 %s"), pad_id(pad), pad_id(dst))
	case .Normalize: edit_pad(app, pad, .Normalize)
	case .Reverse: edit_pad(app, pad, .Reverse)
	case .Fade_In: edit_pad(app, pad, .Fade_In)
	case .Fade_Out: edit_pad(app, pad, .Fade_Out)
	case .Crop: edit_pad(app, pad, .Crop)
	case .Slice: slice_pad(app, pad, it.arg, false)
	case .Slice_Transient: slice_pad(app, pad, 0, true, f32(it.arg) / 100)
	case .Clear_Slices: clear(&app.slice_marks)
	case .Export16, .Export32:
		p := &app.pads[pad]
		if p.sample == nil do return
		lo, hi := pad_sample_range(p)
		piece := sample_clone(p.sample, lo, hi)
		defer sample_free(piece)
		dir := path_join(app.project_dir, "exports", allocator = context.temp_allocator)
		ensure_dir(dir)
		path := path_join(dir, fmt.tprintf("%s-%s.wav", pad_id(pad), time_stamp()), allocator = context.temp_allocator)
		if sample_save_wav(piece, path, it.action == .Export16 ? 16 : 32) {
			toastf(app, tr("Exported %s", "已匯出 %s"), path)
		} else {
			toast(app, tr("Export failed", "匯出失敗"), true)
		}
	case .Rec_Source_Menu: open_rec_source_menu(app)
	case .Set_Rec_Source:
		app.rec_src_idx = it.arg
		delete(app.cfg.rec_source)
		app.cfg.rec_source = it.arg >= 0 && it.arg < len(app.rec_sources) ? strings.clone(app.rec_sources[it.arg].name) : ""
		config_save(&app.cfg)
		toastf(app, tr("Recording source: %s", "錄音來源：%s"), rec_source_name(app))
	case .Record: sample_record_toggle(app)
	case .Pattern_Clear:
		p := cur_pattern(app)
		if len(p.notes) == 0 do return
		push_undo_pattern(app, app.cur_pat, pattern_clone(p), tr("Clear pattern", "清空 pattern"))
		clear(&p.notes)
		sync_pattern(app)
		app.dirty = true
		toast(app, tr("Pattern cleared (Ctrl+Z to undo)", "Pattern 已清空（Ctrl+Z 可以復原）"))
	case .Pattern_Clear_Pad:
		p := cur_pattern(app)
		target := app.bank * 16 + app.seq_row
		snap := pattern_clone(p)
		if pattern_remove_range(p, target, 0, pattern_length(p)) > 0 {
			push_undo_pattern(app, app.cur_pat, snap, tr("Clear pad notes", "清空墊子音符"))
			sync_pattern(app)
			app.dirty = true
		} else {
			pattern_destroy(&snap)
		}
	case .Pattern_Double:
		p := cur_pattern(app)
		if p.bars >= 8 {
			toast(app, tr("Already 8 bars, cannot double", "已經是 8 小節，不能再加倍"))
			return
		}
		push_undo_pattern(app, app.cur_pat, pattern_clone(p), tr("Double length", "小節加倍"))
		old_len := pattern_length(p)
		n := len(p.notes)
		pattern_set_bars(p, p.bars * 2)
		for i in 0 ..< n {
			nn := p.notes[i]
			pattern_add(p, int(nn.tick) + old_len, int(nn.pad), int(nn.vel))
		}
		sync_pattern(app)
		app.dirty = true
		toastf(app, tr("Now %d bars", "現在 %d 小節"), p.bars)
	case .Pattern_Copy_Next:
		if app.cur_pat + 1 >= MAX_PATTERNS do return
		dst := app.cur_pat + 1
		push_undo_pattern(app, dst, pattern_clone(&app.patterns[dst]), tr("Copy pattern", "複製 pattern"))
		pattern_destroy(&app.patterns[dst])
		app.patterns[dst] = pattern_clone(cur_pattern(app))
		app.dirty = true
		toastf(app, tr("Copied to P%02d", "已複製到 P%02d"), dst + 1)
	case .Bpm_Prompt:
		menu_clear(&app.menu)
		open_prompt(app, .Bpm, tr("BPM (40–240)", "BPM（40–240）"), fmt_num(cur_pattern(app).bpm))
	case .Render:
		path, ok := project_render(app, "", 2)
		if ok do toastf(app, tr("Rendered %s", "已渲染 %s"), path)
		else do toast(app, tr("Render failed", "渲染失敗"), true)
	case .Kit_Load:
		if len(app.kits) > 0 do kits_load_selected(app)
	case .Kit_Rescan:
		refresh_kits(app)
		toastf(app, tr("Found %d kits", "找到 %d 個鼓組"), len(app.kits))
	case .Kit_New:
		menu_clear(&app.menu)
		open_prompt(app, .Kit_Name, tr("Name of the new kit", "新鼓組的名字"), "")
	case .Save: project_save(app)
	case .Quit: request_quit(app)
	}
}

kits_load_selected :: proc(app: ^App) {
	ref := app.kits[app.kits_sel]
	r := Kit_Ref{strings.clone(ref.name, context.temp_allocator), strings.clone(ref.path, context.temp_allocator), ref.builtin}
	if load_kit(app, r) do toastf(app, tr("Loaded kit %s", "已載入鼓組 %s"), r.name)
}

menu_key :: proc(app: ^App, k: Key_Event) {
	m := &app.menu
	n := len(m.items)
	if n == 0 {
		close_overlay(app)
		return
	}
	switch k.key {
	case KEY_UP: m.sel = (m.sel - 1 + n) % n
	case KEY_DOWN: m.sel = (m.sel + 1) % n
	case KEY_HOME, KEY_PGUP: m.sel = 0
	case KEY_END, KEY_PGDN: m.sel = n - 1
	case KEY_ENTER, KEY_KP_ENTER: menu_run(app, m.items[m.sel])
	case KEY_ESC, KEY_F1 + 2: close_overlay(app)
	}
	app.need_draw = true
}

draw_menu :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	m := &app.menu
	w := 24
	for it in m.items do w = max(w, text_width(it.label) + text_width(it.hint) + 8)
	h := len(m.items) + 2
	for it in m.items {
		if it.sep {
			h += 1
		}
	}
	r := overlay_panel(app, w + 2, h + 1, m.title)
	y := r.y
	for it, i in m.items {
		if it.sep && i > 0 {
			hline(s, r.x - 1, y, r.w + 2, th.border)
			y += 1
		}
		sel := i == m.sel
		if sel do fill(s, Rect{r.x - 1, y, r.w + 2, 1}, ' ', th.base, th.accent)
		text(s, r.x + 1, y, it.label, sel ? th.base : th.fg, COLOR_KEEP, sel ? {.Bold} : {})
		if it.hint != "" do text_right(s, r.x + r.w, y, it.hint, sel ? th.base : th.faint)
		y += 1
	}
}

// ================================================================ file browser

File_Entry :: struct {
	name:   string,
	is_dir: bool,
	size:   i64,
}

File_Browser :: struct {
	dir:     string,
	entries: [dynamic]File_Entry,
	sel:     int,
	target:  int,
	err:     string,
}

g_last_browse_dir: string

files_clear :: proc(fb: ^File_Browser) {
	for e in fb.entries do delete(e.name)
	clear(&fb.entries)
	delete(fb.err)
	fb.err = ""
}

files_read :: proc(fb: ^File_Browser, dir: string) {
	files_clear(fb)
	if fb.dir != dir {
		old := fb.dir
		fb.dir = strings.clone(dir)
		delete(old)
	}
	fb.sel = 0
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		fb.err = strings.clone(fmt.tprintf(tr("Cannot read %s", "無法讀取 %s"), dir))
		return
	}
	for fi in infos {
		if len(fi.name) == 0 || fi.name[0] == '.' do continue
		is_dir := fi.type == .Directory
		if !is_dir && !is_audio_file(fi.name) do continue
		append(&fb.entries, File_Entry{strings.clone(fi.name), is_dir, fi.size})
	}
	slice.sort_by(fb.entries[:], proc(a, b: File_Entry) -> bool {
		if a.is_dir != b.is_dir do return a.is_dir
		return strings.to_lower(a.name, context.temp_allocator) < strings.to_lower(b.name, context.temp_allocator)
	})
}

open_files :: proc(app: ^App, target: int) {
	dir := g_last_browse_dir
	if dir == "" {
		music := path_join(home_dir(), "Music", allocator = context.temp_allocator)
		dir = os.is_dir(music) ? music : home_dir()
	}
	app.files.target = target
	files_read(&app.files, dir)
	open_overlay(app, .Files)
}

files_key :: proc(app: ^App, k: Key_Event) {
	fb := &app.files
	n := len(fb.entries)
	mods := mods_without_locks(k.mods)
	switch k.key {
	case KEY_UP: if n > 0 do fb.sel = (fb.sel - 1 + n) % n
	case KEY_DOWN: if n > 0 do fb.sel = (fb.sel + 1) % n
	case KEY_PGUP: fb.sel = max(fb.sel - 10, 0)
	case KEY_PGDN: fb.sel = max(min(fb.sel + 10, n - 1), 0)
	case KEY_HOME: fb.sel = 0
	case KEY_END: fb.sel = max(n - 1, 0)
	case KEY_BACKSPACE, KEY_LEFT:
		parent := dir_of(fb.dir)
		if parent != fb.dir && parent != "" {
			from := base_name(fb.dir)
			files_read(fb, strings.clone(parent, context.temp_allocator))
			for e, i in fb.entries {
				if e.name == from {
					fb.sel = i
				}
			}
		}
	case KEY_ENTER, KEY_KP_ENTER, KEY_RIGHT:
		if n == 0 do break
		e := fb.entries[fb.sel]
		path := path_join(fb.dir, e.name, allocator = context.temp_allocator)
		if e.is_dir {
			files_read(fb, path)
		} else if k.key != KEY_RIGHT {
			delete(g_last_browse_dir)
			g_last_browse_dir = strings.clone(fb.dir)
			target := fb.target
			close_overlay(app)
			import_file(app, path, target)
		}
	case KEY_ESC:
		close_overlay(app)
	case:
		// type a letter to jump
		r := k.text != 0 ? k.text : (k.key < KEY_SPECIAL ? rune(k.key) : 0)
		if r > ' ' && .Ctrl not_in mods && n > 0 {
			lr := utf8_lower(r)
			for i in 1 ..= n {
				j := (fb.sel + i) % n
				fr, _ := utf8.decode_rune_in_string(fb.entries[j].name)
				if utf8_lower(fr) == lr {
					fb.sel = j
					break
				}
			}
		}
	}
	app.need_draw = true
}

utf8_lower :: proc(r: rune) -> rune {
	if r >= 'A' && r <= 'Z' do return r + 32
	return r
}

draw_files :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	fb := &app.files
	r := overlay_panel(app, min(s.w - 6, 90), min(s.h - 4, 30), fmt.tprintf(tr("Import to %s", "匯入到 %s"), pad_id(fb.target)))
	text_max(s, r.x, r.y, fb.dir, r.w, th.dim)
	if fb.err != "" {
		text(s, r.x, r.y + 2, fb.err, th.rec)
		return
	}
	lh := r.h - 3
	if len(fb.entries) == 0 do text(s, r.x, r.y + 2, tr("(no audio files here: wav / mp3 / flac)", "（這裡沒有音訊檔案：wav / mp3 / flac）"), th.faint)
	first := clamp(fb.sel - lh / 2, 0, max(len(fb.entries) - lh, 0))
	for i in 0 ..< lh {
		ei := first + i
		if ei >= len(fb.entries) do break
		e := fb.entries[ei]
		y := r.y + 2 + i
		sel := ei == fb.sel
		if sel do fill(s, Rect{r.x - 1, y, r.w + 2, 1}, ' ', th.base, th.accent)
		fg := sel ? th.base : (e.is_dir ? th.accent2 : th.fg)
		text_max(s, r.x + 1, y, e.is_dir ? fmt.tprintf("%s/", e.name) : e.name, r.w - 12, fg)
		if !e.is_dir {
			sz := e.size >= 1 << 20 ? fmt.tprintf("%.1f MB", f64(e.size) / (1 << 20)) : fmt.tprintf("%d KB", e.size >> 10)
			text_right(s, r.x + r.w, y, sz, sel ? th.base : th.faint)
		}
	}
	text(s, r.x, r.y + r.h - 1, tr("⏎ open/import  ⌫ up  type a letter to jump  Esc cancel", "⏎ 開啟/匯入  ⌫ 上一層  輸入字母跳轉  Esc 取消"), th.faint)
}

// ================================================================ prompt

Prompt_Kind :: enum u8 { None, Bpm, Kit_Name, Path }

Prompt :: struct {
	kind:  Prompt_Kind,
	title: string,
	buf:   [dynamic]u8,
}

prompt_clear :: proc(p: ^Prompt) {
	delete(p.title)
	p.title = ""
	clear(&p.buf)
	p.kind = .None
}

open_prompt :: proc(app: ^App, kind: Prompt_Kind, title: string, initial: string) {
	prompt_clear(&app.prompt)
	app.prompt.kind = kind
	app.prompt.title = strings.clone(title)
	append(&app.prompt.buf, initial)
	open_overlay(app, .Prompt)
}

prompt_key :: proc(app: ^App, k: Key_Event) {
	p := &app.prompt
	mods := mods_without_locks(k.mods)
	switch k.key {
	case KEY_ESC:
		close_overlay(app)
	case KEY_BACKSPACE:
		if .Ctrl in mods || .Alt in mods {
			clear(&p.buf)
		} else if len(p.buf) > 0 {
			_, size := utf8.decode_last_rune(p.buf[:])
			resize(&p.buf, len(p.buf) - size)
		}
	case KEY_ENTER, KEY_KP_ENTER:
		val := strings.clone(strings.trim_space(string(p.buf[:])), context.temp_allocator)
		kind := p.kind
		close_overlay(app)
		prompt_submit(app, kind, val)
	case:
		if .Ctrl in mods do break
		r := k.text
		if r == 0 && k.key < KEY_SPECIAL && k.key >= 32 do r = rune(k.key)
		if k.key >= KEY_KP_0 && k.key <= KEY_KP_0 + 9 do r = '0' + rune(k.key - KEY_KP_0)
		if k.key == KEY_KP_DECIMAL do r = '.'
		if r >= 32 {
			b, n := utf8.encode_rune(r)
			append(&p.buf, ..b[:n])
		}
	}
	app.need_draw = true
}

prompt_paste :: proc(app: ^App, str: string) {
	for r in str {
		if r < 32 || r == 127 {
			continue // drop newlines and control characters
		}
		b, n := utf8.encode_rune(r)
		append(&app.prompt.buf, ..b[:n])
	}
	app.need_draw = true
}

prompt_submit :: proc(app: ^App, kind: Prompt_Kind, val: string) {
	switch kind {
	case .None:
	case .Bpm:
		v, ok := parse_plain(val)
		if !ok || v < 40 || v > 240 {
			toast(app, tr("BPM must be between 40 and 240", "BPM 要在 40 到 240 之間"), true)
			return
		}
		set_bpm(app, v)
	case .Kit_Name:
		if val == "" do return
		ini, err := kit_new_from_template(val)
		if err != "" {
			toast(app, err, true)
			return
		}
		refresh_kits(app)
		for k, i in app.kits {
			if k.name == val {
				app.kits_sel = i
			}
		}
		toastf(app, tr("Created %s. Edit it; zzla reloads it when you save", "已建立 %s，用編輯器改它，存檔後會自動重新載入"), ini)
	case .Path:
		path := paste_to_path(val)
		if os.exists(path) do import_file(app, path, app.selected)
		else do toastf(app, tr("Not found: %s", "找不到 %s"), path)
	}
}

draw_prompt :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	p := &app.prompt
	r := overlay_panel(app, min(s.w - 6, 60), 5, p.title)
	fill(s, Rect{r.x, r.y, r.w, 1}, ' ', th.fg, th.base)
	x := text_max(s, r.x + 1, r.y, string(p.buf[:]), r.w - 3, th.fg, th.base, {.Bold})
	put(s, x, r.y, '▏', th.accent, th.base)
	text(s, r.x, r.y + 2, tr("⏎ OK  Esc cancel", "⏎ 確定  Esc 取消"), th.faint)
}

// ================================================================ help

// F1 help, one list per language. Lines starting with "# " are headings.
HELP_LINES := [Lang][]string{
	.En = {
		"# Playing",
		"  homerow preset: f d s a = A01–A04  ·  j k l ; = A05–A08  ·  r e w q = A09–A12  ·  u i o p = A13–A16",
		"  Hold Shift while hitting = accent (velocity 127)       Ctrl+B changes bank (A–D, 64 pads)",
		"  No sound from the keys? Switch your input method to English (fcitx5: Super+Space)",
		"",
		"# Global",
		"  Tab / Shift+Tab   switch view (PADS · SAMPLE · SEQ · KITS · SETTINGS)",
		"  Ctrl+Space / F5   play / stop",
		"  Ctrl+R            record (SAMPLE view: sampling; other views: sequencer overdub)",
		"  Ctrl+E            erase mode: hold a pad to erase its notes as they pass",
		"  Ctrl+T            tap tempo",
		"  Ctrl+M            metronome on/off",
		"  Ctrl+Z / Ctrl+Y   undo / redo (up to 64 steps)",
		"  Ctrl+S            save project      Ctrl+O   import an audio file (or drag it onto the terminal)",
		"  Ctrl+L            learn keys        Ctrl+K   key test (how many keys can be held at once)",
		"  F1 help   F2 scope/spectrum   F3 action menu   F12 performance",
		"  Ctrl+Q            quit (press twice if there are unsaved changes)",
		"  Language: the first item in SETTINGS (English / 繁體中文)",
		"",
		"# PADS",
		"  ↑↓ choose a parameter   ←→ adjust (Shift = bigger steps)   ⏎ audition   Ctrl+arrows select a pad",
		"",
		"# SAMPLE",
		"  ↑↓ start/end marker   ←→ move it (Shift = bigger steps)   Ctrl+↑↓ zoom   PgUp/PgDn scroll   Home show all",
		"  ⏎ action menu: normalize, reverse, fades, crop, slice (equal parts or at transients), export",
		"  Recording: Ctrl+R arms, recording starts above the threshold, Ctrl+R again stops, Esc cancels",
		"  The recording source can be a microphone or what the computer is playing (*.monitor)",
		"",
		"# SEQ",
		"  arrows move   ⏎ add/remove a note (Shift+⏎ accent)   ⌫ delete   Shift+↑↓ velocity   Shift+←→ jump a beat",
		"  Ctrl+↑↓ choose a field (pattern, BPM, swing, bars, quantize, metronome, count-in)  Ctrl+←→ adjust",
		"  Ctrl+R while playing overdubs: the pads you hit are quantized into the pattern",
		"",
		"# KITS",
		"  ↑↓ choose a kit (the right side shows all its waveforms)  ⏎ load",
		"  Kits live in ~/.config/zzla/kits/<name>/kit.ini and reload when the file changes",
		"",
		"# AI",
		"  zzla ctl status       control a running zzla (JSON)",
		"  zzla guide            guide for AI (kit recipes, pattern format, workflow)",
		"  zzla mcp              MCP server (stdio)",
	},
	.Zh_TW = {
		"# 打鼓",
		"  homerow 預設：f d s a = A01–A04  ·  j k l ; = A05–A08  ·  r e w q = A09–A12  ·  u i o p = A13–A16",
		"  按住 Shift 敲 = 重音（力度 127）       Ctrl+B 換 Bank（A–D，共 64 個墊子）",
		"  敲不出聲音？確認輸入法是英文（fcitx5：Super+Space 切換）",
		"",
		"# 全域",
		"  Tab / Shift+Tab   切換檢視（PADS · SAMPLE · SEQ · KITS · SETTINGS）",
		"  Ctrl+Space / F5   播放 / 停止",
		"  Ctrl+R            錄音（SAMPLE 檢視：取樣錄音；其他檢視：音序器疊錄）",
		"  Ctrl+E            擦除模式：按住墊子會擦掉正在經過的音符",
		"  Ctrl+T            連按測速（tap tempo）",
		"  Ctrl+M            節拍器開關",
		"  Ctrl+Z / Ctrl+Y   復原 / 重做（最多 64 步）",
		"  Ctrl+S            儲存專案          Ctrl+O   匯入音訊檔案（也可以直接拖進終端）",
		"  Ctrl+L            鍵位學習模式      Ctrl+K   按鍵測試（看能同時按幾個鍵）",
		"  F1 說明   F2 示波器/頻譜   F3 動作選單   F12 效能資料",
		"  Ctrl+Q            退出（有未儲存的修改時要按兩次）",
		"  語言：SETTINGS 的第一項（English / 繁體中文）",
		"",
		"# PADS",
		"  ↑↓ 選參數   ←→ 調整（Shift 大步）   ⏎ 試聽   Ctrl+方向鍵 選墊子",
		"",
		"# SAMPLE",
		"  ↑↓ 選起點/終點   ←→ 移動（Shift 大步）   Ctrl+↑↓ 縮放   PgUp/PgDn 捲動   Home 看全部",
		"  ⏎ 動作選單：標準化、反向、淡入淡出、裁切、切片（平均或按鼓點）、匯出",
		"  錄音：Ctrl+R 開始待命，聲音超過閾值才真正錄，再按 Ctrl+R 停止，Esc 取消",
		"  錄音來源可以選麥克風或「電腦正在播放的聲音」（*.monitor）",
		"",
		"# SEQ",
		"  方向鍵 移動   ⏎ 加/刪音符（Shift+⏎ 重音）   ⌫ 刪除   Shift+↑↓ 力度   Shift+←→ 跳一拍",
		"  Ctrl+↑↓ 選欄位（Pattern、BPM、Swing、小節、量化、節拍器、預備拍）  Ctrl+←→ 調整",
		"  播放中按 Ctrl+R 疊錄：敲下的墊子會按量化寫進 pattern",
		"",
		"# KITS",
		"  ↑↓ 選鼓組（右邊顯示 16 個聲音的波形）  ⏎ 載入",
		"  鼓組放在 ~/.config/zzla/kits/<名字>/kit.ini，改了會自動重新載入",
		"",
		"# AI",
		"  zzla ctl status       控制正在執行的 zzla（JSON）",
		"  zzla guide            給 AI 看的說明（鼓組配方、pattern 格式、工作流程）",
		"  zzla mcp              MCP 伺服器（stdio）",
	},
}

draw_help :: proc(app: ^App) {
	lines := HELP_LINES[g_lang]
	s := &app.screen
	th := &app.theme
	r := overlay_panel(app, min(s.w - 4, 110), s.h - 2, tr("Help · F1 / Esc close · ↑↓ scroll", "說明 · F1 / Esc 關閉 · ↑↓ 捲動"))
	lh := r.h
	app.help_scroll = clamp(app.help_scroll, 0, max(len(lines) - lh, 0))
	for i in 0 ..< lh {
		li := app.help_scroll + i
		if li >= len(lines) do break
		l := lines[li]
		if strings.has_prefix(l, "# ") {
			text(s, r.x, r.y + i, l[2:], th.accent, COLOR_KEEP, {.Bold})
		} else {
			text_max(s, r.x, r.y + i, l, r.w, th.fg)
		}
	}
	if app.help_scroll + lh < len(lines) do text_right(s, r.x + r.w, r.y + r.h - 1, "▼", th.faint)
}

help_key :: proc(app: ^App, k: Key_Event) {
	switch k.key {
	case KEY_UP: app.help_scroll -= 1
	case KEY_DOWN: app.help_scroll += 1
	case KEY_PGUP: app.help_scroll -= 10
	case KEY_PGDN, KEY_SPACE: app.help_scroll += 10
	case KEY_HOME: app.help_scroll = 0
	case KEY_ESC, KEY_F1, KEY_ENTER: close_overlay(app)
	}
	app.help_scroll = max(app.help_scroll, 0)
	app.need_draw = true
}

// ================================================================ perf (F12)

Latency_Stats :: struct {
	n:              int,
	p50, p99, max:  f64, // ms, key read -> audio callback picked it up
	thread_p50:     f64, // ms, key read -> queued
}

latency_stats :: proc(e: ^Engine) -> Latency_Stats {
	head := sync.atomic_load_explicit(&e.lat_head, .Acquire)
	n := int(min(head, LAT_RING))
	if n == 0 do return {}
	vals := make([]f64, n, context.temp_allocator)
	qv := make([]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		ls := e.lat_ring[(head - 1 - u64(i)) % LAT_RING]
		vals[i] = f64(ls.t_consume - ls.t_read) / 1e6
		qv[i] = f64(ls.t_queued - ls.t_read) / 1e6
	}
	slice.sort(vals)
	slice.sort(qv)
	return Latency_Stats{
		n = n, p50 = vals[n / 2], p99 = vals[min(n * 99 / 100, n - 1)], max = vals[n - 1], thread_p50 = qv[n / 2],
	}
}

draw_perf :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	e := app.engine
	w := 48
	h := 15
	r := Rect{s.w - w - 1, 2, w, h}
	fill(s, r, ' ', th.fg, th.panel2)
	box(s, r, th.border_hi, th.panel2)
	chip(s, r.x + 2, r.y, tr("Performance · F12", "效能 · F12"), th.base, th.accent2)
	in_r := inset(r, 2, 1)
	y := in_r.y
	row :: proc(s: ^Screen, th: ^Theme, x, y, w: int, label, value: string, warn := false) {
		text(s, x, y, label, th.dim)
		text_right(s, x + w, y, value, warn ? th.warn : th.fg)
	}
	period_ms := f64(app.audio.period) * 1000 / SAMPLE_RATE
	calls := sync.atomic_load(&e.stat_calls)
	avg_us := calls > 0 ? f64(sync.atomic_load(&e.stat_ns_sum)) / f64(calls) / 1000 : 0
	max_us := f64(sync.atomic_load(&e.stat_ns_max)) / 1000
	row(s, th, in_r.x, y, in_r.w, tr("Audio", "音訊"), app.audio.open ? fmt.tprintf(tr("%s · %d frames · %.2f ms", "%s · %d 幀 · %.2f ms"), app.audio.backend, app.audio.period, period_ms) : tr("not open", "未開啟"))
	y += 1
	load := period_ms > 0 ? avg_us / 1000 / period_ms * 100 : 0
	row(s, th, in_r.x, y, in_r.w, tr("Callback avg/max", "回呼耗時 平均/最大"), fmt.tprintf(tr("%.0f µs / %.0f µs (%.1f%%)", "%.0f µs / %.0f µs（%.1f%%）"), avg_us, max_us, load), max_us / 1000 > period_ms * 0.7)
	y += 1
	ov := sync.atomic_load(&e.stat_overruns)
	late := sync.atomic_load(&e.stat_late)
	dr := sync.atomic_load(&e.dropped)
	row(s, th, in_r.x, y, in_r.w, tr("Overruns / late / dropped", "超時 / 遲到 / 丟事件"), fmt.tprintf("%d / %d / %d", ov, late, dr), ov + late + dr > 0)
	y += 1
	row(s, th, in_r.x, y, in_r.w, tr("Voices", "發聲中"), fmt.tprintf("%d / %d", sync.atomic_load(&e.pub_active), VOICE_LIMIT))
	y += 2
	ls := latency_stats(e)
	text(s, in_r.x, y, tr("Key → audio thread (software part)", "按鍵 → 音訊執行緒（軟體部分）"), th.dim, COLOR_KEEP, {.Bold})
	y += 1
	if ls.n == 0 {
		text(s, in_r.x, y, tr("Hit a few pads to see numbers", "敲幾下墊子就會有資料"), th.faint)
		y += 1
	} else {
		row(s, th, in_r.x, y, in_r.w, fmt.tprintf(tr("p50 / p99 / max (%d hits)", "p50 / p99 / max（%d 次）"), ls.n), fmt.tprintf("%.2f / %.2f / %.2f ms", ls.p50, ls.p99, ls.max))
		y += 1
		out_ms := period_ms * 2
		row(s, th, in_r.x, y, in_r.w, tr("+ output buffer ≈", "+ 輸出緩衝 ≈"), fmt.tprintf(tr("%.2f ms → total ≈ %.1f ms", "%.2f ms → 總計 ≈ %.1f ms"), out_ms, ls.p50 + out_ms), ls.p50 + out_ms > 4)
		y += 1
	}
	y += 1
	text(s, in_r.x, y, tr("Screen", "畫面"), th.dim, COLOR_KEEP, {.Bold})
	y += 1
	row(s, th, in_r.x, y, in_r.w, tr("Frame avg/max", "每幀 平均/最大"), fmt.tprintf("%.2f / %.2f ms", app.frame_ns_avg / 1e6, f64(app.frame_ns_max) / 1e6), app.frame_ns_avg > 2e6)
	y += 1
	row(s, th, in_r.x, y, in_r.w, tr("FPS · frames drawn", "幀率 · 已畫"), fmt.tprintf("%.0f fps · %d", app.fps, app.frames_drawn))
	y += 1
	row(s, th, in_r.x, y, in_r.w, tr("Bytes per frame", "輸出位元組/幀"), fmt.tprintf("%d", len(app.screen.out)))
}

// ================================================================ learn mode (Ctrl+L)

open_learn :: proc(app: ^App) {
	app.learn_slot = app.selected % 16
	app.learn_stage = 0
	app.learn_fresh = true
	open_overlay(app, .Learn)
}

learn_finish :: proc(app: ^App) {
	app.keymap.preset = "custom"
	apply_keymap(app)
	path := path_join(config_dir(), "keymap.ini", allocator = context.temp_allocator)
	ensure_dir(config_dir())
	if keymap_save(path, &app.keymap) {
		toastf(app, tr("Keys saved to %s", "鍵位已儲存到 %s"), path)
	} else {
		toast(app, tr("Cannot write keymap.ini", "無法寫入 keymap.ini"), true)
	}
	close_overlay(app)
}

learn_key :: proc(app: ^App, k: Key_Event) {
	if k.kind != .Press do return
	mods := mods_without_locks(k.mods)
	if app.learn_stage == 0 {
		switch k.key {
		case KEY_ESC: learn_finish(app)
		case KEY_UP: if app.learn_slot / 4 < 3 do app.learn_slot += 4
		case KEY_DOWN: if app.learn_slot / 4 > 0 do app.learn_slot -= 4
		case KEY_LEFT: if app.learn_slot % 4 > 0 do app.learn_slot -= 1
		case KEY_RIGHT: if app.learn_slot % 4 < 3 do app.learn_slot += 1
		case KEY_BACKSPACE, KEY_DELETE:
			keymap_clear_slot(&app.keymap, app.learn_slot)
		case KEY_ENTER, KEY_KP_ENTER:
			app.learn_stage = 1
			app.learn_fresh = true
		case:
			if .Ctrl in mods || .Alt in mods do break
			if slot := keymap_slot_of(&app.keymap, k.key); slot >= 0 {
				app.learn_slot = slot
				app.learn_stage = 1
				app.learn_fresh = true
			}
		}
	} else {
		switch k.key {
		case KEY_ESC, KEY_ENTER, KEY_KP_ENTER:
			app.learn_stage = 0
		case KEY_BACKSPACE:
			keymap_clear_slot(&app.keymap, app.learn_slot)
			app.learn_fresh = true
		case:
			if .Ctrl in mods || .Alt in mods || key_is_modifier(k.key) do break
			if k.key == KEY_TAB do break
			if app.learn_fresh do keymap_clear_slot(&app.keymap, app.learn_slot)
			keymap_bind(&app.keymap, app.learn_slot, k.key)
			app.learn_fresh = false
			apply_keymap(app)
		}
	}
	app.need_draw = true
}

draw_learn :: proc(app: ^App, now: i64) {
	s := &app.screen
	th := &app.theme
	r := overlay_panel(app, 64, 22, tr("Learn keys · Ctrl+L", "鍵位學習 · Ctrl+L"))
	if app.learn_stage == 0 {
		text_max(s, r.x, r.y, tr("Pick a pad with the arrows or its key, then ⏎ to set keys", "選一個墊子：方向鍵，或直接敲它現在的鍵。⏎ 開始設定"), r.w, th.fg)
		text(s, r.x, r.y + 1, tr("⌫ clear this pad's keys   Esc save and exit", "⌫ 清除這個墊子的鍵   Esc 完成並儲存"), th.faint)
	} else {
		blink := (now / 400_000_000) % 2 == 0
		text(s, r.x, r.y, fmt.tprintf(tr("Press the keys for P%02d (several are fine)", "按下要給 P%02d 用的鍵（可以連按幾個）"), app.learn_slot + 1), blink ? th.accent : th.fg, COLOR_KEEP, {.Bold})
		text(s, r.x, r.y + 1, tr("⏎ / Esc done with this pad   ⌫ clear", "⏎ / Esc 完成這個墊子   ⌫ 清除"), th.faint)
	}
	cw := (r.w - 3) / 4
	for row in 0 ..< 4 {
		for col in 0 ..< 4 {
			slot := grid_slot(row, col)
			cr := Rect{r.x + col * (cw + 1), r.y + 3 + row * 4, cw, 4}
			sel := slot == app.learn_slot
			pad := app.bank * 16 + slot
			col_b := sel ? (app.learn_stage == 1 ? th.rec : th.accent) : th.border
			box(s, cr, col_b, COLOR_KEEP, sel ? .Heavy : .Rounded)
			text(s, cr.x + 2, cr.y, fmt.tprintf("P%02d", slot + 1), sel ? th.fg : th.faint)
			keys: [12]Key
			n := keymap_keys_of(&app.keymap, slot, keys[:])
			b := strings.builder_make(context.temp_allocator)
			for i in 0 ..< n {
				if i > 0 do strings.write_byte(&b, ' ')
				strings.write_string(&b, key_label(keys[i]))
			}
			kl := strings.to_string(b)
			text_max(s, cr.x + 2, cr.y + 1, n > 0 ? kl : "—", cr.w - 4, n > 0 ? th.fg : th.faint, COLOR_KEEP, {.Bold})
			text_max(s, cr.x + 2, cr.y + 2, app.pads[pad].name, cr.w - 4, th.faint)
		}
	}
}

// ================================================================ key test (Ctrl+K)

open_key_test :: proc(app: ^App) {
	clear(&app.kt_down)
	app.kt_max = 0
	for l in app.kt_log do delete(l)
	clear(&app.kt_log)
	open_overlay(app, .Key_Test)
}

key_test_key :: proc(app: ^App, k: Key_Event) {
	if k.key == KEY_ESC && k.kind == .Press && len(app.kt_down) == 0 {
		close_overlay(app)
		return
	}
	if k.kind == .Repeat do return
	idx := -1
	for d, i in app.kt_down {
		if d == k.key {
			idx = i
		}
	}
	verb := ""
	if k.kind == .Press {
		if idx < 0 do append(&app.kt_down, k.key)
		verb = tr("down", "按下")
	} else {
		if idx >= 0 do ordered_remove(&app.kt_down, idx)
		verb = tr("up", "放開")
	}
	app.kt_max = max(app.kt_max, len(app.kt_down))
	append(&app.kt_log, fmt.aprintf(tr("%s %s (%d held)", "%s %s（同時 %d）"), verb, key_name(k.key), len(app.kt_down)))
	if len(app.kt_log) > 10 {
		delete(app.kt_log[0])
		ordered_remove(&app.kt_log, 0)
	}
	app.need_draw = true
}

KB_ROWS := [4]string{"1234567890-=", "qwertyuiop[]", "asdfghjkl;'", "zxcvbnm,./"}

draw_key_test :: proc(app: ^App) {
	s := &app.screen
	th := &app.theme
	r := overlay_panel(app, 70, 24, tr("Key test · Ctrl+K", "按鍵測試 · Ctrl+K"))
	if !app.term.kitty_kb {
		text_max(s, r.x, r.y, tr("No kitty keyboard protocol here: key releases cannot be tested.", "這個終端不支援 kitty 鍵盤協定，收不到「放開」，無法測試。"), r.w, th.rec)
		text(s, r.x, r.y + 1, tr("Use kitty, ghostty, foot or a recent alacritty. Esc to close", "請用 kitty / ghostty / foot / alacritty（新版）。Esc 關閉"), th.faint)
		return
	}
	text_max(s, r.x, r.y, tr("Hold several keys to see how many get through (K120: 2–6)", "同時按住幾個鍵，看鍵盤一次能送出幾個（K120 通常是 2–6 個）"), r.w, th.fg)
	x := text(s, r.x, r.y + 1, fmt.tprintf(tr("now %d", "現在 %d 個"), len(app.kt_down)), th.accent, COLOR_KEEP, {.Bold})
	x = text(s, x + 3, r.y + 1, fmt.tprintf(tr("max %d at once", "最多同時 %d 個"), app.kt_max), th.fg, COLOR_KEEP, {.Bold})
	text_right_fit(s, x + 3, r.x + r.w, r.y + 1, tr("release all keys, then Esc to close", "全部放開後按 Esc 關閉"), th.faint)
	// keyboard picture
	ky := r.y + 3
	for row, ri in KB_ROWS {
		kx := r.x + 2 + ri * 2
		for ch in row {
			down := false
			for d in app.kt_down {
				if d == Key(ch) {
					down = true
				}
			}
			slot := keymap_slot_of(&app.keymap, Key(ch))
			bg := down ? th.accent : (slot >= 0 ? th.panel : th.base)
			fg := down ? th.base : (slot >= 0 ? th.fg : th.faint)
			put(s, kx, ky, ' ', fg, bg)
			put(s, kx + 1, ky, ch, fg, bg, down ? {.Bold} : {})
			put(s, kx + 2, ky, ' ', fg, bg)
			kx += 4
		}
		ky += 2
	}
	// space bar
	sdown := false
	for d in app.kt_down {
		if d == KEY_SPACE {
			sdown = true
		}
	}
	fill(s, Rect{r.x + 14, ky, 26, 1}, ' ', th.fg, sdown ? th.accent : th.panel)
	text_center(s, Rect{r.x + 14, ky, 26, 1}, ky, "space", sdown ? th.base : th.faint)
	// log
	ly := ky + 2
	for l, i in app.kt_log {
		if ly + i >= r.y + r.h do break
		text(s, r.x, ly + i, l, i == len(app.kt_log) - 1 ? th.fg : th.dim)
	}
}
