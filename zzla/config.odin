package zzla

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

Top_Display :: enum u8 { Scope, Spectrum }

Config :: struct {
	period:         int,
	backend:        string,
	velocity:       int,
	accent:         int,
	theme:          string,
	language:       string, // auto | en | zh-TW
	fps:            int,
	top:            Top_Display,
	rec_threshold:  f32, // dBFS
	rec_max_sec:    f32,
	rec_source:     string, // "" = default input
	metro_volume:   f32,
	count_in:       bool,
	quantize:       Quantize,
}

config_default :: proc() -> Config {
	return Config{
		period = 64, backend = strings.clone("auto"), velocity = 100, accent = 127, theme = strings.clone("auto"), fps = 60,
		language = strings.clone("auto"),
		top = .Scope, rec_threshold = -40, rec_max_sec = 60, metro_volume = 0.5, count_in = true,
		quantize = .Q16,
	}
}

config_path :: proc() -> string {
	return path_join(config_dir(), "config.ini")
}

config_load :: proc(diags: ^[dynamic]Diag) -> Config {
	c := config_default()
	text, ok := read_file(config_path(), context.temp_allocator)
	if !ok do return c
	ini, _ := ini_parse(text, diags)
	defer ini_destroy(&ini)
	for e in ini.entries {
		k := strings.to_lower(fmt.tprintf("%s.%s", e.section, e.key), context.temp_allocator)
		v := e.value
		bad := false
		switch k {
		case "audio.period":
			n, nok := strconv.parse_int(v)
			if nok && (n == 32 || n == 64 || n == 128 || n == 256 || n == 512) do c.period = n
			else do bad = true
		case "audio.backend":
			switch v {
			case "auto", "jack", "alsa", "pulse", "null": c.backend = strings.clone(v)
			case: bad = true
			}
		case "play.velocity":
			n, nok := strconv.parse_int(v)
			if nok && n >= 1 && n <= 127 do c.velocity = n
			else do bad = true
		case "play.accent":
			n, nok := strconv.parse_int(v)
			if nok && n >= 1 && n <= 127 do c.accent = n
			else do bad = true
		case "ui.theme":
			delete(c.theme)
			c.theme = strings.clone(v)
		case "ui.language":
			if slice.contains(LANGUAGE_SETTINGS[:], v) {
				delete(c.language)
				c.language = strings.clone(v)
			} else {
				bad = true
			}
		case "ui.fps":
			n, nok := strconv.parse_int(v)
			if nok && n >= 20 && n <= 240 do c.fps = n
			else do bad = true
		case "ui.top":
			c.top = v == "spectrum" ? .Spectrum : .Scope
		case "record.threshold":
			f, fok := parse_db(v)
			if fok do c.rec_threshold = clampf(f, -80, -6)
			else do bad = true
		case "record.max_seconds":
			f, fok := parse_plain(v)
			if fok do c.rec_max_sec = clampf(f, 1, 600)
			else do bad = true
		case "record.source":
			c.rec_source = strings.clone(v)
		case "metronome.volume":
			f, fok := parse_plain(v)
			if fok do c.metro_volume = clampf(f, 0, 1)
			else do bad = true
		case "metronome.count_in":
			b, bok := parse_bool(v)
			if bok do c.count_in = b
			else do bad = true
		case "play.quantize":
			q, qok := quantize_parse(v)
			if qok do c.quantize = q
			else do bad = true
		case:
			append(diags, Diag{e.line, fmt.tprintf("config: unknown key [%s] %s", e.section, e.key), true})
		}
		if bad do append(diags, Diag{e.line, fmt.tprintf("config: bad value for %s: '%s'", e.key, v), true})
	}
	return c
}

config_save :: proc(c: ^Config) -> bool {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "; zzla settings (also editable in the SETTINGS view)\n\n")
	fmt.sbprintf(&b, "[audio]\nperiod  = %d        ; 32 | 64 | 128 | 256 | 512 frames\nbackend = %s      ; auto | jack | alsa | pulse\n\n", c.period, c.backend)
	fmt.sbprintf(&b, "[play]\nvelocity = %d\naccent   = %d       ; with Shift held\nquantize = %s\n\n", c.velocity, c.accent, quantize_name(c.quantize))
	fmt.sbprintf(&b, "[ui]\nlanguage = %s     ; auto | en | zh-TW\ntheme    = %s     ; auto | tape | night | paper | custom (~/.config/zzla/theme.ini)\nfps      = %d\ntop      = %s\n\n", c.language, c.theme, c.fps, c.top == .Spectrum ? "spectrum" : "scope")
	fmt.sbprintf(&b, "[record]\nthreshold   = %.0fdB\nmax_seconds = %.0f\nsource      = %s\n\n", c.rec_threshold, c.rec_max_sec, c.rec_source)
	fmt.sbprintf(&b, "[metronome]\nvolume   = %.2f\ncount_in = %s\n", c.metro_volume, c.count_in ? "on" : "off")
	ensure_dir(config_dir())
	return write_file(config_path(), strings.to_string(b))
}
