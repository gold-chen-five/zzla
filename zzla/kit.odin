package zzla

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

// the kit used when nothing else is chosen
BUILTIN_KIT_NAME :: "basic"

Builtin_Kit :: struct {
	name, ini: string,
}

BUILTIN_KITS := [?]Builtin_Kit{
	{"basic",  #load("../kits/basic/kit.ini", string)},
	{"liquid", #load("../kits/liquid/kit.ini", string)},
	{"jungle", #load("../kits/jungle/kit.ini", string)},
	{"neuro",  #load("../kits/neuro/kit.ini", string)},
}

builtin_kit_ini :: proc(name: string) -> (ini: string, ok: bool) {
	for b in BUILTIN_KITS {
		if b.name == name {
			return b.ini, true
		}
	}
	return "", false
}

Pad_Mode :: enum u8 { Oneshot, Hold, Loop }

Pad_Params :: struct {
	gain_db:    f32,
	pan:        f32,
	tune:       f32,
	start:      i32, // frame
	end:        i32, // frame, -1 = end of sample
	mode:       Pad_Mode,
	choke:      u8,
	reverse:    bool,
	attack_ms:  f32,
	release_ms: f32,
	vel_sens:   f32,
}

PAD_DEFAULTS :: Pad_Params{
	gain_db = 0, pan = 0, tune = 0, start = 0, end = -1, mode = .Oneshot, choke = 0,
	reverse = false, attack_ms = 0, release_ms = 40, vel_sens = 0.6,
}

Role :: enum u8 { None, Kick, Snare, Hat, Clap, Low, Perc, Fx }

role_from_string :: proc(s: string) -> (Role, bool) {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "kick": return .Kick, true
	case "snare": return .Snare, true
	case "hat", "hihat", "hi-hat": return .Hat, true
	case "clap": return .Clap, true
	case "low", "bass", "sub": return .Low, true
	case "perc", "percussion": return .Perc, true
	case "fx", "ambient": return .Fx, true
	case "", "none": return .None, true
	}
	return .None, false
}

role_name :: proc(r: Role) -> string {
	switch r {
	case .Kick: return "kick"
	case .Snare: return "snare"
	case .Hat: return "hat"
	case .Clap: return "clap"
	case .Low: return "low"
	case .Perc: return "perc"
	case .Fx: return "fx"
	case .None: return "none"
	}
	return "none"
}

// guesses a role from a sound name (used when a kit gives no role)
role_guess :: proc(name: string) -> Role {
	n := strings.to_lower(name, context.temp_allocator)
	has :: proc(n: string, words: ..string) -> bool {
		for w in words do if strings.contains(n, w) do return true
		return false
	}
	switch {
	case has(n, "kick", "bd", "bass drum"): return .Kick
	case has(n, "snare", "sd", "ghost"): return .Snare
	case has(n, "hat", "hh", "cymbal", "ride", "crash"): return .Hat
	case has(n, "clap", "snap"): return .Clap
	case has(n, "boom", "sub", "808", "bass"): return .Low
	case has(n, "vinyl", "noise", "amb", "fx", "chop", "vox", "pad"): return .Fx
	case n != "": return .Perc
	}
	return .None
}

pad_mode_name :: proc(m: Pad_Mode) -> string {
	switch m {
	case .Oneshot: return "oneshot"
	case .Hold: return "hold"
	case .Loop: return "loop"
	}
	return "oneshot"
}

pad_mode_parse :: proc(s: string) -> (Pad_Mode, bool) {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "oneshot", "one-shot", "one_shot": return .Oneshot, true
	case "hold", "gate": return .Hold, true
	case "loop": return .Loop, true
	}
	return .Oneshot, false
}

Kit_Pad :: struct {
	defined:     bool,
	name:        string,
	role:        Role,
	synth:       string,
	sample_file: string,
	params:      Pad_Params,
	line:        int,
}

Kit :: struct {
	name:    string,
	author:  string,
	seed:    u64,
	lofi:    Lofi,
	pads:    [NUM_PADS]Kit_Pad,
	recipes: [dynamic]Recipe,
	dir:     string, // directory for relative sample paths ("" for builtin)
	path:    string, // kit.ini path, or "builtin:<name>"
	builtin: bool,
}

kit_find_recipe :: proc(k: ^Kit, name: string) -> ^Recipe {
	for &r in k.recipes do if strings.equal_fold(r.name, name) do return &r
	return nil
}

// sets a pad parameter from a string; returns error text or ""
pad_param_set :: proc(p: ^Pad_Params, key, value: string) -> (known: bool, err: string) {
	switch strings.to_lower(key, context.temp_allocator) {
	case "gain":
		v, ok := parse_db(value)
		if !ok || v > 12 do return true, "gain: expected dB, e.g. -3dB"
		p.gain_db = v
	case "pan":
		v, ok := parse_plain(value)
		if !ok || v < -1 || v > 1 do return true, "pan: expected -1..1"
		p.pan = v
	case "tune":
		v, ok := parse_plain(value)
		if !ok || v < -24 || v > 24 do return true, "tune: expected -24..24 semitones"
		p.tune = v
	case "start":
		v, ok := strconv.parse_int(value)
		if !ok || v < 0 do return true, "start: expected a frame number >= 0"
		p.start = i32(v)
	case "end":
		v, ok := strconv.parse_int(value)
		if !ok || v < -1 do return true, "end: expected a frame number (or -1 = end)"
		p.end = i32(v)
	case "mode":
		m, ok := pad_mode_parse(value)
		if !ok do return true, "mode: expected oneshot | hold | loop"
		p.mode = m
	case "choke":
		v, ok := strconv.parse_int(value)
		if !ok || v < 0 || v > 8 do return true, "choke: expected 0..8"
		p.choke = u8(v)
	case "reverse":
		b, ok := parse_bool(value)
		if !ok do return true, "reverse: expected true/false"
		p.reverse = b
	case "attack":
		v, ok := parse_ms(value)
		if !ok || v < 0 || v > 5000 do return true, "attack: expected 0..5000 ms"
		p.attack_ms = v
	case "release":
		v, ok := parse_ms(value)
		if !ok || v < 0 || v > 10000 do return true, "release: expected 0..10000 ms"
		p.release_ms = v
	case "velocity_sens", "vel_sens":
		v, ok := parse_plain(value)
		if !ok || v < 0 || v > 1 do return true, "velocity_sens: expected 0..1"
		p.vel_sens = v
	case:
		return false, ""
	}
	return true, ""
}

kit_parse :: proc(text: string, dir: string, diags: ^[dynamic]Diag) -> (k: Kit, ok: bool) {
	k.seed = 1
	k.lofi = LOFI_OFF
	k.dir = strings.clone(dir)
	ini, iok := ini_parse(text, diags)
	defer ini_destroy(&ini)
	ok = iok
	for &p in k.pads do p.params = PAD_DEFAULTS

	err :: proc(diags: ^[dynamic]Diag, line: int, msg: string, ok: ^bool) {
		append(diags, Diag{line, msg, false})
		ok^ = false
	}

	// pass 1: create recipes in section order so line numbers are stable
	for sec in ini.sections {
		lname := strings.to_lower(sec.name, context.temp_allocator)
		if strings.has_prefix(lname, "synth.") {
			rn := sec.name[6:]
			if rn == "" {
				err(diags, sec.line, "synth section needs a name, e.g. [synth.kick]", &ok)
				continue
			}
			if kit_find_recipe(&k, rn) != nil {
				err(diags, sec.line, fmt.tprintf("duplicate recipe '%s'", rn), &ok)
				continue
			}
			append(&k.recipes, Recipe{name = strings.clone(rn), line = sec.line, gain_db = 0, lofi = LOFI_OFF})
		} else if strings.has_prefix(lname, "pad.") {
			idx, pok := parse_pad_id(sec.name[4:])
			if !pok {
				err(diags, sec.line, fmt.tprintf("bad pad id '%s' (expected A01..D16)", sec.name[4:]), &ok)
				continue
			}
			if k.pads[idx].defined {
				err(diags, sec.line, fmt.tprintf("pad %s defined twice", pad_id(idx)), &ok)
				continue
			}
			k.pads[idx].defined = true
			k.pads[idx].line = sec.line
		} else if lname != "kit" && lname != "kit.lofi" {
			err(diags, sec.line, fmt.tprintf("unknown section [%s] (expected [kit], [kit.lofi], [pad.A01], [synth.<name>])", sec.name), &ok)
		}
	}

	for e in ini.entries {
		lsec := strings.to_lower(e.section, context.temp_allocator)
		lkey := strings.to_lower(e.key, context.temp_allocator)
		switch {
		case e.section == "":
			err(diags, e.line, fmt.tprintf("'%s' is outside of any section", e.key), &ok)
		case lsec == "kit":
			switch lkey {
			case "name": k.name = strings.clone(e.value)
			case "author": k.author = strings.clone(e.value)
			case "seed":
				v, vok := strconv.parse_u64(e.value)
				if !vok do err(diags, e.line, "seed: expected a whole number", &ok)
				k.seed = v
			case: err(diags, e.line, fmt.tprintf("[kit]: unknown key '%s' (name, author, seed)", e.key), &ok)
			}
		case lsec == "kit.lofi":
			set: Lofi_Set
			known, lerr := lofi_apply_key(&k.lofi, &set, e.key, e.value)
			if !known {
				err(diags, e.line, fmt.tprintf("[kit.lofi]: unknown key '%s' (bits, rate, saturate, lowpass, wow, noise)", e.key), &ok)
			} else if lerr != "" {
				err(diags, e.line, lerr, &ok)
			}
		case strings.has_prefix(lsec, "pad."):
			idx, pok := parse_pad_id(e.section[4:])
			if !pok do continue
			p := &k.pads[idx]
			switch lkey {
			case "name": p.name = strings.clone(e.value)
			case "synth": p.synth = strings.clone(e.value)
			case "sample": p.sample_file = strings.clone(e.value)
			case "role":
				r, rok := role_from_string(e.value)
				if !rok do err(diags, e.line, "role: expected kick | snare | hat | clap | low | perc | fx", &ok)
				p.role = r
			case:
				known, perr := pad_param_set(&p.params, e.key, e.value)
				if !known {
					err(diags, e.line, fmt.tprintf("[%s]: unknown key '%s' (name, role, synth, sample, gain, pan, tune, mode, choke, attack, release, reverse, velocity_sens, start, end)", e.section, e.key), &ok)
				} else if perr != "" {
					err(diags, e.line, perr, &ok)
				}
			}
		case strings.has_prefix(lsec, "synth."):
			r := kit_find_recipe(&k, e.section[6:])
			if r == nil do continue
			switch {
			case lkey == "length":
				v, vok := parse_ms(e.value)
				if !vok || v <= 0 || v > 20000 do err(diags, e.line, "length: expected 1..20000 ms", &ok)
				r.length = v
			case lkey == "drive":
				v, vok := parse_plain(e.value)
				if !vok || v < 0 || v > 1 do err(diags, e.line, "drive: expected 0..1", &ok)
				r.drive = v
			case lkey == "gain":
				v, vok := parse_db(e.value)
				if !vok || v > 0.01 do err(diags, e.line, "gain: expected dB <= 0 (sounds are normalised to -1 dBFS first)", &ok)
				r.gain_db = v
			case lkey == "loop":
				b, bok := parse_bool(e.value)
				if !bok do err(diags, e.line, "loop: expected 1/0", &ok)
				r.loop = b
			case strings.has_prefix(lkey, "layer"):
				n, nok := strconv.parse_int(lkey[5:])
				if !nok || n < 1 || n > 4 {
					err(diags, e.line, "layer: use layer1 .. layer4", &ok)
					continue
				}
				// A bad layer is still stored (as far as it parsed), so the
				// checks below do not report a second error for the same line.
				L, lerr := parse_layer(e.value)
				if lerr != "" {
					err(diags, e.line, fmt.tprintf("%s: %s", e.key, lerr), &ok)
				}
				r.layers[n - 1] = L
				r.n_layers = max(r.n_layers, n)
			case:
				known, lerr := lofi_apply_key(&r.lofi, &r.lofi_set, e.key, e.value)
				if !known {
					err(diags, e.line, fmt.tprintf("[%s]: unknown key '%s' (length, drive, gain, loop, layer1..layer4, bits, rate, saturate, lowpass, wow, noise)", e.section, e.key), &ok)
				} else if lerr != "" {
					err(diags, e.line, lerr, &ok)
				}
			}
		}
	}

	// cross checks
	for &r in k.recipes {
		if r.n_layers == 0 do err(diags, r.line, fmt.tprintf("[synth.%s] has no layers (add layer1 = ...)", r.name), &ok)
		for i in 0 ..< r.n_layers {
			if r.layers[i].src == .Osc && r.layers[i].p0 == 0 && r.layers[i].p1 == 0 {
				err(diags, r.line, fmt.tprintf("[synth.%s] layer%d is empty", r.name, i + 1), &ok)
			}
		}
	}
	for &p, idx in k.pads {
		if !p.defined do continue
		if p.synth == "" && p.sample_file == "" {
			err(diags, p.line, fmt.tprintf("[pad.%s] needs 'synth = <recipe>' or 'sample = <file.wav>'", pad_id(idx)), &ok)
		} else if p.synth != "" && p.sample_file != "" {
			err(diags, p.line, fmt.tprintf("[pad.%s] has both synth and sample; pick one", pad_id(idx)), &ok)
		} else if p.synth != "" && kit_find_recipe(&k, p.synth) == nil {
			err(diags, p.line, fmt.tprintf("[pad.%s] refers to unknown recipe '%s'", pad_id(idx), p.synth), &ok)
		}
		if p.name == "" do p.name = strings.clone(p.synth != "" ? p.synth : base_name(p.sample_file))
		if p.role == .None do p.role = role_guess(p.name)
	}
	if k.name == "" do k.name = strings.clone(base_name(dir))
	return
}

// Role convention warnings (not errors).
kit_convention_warnings :: proc(k: ^Kit, diags: ^[dynamic]Diag) {
	expect := [8]Role{.Kick, .Kick, .Perc, .Low, .Snare, .Hat, .Hat, .Clap}
	label := [8]string{"kick", "kick", "short perc (rim/stick)", "low (boom/sub)", "snare", "closed hat", "open hat", "clap/snap"}
	for i in 0 ..< 8 {
		p := &k.pads[i]
		if !p.defined {
			append(diags, Diag{0, fmt.tprintf("convention: %s is empty (expected %s)", pad_id(i), label[i]), true})
			continue
		}
		if p.role != expect[i] {
			append(diags, Diag{p.line, fmt.tprintf("convention: %s is '%s' (role %s); the convention puts %s here", pad_id(i), p.name, role_name(p.role), label[i]), true})
		}
	}
	if k.pads[5].defined && k.pads[6].defined && (k.pads[5].params.choke == 0 || k.pads[5].params.choke != k.pads[6].params.choke) {
		append(diags, Diag{k.pads[6].line, "convention: A06 and A07 (hats) should share a choke group, e.g. choke = 1", true})
	}
}

// Renders / loads every pad sound.  Errors go to diags; failed pads stay nil.
kit_build_samples :: proc(k: ^Kit, out: ^[NUM_PADS]^Sample, diags: ^[dynamic]Diag) -> bool {
	ok := true
	for &p, idx in k.pads {
		out[idx] = nil
		if !p.defined do continue
		if p.synth != "" {
			r := kit_find_recipe(k, p.synth)
			if r == nil do continue
			out[idx] = synth_render(r, k.lofi, k.seed, p.name)
		} else if p.sample_file != "" {
			path := p.sample_file
			if !strings.has_prefix(path, "/") && k.dir != "" do path = path_join(k.dir, path, allocator = context.temp_allocator)
			s, serr := sample_load_file(path)
			if s == nil {
				append(diags, Diag{p.line, serr, false})
				ok = false
				continue
			}
			trimmed := sample_trim_silence(s, -60, -90)
			sample_free(s)
			delete(trimmed.name)
			trimmed.name = strings.clone(p.name)
			trimmed.path = strings.clone(path)
			out[idx] = trimmed
		}
	}
	return ok
}

kit_destroy :: proc(k: ^Kit) {
	for &p in k.pads {
		delete(p.name)
		delete(p.synth)
		delete(p.sample_file)
	}
	for &r in k.recipes do delete(r.name)
	delete(k.recipes)
	delete(k.name)
	delete(k.author)
	delete(k.dir)
	delete(k.path)
	k^ = {}
}

// ---------------------------------------------------------------- discovery

Kit_Ref :: struct {
	name:    string,
	path:    string, // kit.ini path, "" for builtin
	builtin: bool,
}

kit_list :: proc(allocator := context.allocator) -> [dynamic]Kit_Ref {
	out := make([dynamic]Kit_Ref, allocator)
	for b in BUILTIN_KITS {
		append(&out, Kit_Ref{strings.clone(b.name, allocator), "", true})
	}
	kd := kits_dir()
	infos, err := os.read_all_directory_by_path(kd, context.temp_allocator)
	if err == nil {
		names := make([dynamic]string, context.temp_allocator)
		for fi in infos {
			if fi.type != .Directory do continue
			ini := path_join(kd, fi.name, "kit.ini", allocator = context.temp_allocator)
			if os.is_file(ini) do append(&names, fi.name)
		}
		slice.sort(names[:])
		for n in names {
			if _, builtin := builtin_kit_ini(n); builtin do continue
			append(&out, Kit_Ref{strings.clone(n, allocator), path_join(kd, n, "kit.ini", allocator = allocator), false})
		}
	}
	return out
}

// Resolves a kit name, directory, or kit.ini path.
kit_resolve :: proc(name_or_path: string) -> (ref: Kit_Ref, ok: bool) {
	s := strings.trim_space(name_or_path)
	if s == "" || s == "builtin" do return Kit_Ref{BUILTIN_KIT_NAME, "", true}, true
	name := strings.trim_prefix(s, "builtin:")
	if _, builtin := builtin_kit_ini(name); builtin do return Kit_Ref{name, "", true}, true
	p := expand_home(s)
	if os.is_dir(p) {
		ini := path_join(p, "kit.ini")
		if os.is_file(ini) do return Kit_Ref{base_name(strings.trim_right(p, "/")), abs_path(ini), false}, true
	}
	if os.is_file(p) && strings.has_suffix(p, ".ini") do return Kit_Ref{base_name(dir_of(abs_path(p))), abs_path(p), false}, true
	ini := path_join(kits_dir(), s, "kit.ini")
	if os.is_file(ini) do return Kit_Ref{s, ini, false}, true
	return {}, false
}

kit_load_ref :: proc(ref: Kit_Ref, diags: ^[dynamic]Diag) -> (k: Kit, ok: bool) {
	if ref.builtin {
		ini, found := builtin_kit_ini(ref.name)
		if !found {
			append(diags, Diag{0, fmt.tprintf("no built-in kit '%s'", ref.name), false})
			return {}, false
		}
		k, ok = kit_parse(ini, "", diags)
		k.builtin = true
		k.path = strings.concatenate({"builtin:", ref.name})
		return
	}
	text, rok := read_file(ref.path)
	if !rok {
		append(diags, Diag{0, fmt.tprintf("cannot read %s", ref.path), false})
		return {}, false
	}
	defer delete(text)
	k, ok = kit_parse(text, dir_of(ref.path), diags)
	k.path = strings.clone(ref.path)
	return
}

kit_text :: proc(ref: Kit_Ref) -> (string, bool) {
	if ref.builtin {
		ini, found := builtin_kit_ini(ref.name)
		return strings.clone(ini), found
	}
	return read_file(ref.path)
}

// copies the built-in kit as a starting point: kits/<name>/kit.ini
kit_new_from_template :: proc(name: string) -> (ini_path: string, err: string) {
	n := strings.trim_space(name)
	if n == "" || strings.contains_any(n, "/\\") || n[0] == '.' do return "", fmt.tprintf("bad kit name '%s'", n)
	dir := path_join(kits_dir(), n)
	ini := path_join(dir, "kit.ini")
	if os.exists(ini) do return "", fmt.tprintf("%s already exists", ini)
	if !ensure_dir(dir) do return "", fmt.tprintf("cannot create %s", dir)
	text, _ := strings.replace(BUILTIN_KITS[0].ini, "name   = basic", fmt.tprintf("name   = %s", n), 1, context.temp_allocator)
	text, _ = strings.replace(text, "author = zzla", "author = you", 1, context.temp_allocator)
	if !write_file(ini, text) do return "", fmt.tprintf("cannot write %s", ini)
	return ini, ""
}
