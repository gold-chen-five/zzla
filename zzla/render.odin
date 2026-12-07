package zzla

import "core:strconv"
import "core:unicode/utf8"

// ---------------------------------------------------------------- colours

Color :: distinct u32 // 0x00RRGGBB
COLOR_DEFAULT :: Color(0xFF00_0000) // terminal default
COLOR_KEEP :: Color(0xFE00_0000)    // leave the existing background

rgb :: #force_inline proc "contextless" (r, g, b: u8) -> Color {
	return Color(u32(r) << 16 | u32(g) << 8 | u32(b))
}

hex :: #force_inline proc "contextless" (v: u32) -> Color {
	return Color(v & 0xFFFFFF)
}

color_from_rgb :: proc "contextless" (c: RGB) -> Color {
	return rgb(c.r, c.g, c.b)
}

color_parts :: #force_inline proc "contextless" (c: Color) -> (r, g, b: f32) {
	return f32((u32(c) >> 16) & 255), f32((u32(c) >> 8) & 255), f32(u32(c) & 255)
}

mix :: proc "contextless" (a, b: Color, t: f32) -> Color {
	if a >= COLOR_KEEP || b >= COLOR_KEEP do return t < 0.5 ? a : b
	tt := clampf(t, 0, 1)
	ar, ag, ab := color_parts(a)
	br, bg, bb := color_parts(b)
	return rgb(u8(ar + (br - ar) * tt + 0.5), u8(ag + (bg - ag) * tt + 0.5), u8(ab + (bb - ab) * tt + 0.5))
}

luma :: proc "contextless" (c: Color) -> f32 {
	r, g, b := color_parts(c)
	return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
}

// ---------------------------------------------------------------- screen buffer

Attr :: enum u8 { Bold, Dim, Italic, Underline }
Attrs :: bit_set[Attr; u8]

Cell :: struct {
	r:    rune,
	fg:   Color,
	bg:   Color,
	attr: Attrs,
	cont: bool, // right half of a wide character
}

Rect :: struct {
	x, y, w, h: int,
}

Screen :: struct {
	w, h:        int,
	cells:       []Cell,
	prev:        []Cell,
	full:        bool,
	out:         [dynamic]u8,
	clip:        Rect,
	bytes_last:  int,
	base_bg:     Color,
}

screen_resize :: proc(s: ^Screen, w, h: int) {
	if s.w == w && s.h == h && s.cells != nil do return
	delete(s.cells)
	delete(s.prev)
	s.w = max(w, 1)
	s.h = max(h, 1)
	s.cells = make([]Cell, s.w * s.h)
	s.prev = make([]Cell, s.w * s.h)
	s.full = true
	s.clip = Rect{0, 0, s.w, s.h}
}

// forces the next flush to repaint everything (theme change, terminal garbage)
screen_invalidate :: proc(s: ^Screen) {
	s.full = true
}

screen_destroy :: proc(s: ^Screen) {
	delete(s.cells)
	delete(s.prev)
	delete(s.out)
}

screen_clear :: proc(s: ^Screen, fg, bg: Color) {
	s.base_bg = bg
	for &c in s.cells do c = Cell{' ', fg, bg, {}, false}
	s.clip = Rect{0, 0, s.w, s.h}
}

set_clip :: proc(s: ^Screen, r: Rect) {
	x0 := max(r.x, 0)
	y0 := max(r.y, 0)
	x1 := min(r.x + r.w, s.w)
	y1 := min(r.y + r.h, s.h)
	s.clip = Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

reset_clip :: proc(s: ^Screen) {
	s.clip = Rect{0, 0, s.w, s.h}
}

in_clip :: #force_inline proc "contextless" (s: ^Screen, x, y: int) -> bool {
	return x >= s.clip.x && y >= s.clip.y && x < s.clip.x + s.clip.w && y < s.clip.y + s.clip.h
}

rune_width :: proc "contextless" (r: rune) -> int {
	if r < 0x1100 do return 1
	switch r {
	case 0x1100 ..= 0x115F, 0x2E80 ..= 0x303E, 0x3041 ..= 0x33FF, 0x3400 ..= 0x4DBF, 0x4E00 ..= 0x9FFF,
	     0xA000 ..= 0xA4CF, 0xAC00 ..= 0xD7A3, 0xF900 ..= 0xFAFF, 0xFE30 ..= 0xFE4F, 0xFF00 ..= 0xFF60,
	     0xFFE0 ..= 0xFFE6, 0x1F300 ..= 0x1F64F, 0x1F900 ..= 0x1F9FF, 0x20000 ..= 0x3FFFD:
		return 2
	}
	return 1
}

text_width :: proc(s: string) -> int {
	w := 0
	for r in s do w += rune_width(r)
	return w
}

put :: proc(s: ^Screen, x, y: int, r: rune, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) {
	if !in_clip(s, x, y) do return
	split_wide(s, x, y)
	c := &s.cells[y * s.w + x]
	c.r = r
	if fg != COLOR_KEEP do c.fg = fg
	if bg != COLOR_KEEP do c.bg = bg
	c.attr = attr
	c.cont = false
}

set_bg :: proc(s: ^Screen, x, y: int, bg: Color) {
	if !in_clip(s, x, y) do return
	s.cells[y * s.w + x].bg = bg
}

get_cell :: proc(s: ^Screen, x, y: int) -> ^Cell {
	if x < 0 || y < 0 || x >= s.w || y >= s.h do return nil
	return &s.cells[y * s.w + x]
}

// overwriting either half of a wide character erases all of it in the terminal
@(private = "file")
split_wide :: proc(s: ^Screen, x, y: int) {
	i := y * s.w + x
	if s.cells[i].cont {
		if x > 0 {
			s.cells[i - 1].r = ' '
		}
	} else if x + 1 < s.w && s.cells[i + 1].cont {
		s.cells[i + 1].r = ' '
		s.cells[i + 1].cont = false
	}
}

// draws one rune (handles double-width), returns its width
put_rune :: proc(s: ^Screen, x, y: int, r: rune, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) -> int {
	w := rune_width(r)
	if w == 2 {
		if in_clip(s, x, y) && in_clip(s, x + 1, y) {
			split_wide(s, x + 1, y)
			put(s, x, y, r, fg, bg, attr)
			c := &s.cells[y * s.w + x + 1]
			c.r = 0
			c.cont = true
			if bg != COLOR_KEEP do c.bg = bg
		}
		return 2
	}
	put(s, x, y, r, fg, bg, attr)
	return 1
}

// draws text, returns the x after the last column written
text :: proc(s: ^Screen, x, y: int, str: string, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) -> int {
	cx := x
	for r in str do cx += put_rune(s, cx, y, r, fg, bg, attr)
	return cx
}

// text clipped to max_w columns (with an ellipsis)
text_max :: proc(s: ^Screen, x, y: int, str: string, max_w: int, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) -> int {
	if max_w <= 0 do return x
	if text_width(str) <= max_w do return text(s, x, y, str, fg, bg, attr)
	cx := x
	for r in str {
		if cx + rune_width(r) > x + max_w - 1 do break
		cx += put_rune(s, cx, y, r, fg, bg, attr)
	}
	return cx + put_rune(s, cx, y, '…', fg, bg, attr)
}

text_right :: proc(s: ^Screen, x_end, y: int, str: string, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) -> int {
	x := x_end - text_width(str)
	text(s, x, y, str, fg, bg, attr)
	return x
}

// right-aligned text, skipped if it would start before x_min
text_right_fit :: proc(s: ^Screen, x_min, x_end, y: int, str: string, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) -> int {
	x := x_end - text_width(str)
	if x < x_min {
		return x_end
	}
	text(s, x, y, str, fg, bg, attr)
	return x
}

text_center :: proc(s: ^Screen, r: Rect, y: int, str: string, fg: Color, bg: Color = COLOR_KEEP, attr: Attrs = {}) {
	x := r.x + (r.w - text_width(str)) / 2
	text(s, x, y, str, fg, bg, attr)
}

fill :: proc(s: ^Screen, r: Rect, ch: rune, fg, bg: Color) {
	for y in r.y ..< r.y + r.h {
		for x in r.x ..< r.x + r.w do put(s, x, y, ch, fg, bg)
	}
}

fill_bg :: proc(s: ^Screen, r: Rect, bg: Color) {
	for y in r.y ..< r.y + r.h {
		for x in r.x ..< r.x + r.w do set_bg(s, x, y, bg)
	}
}

hline :: proc(s: ^Screen, x, y, w: int, fg: Color, ch: rune = '─') {
	for i in 0 ..< w do put(s, x + i, y, ch, fg)
}

vline :: proc(s: ^Screen, x, y, h: int, fg: Color, ch: rune = '│') {
	for i in 0 ..< h do put(s, x, y + i, ch, fg)
}

Box_Style :: enum { Rounded, Square, Heavy, Double }

box :: proc(s: ^Screen, r: Rect, fg: Color, bg: Color = COLOR_KEEP, style := Box_Style.Rounded) {
	if r.w < 2 || r.h < 2 do return
	tl, tr, bl, br, h, v: rune
	switch style {
	case .Rounded: tl, tr, bl, br, h, v = '╭', '╮', '╰', '╯', '─', '│'
	case .Square: tl, tr, bl, br, h, v = '┌', '┐', '└', '┘', '─', '│'
	case .Heavy: tl, tr, bl, br, h, v = '┏', '┓', '┗', '┛', '━', '┃'
	case .Double: tl, tr, bl, br, h, v = '╔', '╗', '╚', '╝', '═', '║'
	}
	x1 := r.x + r.w - 1
	y1 := r.y + r.h - 1
	put(s, r.x, r.y, tl, fg, bg)
	put(s, x1, r.y, tr, fg, bg)
	put(s, r.x, y1, bl, fg, bg)
	put(s, x1, y1, br, fg, bg)
	for x in r.x + 1 ..< x1 {
		put(s, x, r.y, h, fg, bg)
		put(s, x, y1, h, fg, bg)
	}
	for y in r.y + 1 ..< y1 {
		put(s, r.x, y, v, fg, bg)
		put(s, x1, y, v, fg, bg)
	}
}

inset :: proc(r: Rect, dx, dy: int) -> Rect {
	return Rect{r.x + dx, r.y + dy, max(r.w - 2 * dx, 0), max(r.h - 2 * dy, 0)}
}

// ---------------------------------------------------------------- output

@(private = "file")
put_num :: proc(out: ^[dynamic]u8, v: int) {
	buf: [16]u8
	append(out, ..transmute([]u8)strconv.write_int(buf[:], i64(v), 10))
}

@(private = "file")
put_str :: proc(out: ^[dynamic]u8, s: string) {
	append(out, ..transmute([]u8)s)
}

@(private = "file")
sgr_color :: proc(out: ^[dynamic]u8, c: Color, is_bg: bool) {
	if c >= COLOR_KEEP {
		put_str(out, is_bg ? "49" : "39")
		return
	}
	put_str(out, is_bg ? "48;2;" : "38;2;")
	put_num(out, int((u32(c) >> 16) & 255))
	append(out, ';')
	put_num(out, int((u32(c) >> 8) & 255))
	append(out, ';')
	put_num(out, int(u32(c) & 255))
}

// Builds the escape sequences for every changed cell.  Returns the bytes.
screen_flush :: proc(s: ^Screen) -> []u8 {
	out := &s.out
	clear(out)
	put_str(out, "\x1b[?2026h")
	if s.full do put_str(out, "\x1b[0m")
	cur_x, cur_y := -1, -1
	cur_fg := Color(0xFD00_0000)
	cur_bg := Color(0xFD00_0000)
	cur_attr := Attrs{}
	have_style := false
	for y in 0 ..< s.h {
		for x in 0 ..< s.w {
			i := y * s.w + x
			c := s.cells[i]
			if c.cont do continue
			if !s.full {
				p := s.prev[i]
				if p == c {
					// a wide char to our right may still need repainting; equal cells skip
					continue
				}
			}
			w := rune_width(c.r)
			r := c.r
			if r == 0 do r = ' '
			if w == 2 && x == s.w - 1 {
				r = ' '
				w = 1
			}
			if cur_x != x || cur_y != y {
				put_str(out, "\x1b[")
				put_num(out, y + 1)
				append(out, ';')
				put_num(out, x + 1)
				append(out, 'H')
			}
			if !have_style || c.attr != cur_attr || c.fg != cur_fg || c.bg != cur_bg {
				put_str(out, "\x1b[")
				if !have_style || c.attr != cur_attr {
					put_str(out, "0;")
					if .Bold in c.attr do put_str(out, "1;")
					if .Dim in c.attr do put_str(out, "2;")
					if .Italic in c.attr do put_str(out, "3;")
					if .Underline in c.attr do put_str(out, "4;")
					sgr_color(out, c.fg, false)
					append(out, ';')
					sgr_color(out, c.bg, true)
				} else {
					first := true
					if c.fg != cur_fg {
						sgr_color(out, c.fg, false)
						first = false
					}
					if c.bg != cur_bg {
						if !first do append(out, ';')
						sgr_color(out, c.bg, true)
					}
				}
				append(out, 'm')
				cur_fg = c.fg
				cur_bg = c.bg
				cur_attr = c.attr
				have_style = true
			}
			buf, n := utf8.encode_rune(r)
			append(out, ..buf[:n])
			cur_x = x + w
			cur_y = y
		}
	}
	put_str(out, "\x1b[?2026l")
	copy(s.prev, s.cells)
	s.full = false
	s.bytes_last = len(out)
	return out[:]
}
