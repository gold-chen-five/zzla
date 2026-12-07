package zzla

import "core:math"

BRAILLE_BASE :: 0x2800
// dot bits by [column][row] (row 0 = top)
BRAILLE_BITS := [2][4]u8{{0x01, 0x02, 0x04, 0x40}, {0x08, 0x10, 0x20, 0x80}}
EIGHTHS_UP := [9]rune{' ', '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'}
EIGHTHS_LEFT := [9]rune{' ', '▏', '▎', '▍', '▌', '▋', '▊', '▉', '█'}

// perceptual curve so quiet tails stay visible
@(private = "file")
shape_level :: #force_inline proc "contextless" (x: f32) -> f32 {
	return math.sqrt(clampf(x, 0, 1))
}

// Peak and RMS of the frames behind one column. A column shorter than
// `min_window` frames is extended forward, so a low note shows its envelope
// instead of whichever phase of the wave the column happens to land on.
// Extending forward (not around the column) keeps attacks where they start.
column_level :: proc(smp: ^Sample, a, b, min_window: int) -> (peak, rms: f32) {
	end := min(max(b, a + min_window), smp.frames)
	return sample_range_level(smp, a, max(end, a + 1))
}

// About one cycle of a 47 Hz tone, or less when zoomed in far enough that
// the detail matters more than a smooth outline.
envelope_window :: proc(view_frames: int) -> int {
	return min(1024, view_frames / 24)
}

// Bottom-anchored braille waveform, `rows` cells tall.
// played_x: columns left of this are drawn with `hi` (playhead sweep), -1 = none
draw_mini_wave :: proc(s: ^Screen, x, y, w, rows: int, smp: ^Sample, f0, f1: int, base, hi: Color, played_x: int = -1) {
	if smp == nil || w <= 0 || rows <= 0 || f1 <= f0 do return
	norm := 1 / max(smp.peak, 1e-4)
	dots_h := rows * 4
	window := envelope_window(f1 - f0)
	for cx in 0 ..< w {
		cells: [8]u8 // up to 8 rows
		for dc in 0 ..< 2 {
			col := cx * 2 + dc
			a := f0 + (f1 - f0) * col / (w * 2)
			b := f0 + (f1 - f0) * (col + 1) / (w * 2)
			pk, _ := column_level(smp, a, b, window)
			h := int(math.round(shape_level(pk * norm) * f32(dots_h)))
			if pk > 1e-4 && h == 0 do h = 1
			for d in 0 ..< h {
				row_from_bottom := d
				cell_row := rows - 1 - row_from_bottom / 4
				dot_row := 3 - row_from_bottom % 4
				if cell_row >= 0 && cell_row < len(cells) do cells[cell_row] |= BRAILLE_BITS[dc][dot_row]
			}
		}
		col_color := base
		if played_x >= 0 && cx <= played_x do col_color = hi
		for r in 0 ..< min(rows, 8) {
			if cells[r] != 0 do put(s, x + cx, y + r, rune(BRAILLE_BASE + int(cells[r])), col_color)
		}
	}
}

Big_Wave_Opts :: struct {
	view_f0, view_f1: int,
	sel_f0, sel_f1:   int,
	color:            Color,
	sel_bg:           Color,
	marker:           Color,
	marker_active:    int, // 0 start, 1 end, -1 none
	playheads:        []int,
	playhead_color:   Color,
	slices:           []int,
	slice_color:      Color,
	normalize:        bool,
}

// Mirrored, filled waveform using eighth blocks (1/8 cell vertical resolution).
draw_big_wave :: proc(s: ^Screen, r: Rect, smp: ^Sample, th: ^Theme, o: Big_Wave_Opts) {
	if r.w <= 0 || r.h < 2 do return
	half := r.h / 2
	cy := r.y + half // first row of the lower half
	span := max(o.view_f1 - o.view_f0, 1)
	col_frame :: proc(o: Big_Wave_Opts, x, w, span: int) -> int {
		return o.view_f0 + int(i64(span) * i64(x) / i64(max(w, 1)))
	}
	// selection background
	for x in 0 ..< r.w {
		f := col_frame(o, x, r.w, span)
		if f >= o.sel_f0 && f < o.sel_f1 {
			for yy in r.y ..< r.y + r.h do set_bg(s, r.x + x, yy, o.sel_bg)
		}
	}
	// centre line
	for x in 0 ..< r.w do put(s, r.x + x, cy - 1 + (r.h % 2), '·', th.faint)
	if smp != nil && smp.frames > 0 {
		norm: f32 = 1
		if o.normalize do norm = 1 / max(smp.peak, 1e-3)
		dim := mix(th.base, o.color, 0.55)
		window := envelope_window(span)
		for x in 0 ..< r.w {
			a := col_frame(o, x, r.w, span)
			b := col_frame(o, x + 1, r.w, span)
			if a >= smp.frames do break
			pk, rms := column_level(smp, a, b, window)
			pk = clampf(pk * norm, 0, 1)
			rms = clampf(rms * norm * 1.4, 0, pk)
			in_sel := a >= o.sel_f0 && a < o.sel_f1
			pe := int(math.round(pk * f32(half * 8)))
			re := int(math.round(rms * f32(half * 8)))
			if pk > 0.002 && pe == 0 do pe = 1
			for k in 0 ..< half {
				// k = 0 is the cell next to the centre
				fill_e := clamp(pe - k * 8, 0, 8)
				if fill_e == 0 do break
				in_rms := k * 8 + 4 < re
				grad := f32(k) / f32(max(half - 1, 1))
				col := in_rms ? mix(o.color, mix(o.color, th.fg, 0.35), grad) : dim
				if !in_sel do col = mix(th.base, col, 0.45)
				// upper half: bottom-anchored blocks
				uy := cy - 1 - k
				put(s, r.x + x, uy, EIGHTHS_UP[fill_e], col)
				// lower half: top-anchored = inverted lower block
				ly := cy + k + (r.h % 2)
				if fill_e == 8 {
					put(s, r.x + x, ly, '█', col)
				} else {
					c := get_cell(s, r.x + x, ly)
					bgc := c != nil && c.bg != COLOR_KEEP && c.bg != COLOR_DEFAULT ? c.bg : th.base
					put(s, r.x + x, ly, EIGHTHS_UP[8 - fill_e], bgc, col)
				}
			}
		}
	}
	// slice markers
	for f in o.slices {
		if f < o.view_f0 || f >= o.view_f1 do continue
		x := r.x + int(i64(f - o.view_f0) * i64(r.w) / i64(span))
		for yy in r.y ..< r.y + r.h do put(s, x, yy, '┊', o.slice_color)
	}
	// start / end markers
	marks := [2]int{o.sel_f0, o.sel_f1}
	for m, i in marks {
		if m < o.view_f0 || m > o.view_f1 do continue
		x := r.x + int(i64(m - o.view_f0) * i64(r.w) / i64(span))
		if i == 1 do x -= 1
		x = clamp(x, r.x, r.x + r.w - 1)
		col := o.marker_active == i ? o.marker : mix(th.base, o.marker, 0.55)
		ch := i == 0 ? '▏' : '▕'
		for yy in r.y ..< r.y + r.h do put(s, x, yy, ch, col)
		put(s, x, r.y, i == 0 ? '┏' : '┓', col)
		put(s, x, r.y + r.h - 1, i == 0 ? '┗' : '┛', col)
	}
	for f in o.playheads {
		if f < o.view_f0 || f >= o.view_f1 do continue
		x := r.x + int(i64(f - o.view_f0) * i64(r.w) / i64(span))
		for yy in r.y ..< r.y + r.h {
			c := get_cell(s, x, yy)
			if c != nil && c.r != ' ' && c.r != '·' {
				c.fg = o.playhead_color
			} else {
				put(s, x, yy, '│', o.playhead_color)
			}
		}
	}
}

// Horizontal level meter: dB scale -48..0, green -> yellow -> red.
draw_meter_h :: proc(s: ^Screen, x, y, w: int, level, hold: f32, th: ^Theme) {
	if w <= 0 do return
	to_pos :: proc(v: f32, w: int) -> f32 {
		db := lin_to_db(v)
		return clampf((db + 48) / 48, 0, 1) * f32(w)
	}
	pos := to_pos(level, w)
	for i in 0 ..< w {
		t := f32(i) / f32(max(w - 1, 1))
		col := t < 0.7 ? mix(th.ok, th.warn, t / 0.7) : mix(th.warn, th.rec, (t - 0.7) / 0.3)
		fillv := clampf(pos - f32(i), 0, 1)
		e := int(fillv * 8 + 0.5)
		if e > 0 {
			put(s, x + i, y, EIGHTHS_LEFT[e], col)
		} else {
			put(s, x + i, y, '·', th.border)
		}
	}
	hp := int(to_pos(hold, w))
	if hold > 1e-4 && hp < w {
		t := f32(hp) / f32(max(w - 1, 1))
		put(s, x + hp, y, '▕', t < 0.85 ? th.fg : th.rec)
	}
}

// Braille line plot of samples (values -1..1).
draw_scope :: proc(s: ^Screen, r: Rect, samples: []f32, color, faint: Color, gain: f32 = 1) {
	if r.w <= 0 || r.h <= 0 || len(samples) == 0 do return
	dw := r.w * 2
	dh := r.h * 4
	cells := make([]u8, r.w * r.h, context.temp_allocator)
	prev_y := -1
	for dx in 0 ..< dw {
		i0 := len(samples) * dx / dw
		i1 := max(len(samples) * (dx + 1) / dw, i0 + 1)
		lo, hi: f32 = 1, -1
		for i in i0 ..< min(i1, len(samples)) {
			v := clampf(samples[i] * gain, -1, 1)
			lo = min(lo, v)
			hi = max(hi, v)
		}
		ya := int((1 - (hi + 1) * 0.5) * f32(dh - 1) + 0.5)
		yb := int((1 - (lo + 1) * 0.5) * f32(dh - 1) + 0.5)
		if prev_y >= 0 {
			ya = min(ya, prev_y)
			yb = max(yb, prev_y)
			// keep the joining stroke thin
			if ya < prev_y && yb > prev_y {
				ya = min(ya, prev_y)
			}
		}
		prev_y = (ya + yb) / 2
		for yy in ya ..= yb {
			cx := dx / 2
			cy := yy / 4
			if cx < r.w && cy < r.h && cy >= 0 do cells[cy * r.w + cx] |= BRAILLE_BITS[dx % 2][yy % 4]
		}
	}
	for cy in 0 ..< r.h {
		for cx in 0 ..< r.w {
			b := cells[cy * r.w + cx]
			if b != 0 do put(s, r.x + cx, r.y + cy, rune(BRAILLE_BASE + int(b)), color)
		}
	}
}

// Vertical bars with 1/8 resolution; values 0..1.
draw_bars :: proc(s: ^Screen, r: Rect, values: []f32, lo_col, hi_col: Color) {
	if r.w <= 0 || r.h <= 0 do return
	for x in 0 ..< r.w {
		vi := len(values) * x / r.w
		if vi >= len(values) do break
		v := clampf(values[vi], 0, 1)
		e := int(v * f32(r.h * 8) + 0.5)
		for k in 0 ..< r.h {
			f := clamp(e - k * 8, 0, 8)
			if f == 0 do break
			t := f32(k) / f32(max(r.h - 1, 1))
			put(s, r.x + x, r.y + r.h - 1 - k, EIGHTHS_UP[f], mix(lo_col, hi_col, t))
		}
	}
}

// ---------------------------------------------------------------- spectrum

fft_inplace :: proc(re, im: []f32) {
	n := len(re)
	j := 0
	for i in 1 ..< n {
		bit := n >> 1
		for j & bit != 0 {
			j ~= bit
			bit >>= 1
		}
		j ~= bit
		if i < j {
			re[i], re[j] = re[j], re[i]
			im[i], im[j] = im[j], im[i]
		}
	}
	for size := 2; size <= n; size <<= 1 {
		ang := -2 * math.PI / f64(size)
		wr := f32(math.cos(ang))
		wi := f32(math.sin(ang))
		for start := 0; start < n; start += size {
			cr: f32 = 1
			ci: f32 = 0
			for k in 0 ..< size / 2 {
				a := start + k
				b := a + size / 2
				tr := re[b] * cr - im[b] * ci
				ti := re[b] * ci + im[b] * cr
				re[b] = re[a] - tr
				im[b] = im[a] - ti
				re[a] += tr
				im[a] += ti
				ncr := cr * wr - ci * wi
				ci = cr * wi + ci * wr
				cr = ncr
			}
		}
	}
}

// log-spaced band levels (0..1) from the latest audio
spectrum_bands :: proc(samples: []f32, bands: []f32) {
	N :: 1024
	re: [N]f32
	im: [N]f32
	n := min(len(samples), N)
	for i in 0 ..< n {
		w := 0.5 - 0.5 * math.cos(2 * math.PI * f32(i) / f32(N - 1))
		re[i] = samples[len(samples) - n + i] * w
	}
	fft_inplace(re[:], im[:])
	nb := len(bands)
	lo_hz: f32 = 40
	hi_hz: f32 = 16000
	for b in 0 ..< nb {
		f0 := lo_hz * math.pow(hi_hz / lo_hz, f32(b) / f32(nb))
		f1 := lo_hz * math.pow(hi_hz / lo_hz, f32(b + 1) / f32(nb))
		k0 := int(f0 * N / SAMPLE_RATE)
		k1 := max(int(f1 * N / SAMPLE_RATE), k0 + 1)
		m: f32 = 0
		for k in k0 ..< min(k1, N / 2) do m = max(m, re[k] * re[k] + im[k] * im[k])
		db := 10 * math.log10(m + 1e-12) - 20 * math.log10(f32(N) / 4)
		bands[b] = clampf((db + 60) / 60, 0, 1)
	}
}
