package zzla

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

Note :: struct {
	tick: i32,
	pad:  i16,
	vel:  u8,
}

Pattern :: struct {
	bpm:   f32,
	swing: f32, // 50..75 (%)
	bars:  int, // 1, 2, 4, 8
	grid:  int, // cells per bar for text output (16 default)
	notes: [dynamic]Note,
}

MAX_PATTERNS :: 16
VALID_BARS := [4]int{1, 2, 4, 8}
VALID_GRIDS := [6]int{4, 8, 12, 16, 24, 32}

VEL_SOFT :: 70
VEL_NORMAL :: 100
VEL_ACCENT :: 127

pattern_make :: proc(bpm: f32 = 90, bars := 2) -> Pattern {
	return Pattern{bpm = bpm, swing = 50, bars = bars, grid = 16}
}

pattern_clone :: proc(p: ^Pattern) -> Pattern {
	q := p^
	q.notes = make([dynamic]Note, len(p.notes), max(len(p.notes), 8))
	copy(q.notes[:], p.notes[:])
	return q
}

pattern_destroy :: proc(p: ^Pattern) {
	delete(p.notes)
	p.notes = nil
}

pattern_length :: proc(p: ^Pattern) -> int {
	return p.bars * TICKS_PER_BAR
}

pattern_sort :: proc(p: ^Pattern) {
	slice.sort_by(p.notes[:], proc(a, b: Note) -> bool {
		if a.tick != b.tick do return a.tick < b.tick
		return a.pad < b.pad
	})
	// dedupe same pad + tick (keep the louder)
	if len(p.notes) < 2 do return
	w := 0
	for i in 0 ..< len(p.notes) {
		n := p.notes[i]
		if w > 0 && p.notes[w - 1].tick == n.tick && p.notes[w - 1].pad == n.pad {
			p.notes[w - 1].vel = max(p.notes[w - 1].vel, n.vel)
			continue
		}
		p.notes[w] = n
		w += 1
	}
	resize(&p.notes, w)
}

pattern_add :: proc(p: ^Pattern, tick: int, pad: int, vel: int) {
	L := pattern_length(p)
	t := ((tick % L) + L) % L
	append(&p.notes, Note{i32(t), i16(pad), u8(clamp(vel, 1, 127))})
	pattern_sort(p)
}

// removes notes of a pad whose tick is within [t0, t1)
pattern_remove_range :: proc(p: ^Pattern, pad: int, t0, t1: int) -> int {
	w := 0
	removed := 0
	for n in p.notes {
		if int(n.pad) == pad && int(n.tick) >= t0 && int(n.tick) < t1 {
			removed += 1
			continue
		}
		p.notes[w] = n
		w += 1
	}
	resize(&p.notes, w)
	return removed
}

pattern_find :: proc(p: ^Pattern, pad: int, t0, t1: int) -> int {
	for n, i in p.notes do if int(n.pad) == pad && int(n.tick) >= t0 && int(n.tick) < t1 do return i
	return -1
}

pattern_set_bars :: proc(p: ^Pattern, bars: int) {
	old := pattern_length(p)
	p.bars = bars
	L := pattern_length(p)
	if L < old {
		w := 0
		for n in p.notes {
			if int(n.tick) < L {
				p.notes[w] = n
				w += 1
			}
		}
		resize(&p.notes, w)
	} else if L > old && old > 0 {
		// repeat existing content to fill the new length
		n0 := len(p.notes)
		for rep := old; rep < L; rep += old {
			for i in 0 ..< n0 {
				n := p.notes[i]
				if int(n.tick) + rep < L do append(&p.notes, Note{n.tick + i32(rep), n.pad, n.vel})
			}
		}
		pattern_sort(p)
	}
}

// ---------------------------------------------------------------- quantize / swing

Quantize :: enum u8 { Off, Q8, Q16, Q16T, Q32 }

quantize_ticks :: proc(q: Quantize) -> int {
	switch q {
	case .Off: return 1
	case .Q8: return PPQN / 2
	case .Q16: return PPQN / 4
	case .Q16T: return PPQN / 6
	case .Q32: return PPQN / 8
	}
	return 1
}

quantize_name :: proc(q: Quantize) -> string {
	switch q {
	case .Off: return "off"
	case .Q8: return "1/8"
	case .Q16: return "1/16"
	case .Q16T: return "1/16T"
	case .Q32: return "1/32"
	}
	return "?"
}

quantize_parse :: proc(s: string) -> (Quantize, bool) {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "off", "none", "0": return .Off, true
	case "1/8", "8": return .Q8, true
	case "1/16", "16": return .Q16, true
	case "1/16t", "16t": return .Q16T, true
	case "1/32", "32": return .Q32, true
	}
	return .Off, false
}

// swing delays the off-beat 16ths: at 50% straight, at 66.7% triplet feel
swing_tick :: #force_inline proc "contextless" (tick: i32, swing: f32) -> f64 {
	if swing <= 50.01 do return f64(tick)
	if tick % 48 == 24 do return f64(tick) + f64(swing / 100 * 48 - 24)
	return f64(tick)
}

// ---------------------------------------------------------------- text format

vel_symbol :: proc(vel: u8) -> (u8, bool) {
	switch vel {
	case VEL_SOFT: return 'o', true
	case VEL_NORMAL: return 'x', true
	case VEL_ACCENT: return 'X', true
	}
	return 0, false
}

pattern_parse :: proc(text: string, diags: ^[dynamic]Diag) -> (p: Pattern, ok: bool) {
	p = pattern_make()
	ok = true
	err :: proc(diags: ^[dynamic]Diag, line: int, msg: string, ok: ^bool) {
		append(diags, Diag{line, msg, false})
		ok^ = false
	}
	lines := strings.split_lines(text, context.temp_allocator)
	// pass 1: header
	for raw, li in lines {
		line := strip_comment(raw)
		if line == "" do continue
		f := strings.fields(line, context.temp_allocator)
		key := strings.to_lower(f[0], context.temp_allocator)
		switch key {
		case "bpm", "swing", "bars", "grid":
			if len(f) != 2 {
				err(diags, li + 1, fmt.tprintf("'%s' needs exactly one value", key), &ok)
				continue
			}
			v, vok := strconv.parse_f32(strings.trim_suffix(f[1], "%"))
			if !vok {
				err(diags, li + 1, fmt.tprintf("%s: '%s' is not a number", key, f[1]), &ok)
				continue
			}
			switch key {
			case "bpm":
				if v < 40 || v > 240 do err(diags, li + 1, "bpm: expected 40..240", &ok)
				p.bpm = clampf(v, 40, 240)
			case "swing":
				if v < 50 || v > 75 do err(diags, li + 1, "swing: expected 50..75", &ok)
				p.swing = clampf(v, 50, 75)
			case "bars":
				b := int(v)
				if !slice.contains(VALID_BARS[:], b) {
					err(diags, li + 1, "bars: expected 1, 2, 4 or 8", &ok)
					continue
				}
				p.bars = b
			case "grid":
				g := int(v)
				if !slice.contains(VALID_GRIDS[:], g) {
					err(diags, li + 1, "grid: expected 4, 8, 12, 16, 24 or 32", &ok)
					continue
				}
				p.grid = g
			}
		}
	}
	cell := TICKS_PER_BAR / p.grid
	expect := p.bars * p.grid
	// pass 2: rows and @ notes
	for raw, li in lines {
		line := strip_comment(raw)
		if line == "" do continue
		f := strings.fields(line, context.temp_allocator)
		key := strings.to_lower(f[0], context.temp_allocator)
		switch key {
		case "bpm", "swing", "bars", "grid":
			continue
		case "@":
			// @ A05 tick 742 vel 90
			if len(f) < 4 {
				err(diags, li + 1, "expected '@ <pad> tick <n> [vel <1-127>]'", &ok)
				continue
			}
			pad, pok := parse_pad_id(f[1])
			if !pok {
				err(diags, li + 1, fmt.tprintf("bad pad id '%s'", f[1]), &ok)
				continue
			}
			tick := -1
			vel := VEL_NORMAL
			for i := 2; i + 1 < len(f); i += 2 {
				v, vok := strconv.parse_int(f[i + 1])
				if !vok {
					err(diags, li + 1, fmt.tprintf("'%s' is not a whole number", f[i + 1]), &ok)
					break
				}
				switch f[i] {
				case "tick": tick = v
				case "vel": vel = v
				case: err(diags, li + 1, fmt.tprintf("unknown word '%s' (expected tick, vel)", f[i]), &ok)
				}
			}
			if tick < 0 || tick >= pattern_length(&p) {
				err(diags, li + 1, fmt.tprintf("tick must be 0..%d for %d bars", pattern_length(&p) - 1, p.bars), &ok)
				continue
			}
			if vel < 1 || vel > 127 {
				err(diags, li + 1, "vel must be 1..127", &ok)
				continue
			}
			append(&p.notes, Note{i32(tick), i16(pad), u8(vel)})
		case:
			pad, pok := parse_pad_id(f[0])
			if !pok {
				err(diags, li + 1, fmt.tprintf("unknown line start '%s' (expected bpm, swing, bars, grid, a pad id like A01, or @)", f[0]), &ok)
				continue
			}
			body := strings.trim_space(line[len(f[0]):])
			cells := make([dynamic]u8, context.temp_allocator)
			for c in transmute([]u8)body {
				switch c {
				case ' ', '\t', '|': continue
				case '.', '-', 'o', 'x', 'X': append(&cells, c)
				case:
					err(diags, li + 1, fmt.tprintf("unknown cell '%c' (use . o x X)", c), &ok)
				}
			}
			if len(cells) != expect {
				err(diags, li + 1, fmt.tprintf("row %s has %d cells, expected %d (bars %d × grid %d)", f[0], len(cells), expect, p.bars, p.grid), &ok)
				continue
			}
			for c, i in cells {
				vel := 0
				switch c {
				case 'o': vel = VEL_SOFT
				case 'x': vel = VEL_NORMAL
				case 'X': vel = VEL_ACCENT
				}
				if vel > 0 do append(&p.notes, Note{i32(i * cell), i16(pad), u8(vel)})
			}
		}
	}
	pattern_sort(&p)
	return
}

@(private = "file")
strip_comment :: proc(raw: string) -> string {
	line := raw
	if i := strings.index_byte(line, ';'); i >= 0 do line = line[:i]
	t := strings.trim_space(line)
	if strings.has_prefix(t, "#") do return ""
	return t
}

pattern_write :: proc(p: ^Pattern, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "bpm   %v\n", fmt_num(p.bpm))
	fmt.sbprintf(&b, "swing %v\n", fmt_num(p.swing))
	fmt.sbprintf(&b, "bars  %d\n", p.bars)
	fmt.sbprintf(&b, "grid  %d\n", p.grid)
	cell := TICKS_PER_BAR / p.grid
	cells := p.bars * p.grid
	group := max(p.grid / 4, 1)

	// which notes go into the grid?
	on_grid :: proc(n: Note, cell: int) -> bool {
		_, sym := vel_symbol(n.vel)
		return int(n.tick) % cell == 0 && sym
	}
	pads_used: [NUM_PADS]bool
	for n in p.notes do if on_grid(n, cell) do pads_used[n.pad] = true
	any_rows := false
	row := make([]u8, cells, context.temp_allocator)
	for pad in 0 ..< NUM_PADS {
		if !pads_used[pad] do continue
		if !any_rows {
			strings.write_byte(&b, '\n')
			any_rows = true
		}
		for &c in row do c = '.'
		for n in p.notes {
			if int(n.pad) == pad && on_grid(n, cell) {
				sym, _ := vel_symbol(n.vel)
				row[int(n.tick) / cell] = sym
			}
		}
		buf: [3]u8
		strings.write_string(&b, pad_id_buf(buf[:], pad))
		strings.write_string(&b, " |")
		for c, i in row {
			if i % group == 0 do strings.write_byte(&b, ' ')
			strings.write_byte(&b, c)
			if i % p.grid == p.grid - 1 do strings.write_string(&b, " |")
		}
		strings.write_byte(&b, '\n')
	}
	off := false
	for n in p.notes {
		if on_grid(n, cell) do continue
		if !off {
			strings.write_string(&b, "\n; notes off the grid (tick from 0, 96 per beat)\n")
			off = true
		}
		buf: [3]u8
		fmt.sbprintf(&b, "@ %s tick %d vel %d\n", pad_id_buf(buf[:], int(n.pad)), n.tick, n.vel)
	}
	return strings.to_string(b)
}

// prints 88 rather than 88.000
fmt_num :: proc(v: f32) -> string {
	if v == f32(int(v)) do return fmt.tprintf("%d", int(v))
	return fmt.tprintf("%.2f", v)
}
