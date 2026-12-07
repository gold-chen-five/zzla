package zzla

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

// <project>/project.ini, samples/*.wav, patterns/NN.pat, renders/*.wav

project_load :: proc(app: ^App, dir: string) -> bool {
	ini_path := path_join(dir, "project.ini", allocator = context.temp_allocator)
	text, ok := read_file(ini_path, context.temp_allocator)
	if !ok do return false
	diags := make([dynamic]Diag, context.temp_allocator)
	ini, _ := ini_parse(text, &diags)
	defer ini_destroy(&ini)

	kit_name, _ := ini_get(&ini, "project", "kit")
	ref, rok := kit_resolve(kit_name)
	if !rok {
		toastf(app, tr("The project's kit '%s' was not found, using basic", "專案用的鼓組 '%s' 找不到，改用 basic"), kit_name)
		ref = Kit_Ref{BUILTIN_KIT_NAME, "", true}
	}
	if !load_kit(app, ref, false) do load_kit(app, Kit_Ref{BUILTIN_KIT_NAME, "", true}, false)

	if v, has := ini_get(&ini, "project", "pattern"); has {
		n, nok := strconv.parse_int(v)
		if nok do app.cur_pat = clamp(n - 1, 0, MAX_PATTERNS - 1)
	}
	if v, has := ini_get(&ini, "project", "bank"); has && len(v) > 0 {
		b := int(v[0]) - 'A'
		if b >= 0 && b < NUM_BANKS do app.bank = b
	}
	if v, has := ini_get(&ini, "project", "metronome"); has {
		b, _ := parse_bool(v)
		app.metro = b
	}

	// pad overrides
	for sec in ini.sections {
		if !strings.has_prefix(strings.to_lower(sec.name, context.temp_allocator), "pad.") do continue
		idx, pok := parse_pad_id(sec.name[4:])
		if !pok do continue
		p := &app.pads[idx]
		for e in ini.entries {
			if e.section != sec.name do continue
			switch strings.to_lower(e.key, context.temp_allocator) {
			case "name":
				delete(p.name)
				p.name = strings.clone(e.value)
			case "role":
				r, _ := role_from_string(e.value)
				p.role = r
			case "sample":
				path := e.value
				if !strings.has_prefix(path, "/") do path = path_join(dir, path, allocator = context.temp_allocator)
				s, serr := sample_load_file(path)
				if s == nil {
					toastf(app, "%s: %s", pad_id(idx), serr)
					continue
				}
				if p.sample != nil do defer_free_sample(app, p.sample)
				p.sample = s
				p.user = true
				p.from_kit = false
				delete(p.saved_path)
				p.saved_path = strings.clone(e.value)
			case:
				pad_param_set(&p.params, e.key, e.value)
			}
		}
		if p.role == .None do p.role = role_guess(p.name)
	}

	// patterns
	for i in 0 ..< MAX_PATTERNS {
		pp := path_join(dir, "patterns", fmt.tprintf("%02d.pat", i + 1), allocator = context.temp_allocator)
		ptext, pok := read_file(pp, context.temp_allocator)
		if !pok do continue
		pd := make([dynamic]Diag, context.temp_allocator)
		pat, parsed := pattern_parse(ptext, &pd)
		if !parsed {
			if len(pd) > 0 do toastf(app, "patterns/%02d.pat:%d %s", i + 1, pd[0].line, pd[0].msg)
		}
		pattern_destroy(&app.patterns[i])
		app.patterns[i] = pat
	}
	app.dirty = false
	return true
}

project_save :: proc(app: ^App) -> bool {
	dir := app.project_dir
	if !ensure_dir(path_join(dir, "samples", allocator = context.temp_allocator)) || !ensure_dir(path_join(dir, "patterns", allocator = context.temp_allocator)) {
		toastf(app, tr("Cannot create the project folder %s", "無法建立專案目錄 %s"), dir)
		return false
	}
	// user samples that are not on disk yet
	stamp := time_stamp()
	for &p, i in app.pads {
		if !p.user || p.sample == nil || p.saved_path != "" do continue
		rel := fmt.aprintf("samples/%s-%s.wav", pad_id(i), stamp)
		if sample_save_wav(p.sample, path_join(dir, rel, allocator = context.temp_allocator)) {
			p.saved_path = rel
		} else {
			delete(rel)
			toastf(app, tr("Cannot save the sample of %s", "無法儲存 %s 的取樣"), pad_id(i))
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "; zzla project\n[project]\n")
	kit := app.kit_ref.builtin ? BUILTIN_KIT_NAME : app.kit_ref.path
	fmt.sbprintf(&b, "kit       = %s\npattern   = %d\nbank      = %c\nmetronome = %s\n", kit, app.cur_pat + 1, 'A' + app.bank, app.metro ? "on" : "off")
	for &p, i in app.pads {
		if p.sample == nil do continue
		kp := &app.kit.pads[i]
		changed := p.user || !kp.defined || p.params != kp.params || p.name != kp.name
		if !changed do continue
		fmt.sbprintf(&b, "\n[pad.%s]\nname = %s\n", pad_id(i), p.name)
		if p.user do fmt.sbprintf(&b, "sample = %s\n", p.saved_path)
		pp := p.params
		fmt.sbprintf(&b, "gain = %.2fdB\npan = %.2f\ntune = %.2f\nstart = %d\nend = %d\nmode = %s\nchoke = %d\nreverse = %v\nattack = %.1fms\nrelease = %.1fms\nvelocity_sens = %.2f\n",
			pp.gain_db, pp.pan, pp.tune, pp.start, pp.end, pad_mode_name(pp.mode), pp.choke, pp.reverse, pp.attack_ms, pp.release_ms, pp.vel_sens)
	}
	if !write_file(path_join(dir, "project.ini", allocator = context.temp_allocator), strings.to_string(b)) {
		toast(app, tr("Cannot write project.ini", "無法寫入 project.ini"), true)
		return false
	}
	for i in 0 ..< MAX_PATTERNS {
		p := &app.patterns[i]
		path := path_join(dir, "patterns", fmt.tprintf("%02d.pat", i + 1), allocator = context.temp_allocator)
		if len(p.notes) == 0 && i != app.cur_pat {
			if os.exists(path) do os.remove(path)
			continue
		}
		text := pattern_write(p, context.temp_allocator)
		write_file(path, text)
	}
	app.dirty = false
	toastf(app, tr("Saved to %s", "已儲存到 %s"), dir)
	return true
}

time_stamp :: proc() -> string {
	now := time.now()
	y, mo, d := time.date(now)
	h, mi, s := time.clock(now)
	return fmt.tprintf("%04d%02d%02d-%02d%02d%02d", y, int(mo), d, h, mi, s)
}

// writes the current pattern rendered with the current pads into renders/
project_render :: proc(app: ^App, out_path: string, loops: f64) -> (string, bool) {
	pads: Offline_Pads
	for i in 0 ..< NUM_PADS {
		pads.samples[i] = app.pads[i].sample
		pads.params[i] = app.pads[i].params
	}
	path := out_path
	if path == "" {
		ensure_dir(path_join(app.project_dir, "renders", allocator = context.temp_allocator))
		path = path_join(app.project_dir, "renders", fmt.tprintf("pattern%02d-%s.wav", app.cur_pat + 1, time_stamp()), allocator = context.temp_allocator)
	}
	s := render_pattern_offline(&pads, cur_pattern(app), loops, 1.5)
	defer sample_free(s)
	return path, sample_save_wav(s, path, 32)
}
