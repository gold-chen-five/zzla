// Unit tests: `./build.sh test` (odin test zzla).
// They cover the text formats (ini, kit, pattern), the realtime plumbing
// (queue, key parser, MIDI), and the sound itself (determinism, levels, timing).
package zzla

import "core:math"
import "core:os"
import "core:strings"
import "core:testing"

// ================================================================ text formats

@(test)
test_ini_sections_comments_and_errors :: proc(t: ^testing.T) {
	text := "; comment\n[kit]\nname = dusty ; trailing comment\n\nbroken line\n[pad.A01]\nsynth = kick\n"
	diags := make([dynamic]Diag, context.temp_allocator)
	ini, ok := ini_parse(text, &diags)
	defer ini_destroy(&ini)

	testing.expect(t, !ok, "a line without '=' is an error")
	testing.expect_value(t, len(diags), 1)
	if len(diags) == 1 {
		testing.expect_value(t, diags[0].line, 5)
	}
	name, has := ini_get(&ini, "kit", "name")
	testing.expect(t, has)
	testing.expect_value(t, name, "dusty")
	synth, _ := ini_get(&ini, "pad.A01", "synth")
	testing.expect_value(t, synth, "kick")
}

@(test)
test_kit_error_points_at_the_line :: proc(t: ^testing.T) {
	text := "[kit]\nname = t\n[pad.A01]\nsynth = k\n[synth.k]\nlayer1 = osc sine pitch 100Hz amp decai 100ms\n"
	diags := make([dynamic]Diag, context.temp_allocator)
	k, ok := kit_parse(text, "", &diags)
	defer kit_destroy(&k)

	testing.expect(t, !ok)
	found := false
	for d in diags {
		if !d.warn && d.line == 6 && strings.contains(d.msg, "decai") {
			found = true
		}
	}
	testing.expectf(t, found, "expected an error on line 6 naming 'decai', got %v", diags[:])
}

@(test)
test_builtin_kits_follow_the_role_convention :: proc(t: ^testing.T) {
	for b in BUILTIN_KITS {
		diags := make([dynamic]Diag, context.temp_allocator)
		k, ok := kit_parse(b.ini, "", &diags)
		defer kit_destroy(&k)
		testing.expectf(t, ok, "%s does not parse: %v", b.name, diags[:])
		testing.expect_value(t, k.name, b.name)
		kit_convention_warnings(&k, &diags)
		testing.expectf(t, len(diags) == 0, "%s should have no diagnostics, got %v", b.name, diags[:])
	}
}

@(test)
test_kit_list_owns_every_string :: proc(t: ^testing.T) {
	refs := kit_list()
	testing.expect(t, len(refs) > 0 && refs[0].builtin)
	for r in refs {
		delete(r.name)
		delete(r.path)
	}
	delete(refs)
}

@(test)
test_pattern_round_trip :: proc(t: ^testing.T) {
	diags := make([dynamic]Diag, context.temp_allocator)
	a, ok := pattern_parse(DEMO_PAT, &diags)
	defer pattern_destroy(&a)
	testing.expect(t, ok)

	// an off-grid note must survive as an '@' line
	pattern_add(&a, 742, 4, 90)
	text := pattern_write(&a, context.temp_allocator)
	testing.expect(t, strings.contains(text, "@ A05 tick 742 vel 90"))

	b, ok2 := pattern_parse(text, &diags)
	defer pattern_destroy(&b)
	testing.expect(t, ok2)
	testing.expect_value(t, b.bpm, a.bpm)
	testing.expect_value(t, b.swing, a.swing)
	testing.expect_value(t, b.bars, a.bars)
	testing.expect_value(t, len(b.notes), len(a.notes))
	for i in 0 ..< min(len(a.notes), len(b.notes)) {
		testing.expect_value(t, b.notes[i], a.notes[i])
	}
}

@(test)
test_pattern_error_line :: proc(t: ^testing.T) {
	diags := make([dynamic]Diag, context.temp_allocator)
	p, ok := pattern_parse("bpm 90\nbars 1\nA01 | x... x... |\n", &diags)
	defer pattern_destroy(&p)
	testing.expect(t, !ok, "8 cells in a 16-cell bar is an error")
	testing.expect(t, len(diags) > 0 && diags[0].line == 3)
}

@(test)
test_quantize :: proc(t: ^testing.T) {
	testing.expect_value(t, quantize_tick(0, .Q16), 0)
	testing.expect_value(t, quantize_tick(11, .Q16), 0)
	testing.expect_value(t, quantize_tick(13, .Q16), 24)
	testing.expect_value(t, quantize_tick(-13, .Q16), -24) // a hit just before the loop start
	testing.expect_value(t, quantize_tick(70, .Q8), 48)
	testing.expect_value(t, quantize_tick(17, .Q16T), 16)
	testing.expect_value(t, quantize_tick(7, .Q32), 12)
	testing.expect_value(t, quantize_tick(7.4, .Off), 7)
}

@(test)
test_swing_moves_only_offbeat_sixteenths :: proc(t: ^testing.T) {
	testing.expect_value(t, swing_tick(0, 66), 0)
	testing.expect_value(t, swing_tick(48, 66), 48)
	testing.expect(t, swing_tick(24, 50) == 24)
	testing.expect(t, abs(swing_tick(24, 75) - 36) < 1e-6, "75% swing puts the offbeat at 3/4 of the 8th")
}

// ================================================================ keys and queues

@(test)
test_keymap_homerow :: proc(t: ^testing.T) {
	km := keymap_preset("homerow")
	defer keymap_destroy(&km)
	tab := keymap_table(&km)
	defer free(tab)
	testing.expect_value(t, keymap_table_lookup(tab, 'f'), 0)
	testing.expect_value(t, keymap_table_lookup(tab, 'a'), 3)
	testing.expect_value(t, keymap_table_lookup(tab, 'j'), 4)
	testing.expect_value(t, keymap_table_lookup(tab, ';'), 7)
	testing.expect_value(t, keymap_table_lookup(tab, 'r'), 8)
	testing.expect_value(t, keymap_table_lookup(tab, 'p'), 15)
	testing.expect_value(t, keymap_table_lookup(tab, 'g'), -1)
}

@(test)
test_spsc_order_and_capacity :: proc(t: ^testing.T) {
	q := new(Spsc(int, 8))
	defer free(q)
	for i in 0 ..< 8 {
		testing.expect(t, spsc_push(q, i))
	}
	testing.expect(t, !spsc_push(q, 99), "a full queue refuses")
	for i in 0 ..< 8 {
		v, ok := spsc_pop(q)
		testing.expect(t, ok)
		testing.expect_value(t, v, i)
	}
	_, ok := spsc_pop(q)
	testing.expect(t, !ok)
}

@(test)
test_key_parser :: proc(t: ^testing.T) {
	p: Key_Parser
	defer delete(p.buf)
	defer delete(p.paste)
	items := make([dynamic]Input_Item, context.temp_allocator)

	// kitty: press, repeat, release of 'f'; Ctrl+Space; Shift+f with text
	key_parser_feed(&p, transmute([]u8)string("\x1b[102u\x1b[102;1:2u\x1b[102;1:3u\x1b[32;5u\x1b[102;2;70u"), 1, &items)
	testing.expect_value(t, len(items), 5)
	if len(items) == 5 {
		testing.expect_value(t, items[0].key.key, Key('f'))
		testing.expect_value(t, items[0].key.kind, Key_Kind.Press)
		testing.expect_value(t, items[1].key.kind, Key_Kind.Repeat)
		testing.expect_value(t, items[2].key.kind, Key_Kind.Release)
		testing.expect_value(t, items[3].key.key, KEY_SPACE)
		testing.expect(t, .Ctrl in items[3].key.mods)
		testing.expect(t, .Shift in items[4].key.mods)
		testing.expect_value(t, items[4].key.text, 'F')
	}

	// legacy: plain letter, arrow, Ctrl+R
	clear(&items)
	key_parser_feed(&p, transmute([]u8)string("f\x1b[A\x12"), 1, &items)
	testing.expect_value(t, len(items), 3)
	if len(items) == 3 {
		testing.expect_value(t, items[0].key.key, Key('f'))
		testing.expect_value(t, items[1].key.key, KEY_UP)
		testing.expect_value(t, items[2].key.key, Key('r'))
		testing.expect(t, .Ctrl in items[2].key.mods)
	}

	// bracketed paste (a file dropped on the terminal), split across reads
	clear(&items)
	key_parser_feed(&p, transmute([]u8)string("\x1b[200~'/tmp/a b"), 1, &items)
	key_parser_feed(&p, transmute([]u8)string(".wav'\x1b[201~"), 1, &items)
	testing.expect_value(t, len(items), 1)
	if len(items) == 1 {
		testing.expect_value(t, items[0].kind, Input_Item_Kind.Paste)
		testing.expect_value(t, paste_to_path(items[0].str), "/tmp/a b.wav")
		delete(items[0].str)
	}
}

@(test)
test_paste_paths :: proc(t: ^testing.T) {
	testing.expect_value(t, paste_to_path("file:///tmp/x%20y.wav"), "/tmp/x y.wav")
	testing.expect_value(t, paste_to_path("/tmp/a\\ b.wav\n"), "/tmp/a b.wav")
	testing.expect_value(t, paste_to_path("\"/tmp/q.flac\""), "/tmp/q.flac")
}

@(test)
test_midi_parser :: proc(t: ^testing.T) {
	p: Midi_Parser
	feed :: proc(p: ^Midi_Parser, bytes: []u8) -> (msgs: [4]Midi_Msg, n: int) {
		for b in bytes {
			m := midi_parse_byte(p, b)
			if m.kind != .None && n < len(msgs) {
				msgs[n] = m
				n += 1
			}
		}
		return
	}
	// note on, running-status note on, clock byte in the middle, velocity 0 = off
	msgs, n := feed(&p, {0x99, 36, 100, 38, 0xF8, 90, 36, 0})
	testing.expect_value(t, n, 3)
	testing.expect_value(t, msgs[0], Midi_Msg{.Note_On, 36, 100})
	testing.expect_value(t, msgs[1], Midi_Msg{.Note_On, 38, 90})
	testing.expect_value(t, msgs[2], Midi_Msg{.Note_Off, 36, 0})
}

// ================================================================ control protocol

@(test)
test_ctl_args_from_command_line :: proc(t: ^testing.T) {
	cmd := ctl_find("pad.set")
	args, err := ctl_args_json(cmd, {"A03", "tune=-2", "gain=-3dB", "reverse=on"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, args, `{"pad":"A03","tune":-2,"gain":"-3dB","reverse":true}`)

	_, err2 := ctl_args_json(ctl_find("transport.bpm"), {"fast"})
	testing.expect(t, err2 != "", "bpm must be a number")
}

// ================================================================ sound

@(private = "file")
build_builtin :: proc(samples: ^[NUM_PADS]^Sample) -> (k: Kit, ok: bool) {
	diags := make([dynamic]Diag, context.temp_allocator)
	k, ok = kit_parse(BUILTIN_KITS[0].ini, "", &diags)
	if ok {
		ok = kit_build_samples(&k, samples, &diags)
	}
	return
}

@(private = "file")
free_samples :: proc(samples: ^[NUM_PADS]^Sample) {
	for s in samples {
		if s != nil {
			sample_free(s)
		}
	}
}

@(test)
test_synthesis_is_deterministic :: proc(t: ^testing.T) {
	a, b: [NUM_PADS]^Sample
	ka, _ := build_builtin(&a)
	kb, _ := build_builtin(&b)
	defer {
		free_samples(&a)
		free_samples(&b)
		kit_destroy(&ka)
		kit_destroy(&kb)
	}
	for i in 0 ..< 16 {
		testing.expect(t, a[i] != nil && b[i] != nil)
		if a[i] == nil || b[i] == nil {
			continue
		}
		testing.expect_value(t, a[i].frames, b[i].frames)
		same := len(a[i].data) == len(b[i].data)
		for j in 0 ..< min(len(a[i].data), len(b[i].data)) {
			if a[i].data[j] != b[i].data[j] {
				same = false
				break
			}
		}
		testing.expectf(t, same, "pad %s differs between two builds", pad_id(i))
	}
}

@(test)
test_builtin_levels :: proc(t: ^testing.T) {
	samples: [NUM_PADS]^Sample
	k, ok := build_builtin(&samples)
	defer {
		free_samples(&samples)
		kit_destroy(&k)
	}
	testing.expect(t, ok)
	for i in 0 ..< 16 {
		s := samples[i]
		if s == nil {
			testing.expectf(t, false, "%s has no sound", pad_id(i))
			continue
		}
		peak_db := lin_to_db(s.peak)
		testing.expectf(t, peak_db <= -0.9, "%s peaks at %.2f dBFS (should leave headroom)", pad_id(i), peak_db)
		testing.expectf(t, peak_db > -30, "%s is nearly silent (%.1f dBFS)", pad_id(i), peak_db)
		// sounds start right away: no silent gap before the attack
		first := first_frame_above(s, db_to_lin(-40))
		testing.expectf(t, first < SAMPLE_RATE / 1000 * 15, "%s starts %d frames late", pad_id(i), first)
	}
}

@(test)
test_render_timing :: proc(t: ^testing.T) {
	samples: [NUM_PADS]^Sample
	k, _ := build_builtin(&samples)
	defer {
		free_samples(&samples)
		kit_destroy(&k)
	}
	// a rim (short, sharp) on every beat at 120 BPM: onsets at 0, 500, 1000, 1500 ms
	diags := make([dynamic]Diag, context.temp_allocator)
	pat, ok := pattern_parse("bpm 120\nbars 1\nA03 | x... x... x... x... |\n", &diags)
	defer pattern_destroy(&pat)
	testing.expect(t, ok)

	pads := offline_pads_from_kit(&k, &samples)
	out := render_pattern_offline(&pads, &pat, 1, 0.2)
	defer sample_free(out)
	an := analyze_sample(out)
	defer delete(an.onsets_ms)

	want := [4]f64{0, 500, 1000, 1500}
	testing.expectf(t, len(an.onsets_ms) == 4, "expected 4 onsets, got %v", an.onsets_ms[:])
	for w, i in want {
		if i >= len(an.onsets_ms) {
			break
		}
		testing.expectf(t, math.abs(an.onsets_ms[i] - w) < 1, "onset %d at %.2f ms, expected %.0f ms", i, an.onsets_ms[i], w)
	}
}

// ================================================================ interface language

@(test)
test_language_setting :: proc(t: ^testing.T) {
	testing.expect_value(t, lang_resolve("en"), Lang.En)
	testing.expect_value(t, lang_resolve("zh-TW"), Lang.Zh_TW)

	saved, had := os.lookup_env("LC_ALL", context.temp_allocator)
	defer if had {
		os.set_env("LC_ALL", saved)
	} else {
		os.unset_env("LC_ALL")
	}
	os.set_env("LC_ALL", "zh_TW.UTF-8")
	testing.expect_value(t, lang_resolve("auto"), Lang.Zh_TW)
	os.set_env("LC_ALL", "zh_CN.UTF-8")
	testing.expect_value(t, lang_resolve("auto"), Lang.Zh_TW)
	os.set_env("LC_ALL", "en_US.UTF-8")
	testing.expect_value(t, lang_resolve("auto"), Lang.En)
}

@(test)
test_every_ui_text_has_both_languages :: proc(t: ^testing.T) {
	both :: proc(t: ^testing.T, b: Bilingual, what: any) {
		testing.expectf(t, b.en != "" && b.zh != "", "%v is missing a language: %v", what, b)
	}
	for b, s in SETTING_NAMES do both(t, b, s)
	for b, s in SETTING_HELP do both(t, b, s)
	for b, v in VIEW_HINTS do both(t, b, v)
	for b, f in SEQ_FIELD_NAMES do both(t, b, f)

	en, zh := HELP_LINES[.En], HELP_LINES[.Zh_TW]
	testing.expect_value(t, len(en), len(zh))
	for i in 0 ..< min(len(en), len(zh)) {
		testing.expectf(t, strings.has_prefix(en[i], "# ") == strings.has_prefix(zh[i], "# "),
			"help line %d: headings do not line up (%q / %q)", i + 1, en[i], zh[i])
	}
}

// ================================================================ screen

@(test)
test_overwriting_half_a_wide_character :: proc(t: ^testing.T) {
	s: Screen
	screen_resize(&s, 8, 1)
	defer screen_destroy(&s)
	white := Color(0xffffff)

	// a border drawn over the right half of 繁 erases all of it, as a terminal does
	text(&s, 0, 0, "繁體", white)
	put(&s, 1, 0, '│', white)
	testing.expect_value(t, s.cells[0].r, ' ')
	testing.expect_value(t, s.cells[1].r, '│')
	testing.expect_value(t, s.cells[2].r, '體')

	// a narrow character over the left half drops the orphaned right half
	put(&s, 2, 0, 'x', white)
	testing.expect_value(t, s.cells[3].cont, false)
	testing.expect_value(t, s.cells[3].r, ' ')

	// a wide character whose right half lands on another one's left half
	text(&s, 4, 0, "中文", white)
	put_rune(&s, 5, 0, '字', white)
	testing.expect_value(t, s.cells[4].r, ' ')
	testing.expect_value(t, s.cells[5].r, '字')
	testing.expect_value(t, s.cells[6].cont, true)
	testing.expect_value(t, s.cells[7].r, ' ')
	testing.expect_value(t, s.cells[7].cont, false)
}
