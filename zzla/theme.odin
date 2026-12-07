package zzla

import "core:fmt"
import "core:strconv"
import "core:strings"

Theme :: struct {
	name:      string,
	bg:        Color, // what to paint the background with (COLOR_DEFAULT keeps terminal transparency)
	base:      Color, // the real background colour, for blending
	fg:        Color,
	dim:       Color,
	faint:     Color,
	panel:     Color,
	panel2:    Color,
	border:    Color,
	border_hi: Color,
	accent:    Color,
	accent2:   Color,
	ok:        Color,
	warn:      Color,
	rec:       Color,
	cat:       [Role]Color,
	light:     bool,
}

THEME_NAMES := [?]string{"auto", "tape", "night", "paper"}

@(private = "file")
theme_finish :: proc(t: ^Theme) {
	t.light = luma(t.base) > 0.5
	t.panel = mix(t.base, t.fg, t.light ? 0.05 : 0.045)
	t.panel2 = mix(t.base, t.fg, t.light ? 0.1 : 0.09)
	t.border = mix(t.base, t.fg, 0.2)
	t.border_hi = mix(t.base, t.fg, 0.42)
	t.dim = mix(t.base, t.fg, 0.58)
	t.faint = mix(t.base, t.fg, 0.33)
	t.cat[.None] = t.dim
}

theme_builtin :: proc(name: string) -> Theme {
	t: Theme
	switch name {
	case "night":
		t = Theme{name = "night", base = hex(0x0e121c), fg = hex(0xcdd6f4), accent = hex(0x7aa2f7), accent2 = hex(0x7dcfff),
			ok = hex(0x9ece6a), warn = hex(0xe0af68), rec = hex(0xf7768e)}
		t.cat = {.None = 0, .Kick = hex(0xf7768e), .Snare = hex(0xe0af68), .Hat = hex(0x7dcfff), .Clap = hex(0xbb9af7),
			.Low = hex(0x7aa2f7), .Perc = hex(0x9ece6a), .Fx = hex(0x8a93b8)}
	case "paper":
		t = Theme{name = "paper", base = hex(0xf3eee4), fg = hex(0x2b2620), accent = hex(0xc2552d), accent2 = hex(0x2a7a7a),
			ok = hex(0x4f7f2a), warn = hex(0xb7791f), rec = hex(0xc0392b)}
		t.cat = {.None = 0, .Kick = hex(0xb83a2e), .Snare = hex(0xb7791f), .Hat = hex(0x2a7a7a), .Clap = hex(0x9b3d7a),
			.Low = hex(0x2f5fa8), .Perc = hex(0x4f7f2a), .Fx = hex(0x7d7266)}
	case:
		t = Theme{name = "tape", base = hex(0x1a1512), fg = hex(0xeadcc6), accent = hex(0xf0a04b), accent2 = hex(0x7fc4b4),
			ok = hex(0x9cbf6a), warn = hex(0xe8b44f), rec = hex(0xe5484d)}
		t.cat = {.None = 0, .Kick = hex(0xe36a48), .Snare = hex(0xe8b44f), .Hat = hex(0x7fc4b4), .Clap = hex(0xd77fa1),
			.Low = hex(0x7d98d8), .Perc = hex(0x9cbf6a), .Fx = hex(0xa8957f)}
	}
	t.bg = t.base
	theme_finish(&t)
	return t
}

// Derives a theme from the colours the terminal reported (follows Omarchy themes).
theme_from_terminal :: proc(term: ^Term) -> (Theme, bool) {
	if !term.has_bg || !term.has_fg do return {}, false
	need := [?]int{1, 2, 3, 4, 5, 6}
	for i in need do if !term.pal_ok[i] do return {}, false
	p :: proc(term: ^Term, i: int) -> Color {
		return color_from_rgb(term.palette[i])
	}
	t: Theme
	t.name = "auto"
	t.base = color_from_rgb(term.bg)
	t.bg = COLOR_DEFAULT
	t.fg = color_from_rgb(term.fg)
	// pick the warmer of yellow / bright yellow with enough contrast as the accent
	y := p(term, 3)
	if term.pal_ok[11] && abs(luma(p(term, 11)) - luma(t.base)) > abs(luma(y) - luma(t.base)) do y = p(term, 11)
	t.accent = y
	t.accent2 = p(term, 6)
	t.ok = p(term, 2)
	t.warn = p(term, 3)
	t.rec = p(term, 1)
	t.cat = {
		.None = 0, .Kick = p(term, 1), .Snare = p(term, 3), .Hat = p(term, 6), .Clap = p(term, 5),
		.Low = p(term, 4), .Perc = p(term, 2), .Fx = term.pal_ok[8] ? mix(p(term, 8), t.fg, 0.35) : mix(t.base, t.fg, 0.55),
	}
	theme_finish(&t)
	// very low contrast palettes (some light themes): lift category colours a bit
	for r in Role {
		if r == .None do continue
		if abs(luma(t.cat[r]) - luma(t.base)) < 0.18 do t.cat[r] = mix(t.cat[r], t.fg, 0.35)
	}
	return t, true
}

parse_hex_color :: proc(s: string) -> (Color, bool) {
	t := strings.trim_space(s)
	t = strings.trim_prefix(t, "#")
	if len(t) != 6 do return 0, false
	v, ok := strconv.parse_uint(t, 16)
	if !ok do return 0, false
	return hex(u32(v)), true
}

// ~/.config/zzla/theme.ini:  [theme] base = tape  accent = #ff8800 ...
theme_load_user :: proc(path: string, term: ^Term, diags: ^[dynamic]Diag) -> (Theme, bool) {
	text, ok := read_file(path, context.temp_allocator)
	if !ok do return {}, false
	ini, _ := ini_parse(text, diags)
	defer ini_destroy(&ini)
	base, _ := ini_get(&ini, "theme", "base")
	t := theme_resolve(base == "" ? "tape" : base, term)
	for e in ini.entries {
		if !strings.equal_fold(e.section, "theme") || strings.equal_fold(e.key, "base") do continue
		c, cok := parse_hex_color(e.value)
		if !cok {
			append(diags, Diag{e.line, fmt.tprintf("theme: '%s' is not a #rrggbb colour", e.value), false})
			continue
		}
		switch strings.to_lower(e.key, context.temp_allocator) {
		case "bg": t.base = c; t.bg = c
		case "fg": t.fg = c
		case "accent": t.accent = c
		case "accent2": t.accent2 = c
		case "rec": t.rec = c
		case "ok": t.ok = c
		case "warn": t.warn = c
		case "kick": t.cat[.Kick] = c
		case "snare": t.cat[.Snare] = c
		case "hat": t.cat[.Hat] = c
		case "clap": t.cat[.Clap] = c
		case "low": t.cat[.Low] = c
		case "perc": t.cat[.Perc] = c
		case "fx": t.cat[.Fx] = c
		case: append(diags, Diag{e.line, fmt.tprintf("theme: unknown key '%s'", e.key), true})
		}
	}
	theme_finish(&t)
	t.name = "custom"
	return t, true
}

theme_resolve :: proc(name: string, term: ^Term) -> Theme {
	if name == "auto" || name == "" {
		if term != nil {
			if t, ok := theme_from_terminal(term); ok do return t
		}
		return theme_builtin("tape")
	}
	return theme_builtin(name)
}
