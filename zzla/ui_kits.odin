// The KITS view: the list of kits and waveform thumbnails of the one under
// the cursor (built on demand, never sent to the audio engine).
package zzla

import "core:fmt"
import "core:strings"

// thumbnails of the kit under the cursor in the KITS view (built on demand, never played)
Kit_Preview :: struct {
	key:     string, // which kit this preview is for ("" = none)
	samples: [NUM_PADS]^Sample,
	names:   [NUM_PADS]string,
	roles:   [NUM_PADS]Role,
	ok:      bool,
	err:     string,
	err_line: int,
	author:  string,
	n_pads:  int,
	want_t:  i64, // selection changed at; built after a short pause
}

kit_ref_key :: proc(ref: Kit_Ref) -> string {
	return ref.builtin ? fmt.tprintf("builtin:%s", ref.name) : ref.path
}

kit_preview_clear :: proc(app: ^App) {
	kp := &app.kit_preview
	// take the samples out first: sample_in_use also looks at the preview
	samples := kp.samples
	kp.samples = {}
	for smp in samples {
		if smp != nil && !sample_in_use(app, smp) {
			sample_free(smp)
		}
	}
	for &n in kp.names {
		delete(n)
		n = ""
	}
	delete(kp.key)
	delete(kp.err)
	delete(kp.author)
	kp.key = ""
	kp.err = ""
	kp.author = ""
	kp.ok = false
	kp.n_pads = 0
	kp.roles = {}
}

refresh_kits :: proc(app: ^App) {
	for &k in app.kits {
		delete(k.name)
		delete(k.path)
	}
	delete(app.kits)
	app.kits = kit_list()
	app.kits_sel = clamp(app.kits_sel, 0, max(len(app.kits) - 1, 0))
	for k, i in app.kits {
		if k.builtin == app.kit_ref.builtin && k.name == app.kit_ref.name {
			app.kits_sel = i
			break
		}
	}
	app.kit_preview.want_t = now_ns()
}

// called each frame in the KITS view
kit_preview_update :: proc(app: ^App) {
	if len(app.kits) == 0 do return
	ref := app.kits[app.kits_sel]
	key := kit_ref_key(ref)
	kp := &app.kit_preview
	if kp.key == key do return
	if now_ns() - kp.want_t < 120_000_000 {
		app.need_draw = true // come back after the pause
		return
	}
	kit_preview_clear(app)
	kp.key = strings.clone(key)
	diags := make([dynamic]Diag, context.temp_allocator)
	k, ok := kit_load_ref(ref, &diags)
	defer kit_destroy(&k)
	if !ok {
		for d in diags {
			if !d.warn {
				kp.err = strings.clone(d.msg)
				kp.err_line = d.line
				break
			}
		}
		return
	}
	kp.author = strings.clone(k.author)
	kit_build_samples(&k, &kp.samples, &diags)
	for i in 0 ..< NUM_PADS {
		if !k.pads[i].defined do continue
		kp.names[i] = strings.clone(k.pads[i].name)
		kp.roles[i] = k.pads[i].role
		kp.n_pads += 1
	}
	kp.ok = true
	app.need_draw = true
}

draw_kits_view :: proc(app: ^App, r: Rect) {
	s := &app.screen
	th := &app.theme
	if len(app.kits) == 0 do refresh_kits(app)
	kit_preview_update(app)
	in_r := inset(r, 2, 0)
	list_w := clamp(in_r.w / 4, 22, 34)
	// list
	text(s, in_r.x, in_r.y, tr("Kits", "鼓組"), th.dim, COLOR_KEEP, {.Bold})
	text_right(s, in_r.x + list_w - 2, in_r.y, fmt.tprintf("%d", len(app.kits)), th.faint)
	ly := in_r.y + 2
	lh := in_r.h - 4
	first := clamp(app.kits_sel - lh / 2, 0, max(len(app.kits) - lh, 0))
	for i in 0 ..< lh {
		ki := first + i
		if ki >= len(app.kits) do break
		k := app.kits[ki]
		y := ly + i
		sel := ki == app.kits_sel
		loaded := k.builtin == app.kit_ref.builtin && k.name == app.kit_ref.name
		if sel do fill(s, Rect{in_r.x - 1, y, list_w, 1}, ' ', th.fg, th.panel2)
		put(s, in_r.x, y, sel ? '▸' : ' ', th.accent)
		x := text_max(s, in_r.x + 2, y, k.name, list_w - 8, sel ? th.fg : th.dim, COLOR_KEEP, sel ? {.Bold} : {})
		if k.builtin do text(s, x + 1, y, tr("built-in", "內建"), th.faint)
		if loaded do text_right(s, in_r.x + list_w - 2, y, "●", th.ok)
	}
	text(s, in_r.x, in_r.y + in_r.h - 1, tr("⏎ load  F3 menu", "⏎ 載入  F3 選單"), th.faint)
	vline(s, in_r.x + list_w, in_r.y, in_r.h, th.border)

	// preview
	pr := Rect{in_r.x + list_w + 2, in_r.y, in_r.w - list_w - 2, in_r.h}
	if len(app.kits) == 0 do return
	ref := app.kits[app.kits_sel]
	kp := &app.kit_preview
	x := text(s, pr.x, pr.y, ref.name, th.fg, COLOR_KEEP, {.Bold})
	if kp.ok && kp.author != "" do x = text(s, x + 2, pr.y, fmt.tprintf(tr("by %s", "作者 %s"), kp.author), th.faint)
	if kp.ok do x = text(s, x + 2, pr.y, fmt.tprintf(tr("%d sounds", "%d 個聲音"), kp.n_pads), th.faint)
	text_right_fit(s, x + 3, pr.x + pr.w, pr.y, ref.builtin ? tr("built-in (compiled into zzla)", "內建（編譯在程式裡）") : ref.path, th.faint)
	if kp.key != kit_ref_key(ref) {
		text(s, pr.x, pr.y + 2, tr("synthesizing…", "合成中…"), th.dim)
		return
	}
	if !kp.ok {
		box(s, Rect{pr.x, pr.y + 2, pr.w, 5}, th.rec)
		chip(s, pr.x + 2, pr.y + 2, tr("cannot load", "無法載入"), th.base, th.rec)
		text_max(s, pr.x + 2, pr.y + 3, kp.err_line > 0 ? fmt.tprintf(tr("kit.ini line %d: %s", "kit.ini 第 %d 行：%s"), kp.err_line, kp.err) : kp.err, pr.w - 4, th.fg)
		text_max(s, pr.x + 2, pr.y + 5, tr("Fix the file and it reloads by itself; run zzla kit check to see every error", "修好檔案後會自動重新讀取；也可以跑 zzla kit check 看完整錯誤"), pr.w - 4, th.faint)
		return
	}
	// thumbnails: bank A of the kit as a 4x4 grid (MPC order) + other banks summary
	gr := Rect{pr.x, pr.y + 2, pr.w, pr.h - 3}
	cw := (gr.w - 3) / 4
	ch := min(gr.h / 4, 5)
	if cw < 8 || ch < 2 do return
	for row in 0 ..< 4 {
		for col in 0 ..< 4 {
			idx := grid_slot(row, col)
			cr := Rect{gr.x + col * (cw + 1), gr.y + row * ch, cw, ch}
			role := kp.roles[idx]
			cat := role != .None ? th.cat[role] : th.dim
			box(s, cr, kp.samples[idx] != nil ? mix(th.border, cat, 0.3) : th.border)
			text(s, cr.x + 2, cr.y, pad_id(idx), th.faint)
			if kp.samples[idx] == nil {
				text(s, cr.x + 2, cr.y + 1, "—", th.faint)
				continue
			}
			text_max(s, cr.x + 2, cr.y + 1, kp.names[idx], cw - 4, mix(th.fg, cat, 0.3))
			if ch >= 4 {
				smp := kp.samples[idx]
				draw_mini_wave(s, cr.x + 2, cr.y + 2, cw - 4, ch - 3, smp, 0, smp.frames, mix(th.base, cat, 0.65), cat)
			}
		}
	}
	more := 0
	for i in 16 ..< NUM_PADS {
		if kp.samples[i] != nil {
			more += 1
		}
	}
	if more > 0 do text(s, gr.x, gr.y + 4 * ch, fmt.tprintf(tr("plus %d sounds in banks B–D", "另外 Bank B–D 還有 %d 個聲音"), more), th.faint)
}
