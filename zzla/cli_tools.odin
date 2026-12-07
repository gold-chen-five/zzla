package zzla

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

// ---------------------------------------------------------------- argument helper

Args :: struct {
	pos:   [dynamic]string,
	flags: map[string]string, // "-o" -> value, "--json" -> ""
}

BOOL_FLAGS :: []string{"--json", "--latency", "--ui", "--help", "-h", "--quiet", "--stress", "--force", "--simulated", "--metro", "--16bit"}

parse_args :: proc(argv: []string) -> Args {
	a: Args
	a.flags = make(map[string]string)
	i := 0
	for i < len(argv) {
		s := argv[i]
		if strings.has_prefix(s, "-") && len(s) > 1 && !is_number(s) {
			if eq := strings.index_byte(s, '='); eq > 0 {
				a.flags[s[:eq]] = s[eq + 1:]
			} else {
				is_bool := false
				for b in BOOL_FLAGS do if b == s do is_bool = true
				if !is_bool && i + 1 < len(argv) {
					a.flags[s] = argv[i + 1]
					i += 1
				} else {
					a.flags[s] = ""
				}
			}
		} else {
			append(&a.pos, s)
		}
		i += 1
	}
	return a
}

is_number :: proc(s: string) -> bool {
	_, ok := strconv.parse_f64(s)
	return ok
}

arg_flag :: proc(a: ^Args, names: ..string) -> (string, bool) {
	for n in names {
		if v, ok := a.flags[n]; ok do return v, true
	}
	return "", false
}

// ---------------------------------------------------------------- offline rendering

Offline_Pads :: struct {
	samples: [NUM_PADS]^Sample,
	params:  [NUM_PADS]Pad_Params,
}

offline_pads_from_kit :: proc(k: ^Kit, samples: ^[NUM_PADS]^Sample) -> Offline_Pads {
	op: Offline_Pads
	for i in 0 ..< NUM_PADS {
		op.samples[i] = samples[i]
		op.params[i] = k.pads[i].params
	}
	return op
}

// Renders a pattern for `loops` passes (+ tail seconds) with the given pads.
render_pattern_offline :: proc(pads: ^Offline_Pads, pat: ^Pattern, loops: f64, tail_sec: f64, metro := false) -> ^Sample {
	e := engine_create()
	defer engine_destroy(e)
	for i in 0 ..< NUM_PADS {
		e.pads[i].sample = pads.samples[i]
		e.pads[i].params = pads.params[i]
	}
	pp := play_pattern_compile(pat)
	defer play_pattern_free(pp)
	e.pattern = pp
	engine_set_bpm_direct(e, f64(pat.bpm))
	e.metro_on = metro
	engine_send(e, Engine_Event{kind = .Play})
	total_ticks := pp.length * loops
	frames := int(total_ticks / e.tpf + tail_sec * SAMPLE_RATE)
	out := sample_make(frames, "render")
	BLOCK :: 64
	f := 0
	stopped := false
	for f < frames {
		n := min(BLOCK, frames - f)
		// stop the sequencer once the requested passes are done
		if !stopped && f64(f) * e.tpf >= total_ticks {
			engine_send(e, Engine_Event{kind = .Stop})
			stopped = true
		}
		engine_process(e, out.data[f * 2:], n)
		for {
			_, ok := spsc_pop(&e.q_ret)
			if !ok do break
		}
		f += n
	}
	sample_finalize(out)
	return out
}

Audition_Entry :: struct {
	pad:      int,
	name:     string,
	start_ms: f64,
	len_ms:   f64,
	peak_db:  f32,
	rms_db:   f32,
	silent:   bool,
	clipped:  bool,
}

// Plays every defined pad one after the other.
render_audition :: proc(k: ^Kit, samples: ^[NUM_PADS]^Sample, entries: ^[dynamic]Audition_Entry) -> ^Sample {
	e := engine_create()
	defer engine_destroy(e)
	GAP :: SAMPLE_RATE * 150 / 1000
	starts: [NUM_PADS]int
	total := 0
	for i in 0 ..< NUM_PADS {
		e.pads[i].sample = samples[i]
		e.pads[i].params = k.pads[i].params
		e.pads[i].params.mode = .Oneshot // loops play once in an audition
		s := samples[i]
		starts[i] = -1
		if s == nil do continue
		p := k.pads[i].params
		lo := clamp(int(p.start), 0, s.frames)
		hi := p.end < 0 ? s.frames : clamp(int(p.end), lo, s.frames)
		step := 1.0
		if p.tune != 0 do step = math.pow(2.0, f64(p.tune) / 12)
		dur := int(f64(hi - lo) / step)
		total = (total + 63) / 64 * 64
		starts[i] = total
		an := analyze_sample(s)
		append(entries, Audition_Entry{
			pad = i, name = k.pads[i].name, start_ms = f64(total) * 1000 / SAMPLE_RATE,
			len_ms = f64(dur) * 1000 / SAMPLE_RATE, peak_db = an.peak_db, rms_db = an.rms_db,
			silent = an.silent, clipped = an.clipped > 0,
		})
		delete(an.onsets_ms)
		total += dur + GAP
	}
	out := sample_make(max(total, 1), "audition")
	f := 0
	for f < total {
		for i in 0 ..< NUM_PADS {
			if starts[i] >= f && starts[i] < f + 64 {
				engine_send(e, Engine_Event{kind = .Trigger, pad = i16(i), vel = 127})
			}
		}
		n := min(64, total - f)
		engine_process(e, out.data[f * 2:], n)
		for {
			_, ok := spsc_pop(&e.q_ret)
			if !ok do break
		}
		f += n
	}
	sample_finalize(out)
	return out
}

// ---------------------------------------------------------------- loading helpers for CLI

load_kit_for_cli :: proc(name: string, samples: ^[NUM_PADS]^Sample, k: ^Kit) -> bool {
	ref, ok := kit_resolve(name)
	if !ok {
		eprintf("zzla: kit '%s' not found (try `zzla kit list`)\n", name)
		return false
	}
	diags := make([dynamic]Diag)
	kk, kok := kit_load_ref(ref, &diags)
	file := ref.builtin ? fmt.tprintf("builtin:%s", ref.name) : ref.path
	if !kok {
		diags_print(diags[:], file)
		return false
	}
	if !kit_build_samples(&kk, samples, &diags) {
		diags_print(diags[:], file)
		return false
	}
	k^ = kk
	return true
}

// ---------------------------------------------------------------- commands

cmd_render :: proc(argv: []string) -> int {
	a := parse_args(argv)
	if len(a.pos) < 1 {
		eprintf("usage: zzla render <pattern.pat> [-k kit] [-o out.wav] [--bars N] [--loops N] [--tail sec] [--metro] [--16bit]\n")
		return 2
	}
	text, ok := read_file(a.pos[0])
	if !ok {
		eprintf("zzla: cannot read %s\n", a.pos[0])
		return 1
	}
	diags := make([dynamic]Diag)
	pat, pok := pattern_parse(text, &diags)
	if !pok {
		diags_print(diags[:], a.pos[0])
		return 1
	}
	kit_name, _ := arg_flag(&a, "-k", "--kit")
	k: Kit
	samples: [NUM_PADS]^Sample
	if !load_kit_for_cli(kit_name, &samples, &k) do return 1
	loops := 1.0
	if v, has := arg_flag(&a, "--loops"); has {
		loops, _ = strconv.parse_f64(v)
	}
	if v, has := arg_flag(&a, "--bars"); has {
		b, _ := strconv.parse_f64(v)
		loops = b / f64(pat.bars)
	}
	tail := 1.0
	if v, has := arg_flag(&a, "--tail"); has do tail, _ = strconv.parse_f64(v)
	_, metro := arg_flag(&a, "--metro")
	pads := offline_pads_from_kit(&k, &samples)
	out := render_pattern_offline(&pads, &pat, loops, tail, metro)
	path, has_o := arg_flag(&a, "-o", "--out")
	if !has_o do path = strings.concatenate({strings.trim_suffix(a.pos[0], ".pat"), ".wav"})
	_, b16 := arg_flag(&a, "--16bit")
	if !sample_save_wav(out, path, b16 ? 16 : 32) {
		eprintf("zzla: cannot write %s\n", path)
		return 1
	}
	an := analyze_sample(out)
	_, js := arg_flag(&a, "--json")
	if js {
		b := strings.builder_make()
		strings.write_string(&b, `{"out":`)
		json_escape(&b, path)
		fmt.sbprintf(&b, `,"seconds":%.3f,"peak_db":%.2f,"rms_db":%.2f,"notes":%d}`, an.seconds, an.peak_db, an.rms_db, len(pat.notes))
		fmt.println(strings.to_string(b))
	} else {
		fmt.printf("wrote %s  (%.2f s, peak %.1f dBFS, rms %.1f dBFS, %d notes, %v bpm)\n", path, an.seconds, an.peak_db, an.rms_db, len(pat.notes), pat.bpm)
	}
	return 0
}

cmd_analyze :: proc(argv: []string) -> int {
	a := parse_args(argv)
	if len(a.pos) < 1 {
		eprintf("usage: zzla analyze <file.wav> [--json]\n")
		return 2
	}
	s, err := sample_load_file(a.pos[0])
	if s == nil {
		eprintf("zzla: %s\n", err)
		return 1
	}
	an := analyze_sample(s)
	_, js := arg_flag(&a, "--json")
	if js {
		b := strings.builder_make()
		strings.write_string(&b, `{"file":`)
		json_escape(&b, a.pos[0])
		fmt.sbprintf(&b, `,"frames":%d,"seconds":%.4f,"peak_db":%.2f,"rms_db":%.2f,"clipped_samples":%d,"dc":%.5f,"silent":%v,"first_sound_ms":%.2f,"onsets_ms":[`,
			an.frames, an.seconds, an.peak_db, an.rms_db, an.clipped, an.dc, an.silent, an.first_ms)
		for o, i in an.onsets_ms {
			if i > 0 do strings.write_byte(&b, ',')
			fmt.sbprintf(&b, "%.2f", o)
		}
		strings.write_string(&b, "]}")
		fmt.println(strings.to_string(b))
	} else {
		fmt.printf("file       %s\n", a.pos[0])
		fmt.printf("length     %.3f s (%d frames @ 48 kHz)\n", an.seconds, an.frames)
		fmt.printf("peak       %.2f dBFS%s\n", an.peak_db, an.clipped > 0 ? fmt.tprintf("  (%d clipped samples!)", an.clipped) : "")
		fmt.printf("rms        %.2f dBFS\n", an.rms_db)
		fmt.printf("dc offset  %.5f\n", an.dc)
		fmt.printf("silent     %v\n", an.silent)
		fmt.printf("first      %.2f ms\n", an.first_ms)
		fmt.printf("onsets     %d:", len(an.onsets_ms))
		for o, i in an.onsets_ms {
			if i >= 64 {
				fmt.printf(" …")
				break
			}
			fmt.printf(" %.1f", o)
		}
		fmt.println(" ms")
	}
	return 0
}

cmd_pat :: proc(argv: []string) -> int {
	a := parse_args(argv)
	if len(a.pos) < 2 || a.pos[0] != "check" {
		eprintf("usage: zzla pat check <file.pat> [--json]\n")
		return 2
	}
	text, ok := read_file(a.pos[1])
	if !ok {
		eprintf("zzla: cannot read %s\n", a.pos[1])
		return 1
	}
	diags := make([dynamic]Diag)
	pat, pok := pattern_parse(text, &diags)
	if _, js := arg_flag(&a, "--json"); js {
		b := strings.builder_make()
		fmt.sbprintf(&b, `{{"ok":%v`, pok)
		if pok do fmt.sbprintf(&b, `,"notes":%d,"bars":%d,"bpm":%v,"swing":%v`, len(pat.notes), pat.bars, pat.bpm, pat.swing)
		strings.write_string(&b, `,"diagnostics":[`)
		for d, i in diags {
			if i > 0 do strings.write_byte(&b, ',')
			fmt.sbprintf(&b, `{{"line":%d,"severity":"%s","message":`, d.line, d.warn ? "warning" : "error")
			json_escape(&b, d.msg)
			strings.write_byte(&b, '}')
		}
		strings.write_string(&b, "]}")
		fmt.println(strings.to_string(b))
		return pok ? 0 : 1
	}
	diags_print(diags[:], a.pos[1])
	if !pok do return 1
	fmt.printf("%s: ok (%d notes, %d bars, %v bpm, swing %v)\n", a.pos[1], len(pat.notes), pat.bars, pat.bpm, pat.swing)
	return 0
}

KIT_USAGE :: `usage:
  zzla kit list                       list kits (built-in + ~/.config/zzla/kits)
  zzla kit new <name>                 create ~/.config/zzla/kits/<name>/kit.ini from the basic kit
  zzla kit check <kit>                check syntax + role convention (errors show line numbers)
  zzla kit build <kit>                check, then synthesise every sound and verify levels
  zzla kit audition <kit> [-o a.wav]  render all pads one after another
  zzla kit export <kit> <dir>         write the kit (ini) into <dir>
  <kit> = a kit name, a directory containing kit.ini, or a kit.ini path
`

cmd_kit :: proc(argv: []string) -> int {
	a := parse_args(argv)
	if len(a.pos) < 1 {
		eprintf(KIT_USAGE)
		return 2
	}
	_, js := arg_flag(&a, "--json")
	switch a.pos[0] {
	case "list":
		refs := kit_list()
		for r in refs {
			if js {
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, `{"name":`)
				json_escape(&b, r.name)
				strings.write_string(&b, `,"path":`)
				json_escape(&b, r.builtin ? "builtin" : r.path)
				strings.write_string(&b, "}")
				fmt.println(strings.to_string(b))
			} else {
				fmt.printf("%-20s %s\n", r.name, r.builtin ? "(builtin)" : r.path)
			}
		}
		return 0
	case "new":
		if len(a.pos) < 2 {
			eprintf("usage: zzla kit new <name>\n")
			return 2
		}
		ini, err := kit_new_from_template(a.pos[1])
		if err != "" {
			eprintf("zzla: %s\n", err)
			return 1
		}
		fmt.printf("created %s\n", ini)
		return 0
	case "check", "build", "audition":
		if len(a.pos) < 2 {
			eprintf("usage: zzla kit %s <kit>\n", a.pos[0])
			return 2
		}
		ref, ok := kit_resolve(a.pos[1])
		if !ok {
			eprintf("zzla: kit '%s' not found\n", a.pos[1])
			return 1
		}
		file := ref.builtin ? fmt.tprintf("builtin:%s/kit.ini", ref.name) : ref.path
		diags := make([dynamic]Diag)
		k, kok := kit_load_ref(ref, &diags)
		if kok do kit_convention_warnings(&k, &diags)
		// sample files must exist
		if kok {
			for &p, i in k.pads {
				if !p.defined || p.sample_file == "" do continue
				path := p.sample_file
				if !strings.has_prefix(path, "/") do path = path_join(k.dir, path)
				if !os.is_file(path) {
					append(&diags, Diag{p.line, fmt.tprintf("[pad.%s] sample file not found: %s", pad_id(i), path), false})
					kok = false
				}
			}
		}
		if js {
			print_diags_json(diags[:], kok)
		} else {
			diags_print(diags[:], file)
		}
		if !kok do return 1
		if a.pos[0] == "check" {
			if !js {
				n := 0
				for p in k.pads do if p.defined do n += 1
				fmt.printf("%s: ok (%d pads, %d recipes)\n", file, n, len(k.recipes))
			}
			return 0
		}
		samples: [NUM_PADS]^Sample
		bdiags := make([dynamic]Diag)
		if !kit_build_samples(&k, &samples, &bdiags) {
			diags_print(bdiags[:], file)
			return 1
		}
		entries := make([dynamic]Audition_Entry)
		aud := render_audition(&k, &samples, &entries)
		problems := 0
		for en in entries {
			if en.silent || en.clipped || en.peak_db > -0.3 do problems += 1
		}
		if a.pos[0] == "audition" {
			out, has := arg_flag(&a, "-o", "--out")
			if !has do out = fmt.aprintf("%s-audition.wav", k.name)
			if !sample_save_wav(aud, out, 32) {
				eprintf("zzla: cannot write %s\n", out)
				return 1
			}
			if !js do fmt.printf("wrote %s (%.2f s)\n", out, f64(aud.frames) / SAMPLE_RATE)
		}
		if js {
			b := strings.builder_make()
			strings.write_string(&b, `{"kit":`)
			json_escape(&b, k.name)
			strings.write_string(&b, `,"pads":[`)
			for en, i in entries {
				if i > 0 do strings.write_byte(&b, ',')
				strings.write_string(&b, `{"pad":`)
				json_escape(&b, pad_id(en.pad))
				strings.write_string(&b, `,"name":`)
				json_escape(&b, en.name)
				fmt.sbprintf(&b, `,"start_ms":%.1f,"length_ms":%.1f,"peak_db":%.2f,"rms_db":%.2f,"silent":%v,"clipped":%v}`,
					en.start_ms, en.len_ms, en.peak_db, en.rms_db, en.silent, en.clipped)
			}
			fmt.sbprintf(&b, `],"problems":%d}`, problems)
			fmt.println(strings.to_string(b))
		} else {
			fmt.printf("%-4s %-16s %9s %9s %9s  %s\n", "pad", "name", "length", "peak", "rms", "")
			for en in entries {
				note := ""
				if en.silent {
					note = "SILENT"
				} else if en.clipped || en.peak_db > -0.3 {
					note = "CLIPS"
				}
				fmt.printf("%-4s %-16s %7.0fms %6.1fdB %6.1fdB  %s\n", pad_id(en.pad), en.name, en.len_ms, en.peak_db, en.rms_db, note)
			}
			fmt.printf("%d sounds, %d problems\n", len(entries), problems)
		}
		return problems > 0 ? 1 : 0
	case "export":
		if len(a.pos) < 3 {
			eprintf("usage: zzla kit export <kit> <dir>\n")
			return 2
		}
		ref, ok := kit_resolve(a.pos[1])
		if !ok {
			eprintf("zzla: kit '%s' not found\n", a.pos[1])
			return 1
		}
		text, tok := kit_text(ref)
		if !tok {
			eprintf("zzla: cannot read kit\n")
			return 1
		}
		dir := a.pos[2]
		if !ensure_dir(dir) {
			eprintf("zzla: cannot create %s\n", dir)
			return 1
		}
		out := path_join(dir, "kit.ini")
		if !write_file(out, text) {
			eprintf("zzla: cannot write %s\n", out)
			return 1
		}
		fmt.printf("wrote %s\n", out)
		return 0
	}
	eprintf(KIT_USAGE)
	return 2
}

print_diags_json :: proc(diags: []Diag, ok: bool) {
	b := strings.builder_make()
	fmt.sbprintf(&b, `{{"ok":%v,"diagnostics":[`, ok)
	for d, i in diags {
		if i > 0 do strings.write_byte(&b, ',')
		fmt.sbprintf(&b, `{{"line":%d,"severity":"%s","message":`, d.line, d.warn ? "warning" : "error")
		json_escape(&b, d.msg)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]}")
	fmt.println(strings.to_string(b))
}
