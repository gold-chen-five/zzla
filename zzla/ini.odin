// A small INI reader that keeps line numbers, so every error in a config,
// keymap, theme or kit file can point at its line:
//
//	[section]
//	key = value      ; inline comment (needs a space before the ';')
//	; full line comment
//	# full line comment
//
// Entries are slices of the input text: keep the text alive while using them.
package zzla

import "core:fmt"
import "core:strings"

// One `key = value` line.
Ini_Entry :: struct {
	section: string,
	key:     string,
	value:   string,
	line:    int,
}

// One `[section]` header.
Ini_Section :: struct {
	name: string,
	line: int,
}

// A parsed file: entries and section headers in file order.
Ini :: struct {
	entries:  [dynamic]Ini_Entry,
	sections: [dynamic]Ini_Section,
}

// A diagnostic from any of the text formats. `line` is 1-based, 0 when the
// problem is not tied to a line. Messages live in `context.temp_allocator`.
Diag :: struct {
	line: int,
	msg:  string,
	warn: bool,
}

// Parses `text`. Problems are appended to `diags`; `ok` is false if any of
// them is an error. The entries that did parse are returned either way.
ini_parse :: proc(text: string, diags: ^[dynamic]Diag) -> (ini: Ini, ok: bool) {
	ok = true
	section := ""
	line_no := 0
	rest := text
	for len(rest) > 0 {
		line_no += 1
		raw: string
		if nl := strings.index_byte(rest, '\n'); nl < 0 {
			raw, rest = rest, ""
		} else {
			raw, rest = rest[:nl], rest[nl + 1:]
		}

		line := strings.trim_space(raw)
		if len(line) == 0 || line[0] == ';' || line[0] == '#' {
			continue
		}
		line = strip_inline_comment(line)

		if line[0] == '[' {
			if line[len(line) - 1] != ']' {
				append(diags, Diag{line_no, "section header is missing ']'", false})
				ok = false
				continue
			}
			section = strings.trim_space(line[1:len(line) - 1])
			if section == "" {
				append(diags, Diag{line_no, "empty section name", false})
				ok = false
				continue
			}
			append(&ini.sections, Ini_Section{section, line_no})
			continue
		}

		eq := strings.index_byte(line, '=')
		if eq < 0 {
			append(diags, Diag{line_no, fmt.tprintf("expected 'key = value', got '%s'", line), false})
			ok = false
			continue
		}
		key := strings.trim_space(line[:eq])
		val := strings.trim_space(line[eq + 1:])
		if key == "" {
			append(diags, Diag{line_no, "missing key before '='", false})
			ok = false
			continue
		}
		append(&ini.entries, Ini_Entry{section, key, val, line_no})
	}
	return
}

// Cuts a `; comment` off the end of a line. The ';' must follow whitespace,
// so a value such as `#e0c080;` keeps its semicolon. (Keymaps spell the ';'
// key `semicolon` for this reason.)
@(private = "file")
strip_inline_comment :: proc(line: string) -> string {
	for i in 1 ..< len(line) {
		if line[i] == ';' && (line[i - 1] == ' ' || line[i - 1] == '\t') {
			return strings.trim_space(line[:i])
		}
	}
	return line
}

// Returns the value of the first `key` in `section`, both case-insensitive.
ini_get :: proc(ini: ^Ini, section, key: string) -> (string, bool) {
	for e in ini.entries {
		if strings.equal_fold(e.section, section) && strings.equal_fold(e.key, key) {
			return e.value, true
		}
	}
	return "", false
}

ini_destroy :: proc(ini: ^Ini) {
	delete(ini.entries)
	delete(ini.sections)
}

// Prints diagnostics to stderr in the `file:line: error: msg` form editors understand.
diags_print :: proc(diags: []Diag, file: string) {
	for d in diags {
		kind := d.warn ? "warning" : "error"
		if d.line > 0 {
			eprintf("%s:%d: %s: %s\n", file, d.line, kind, d.msg)
		} else {
			eprintf("%s: %s: %s\n", file, kind, d.msg)
		}
	}
}

diags_has_error :: proc(diags: []Diag) -> bool {
	for d in diags {
		if !d.warn {
			return true
		}
	}
	return false
}
