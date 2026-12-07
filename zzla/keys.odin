package zzla

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Keys are unicode code points for text keys, kitty's private-use codes for
// keypad keys, and the values below for navigation / function keys.
Key :: distinct u32

KEY_TAB :: Key(9)
KEY_ENTER :: Key(13)
KEY_ESC :: Key(27)
KEY_SPACE :: Key(32)
KEY_BACKSPACE :: Key(127)

KEY_SPECIAL :: Key(0x110000)
KEY_UP :: KEY_SPECIAL + 1
KEY_DOWN :: KEY_SPECIAL + 2
KEY_LEFT :: KEY_SPECIAL + 3
KEY_RIGHT :: KEY_SPECIAL + 4
KEY_HOME :: KEY_SPECIAL + 5
KEY_END :: KEY_SPECIAL + 6
KEY_PGUP :: KEY_SPECIAL + 7
KEY_PGDN :: KEY_SPECIAL + 8
KEY_INSERT :: KEY_SPECIAL + 9
KEY_DELETE :: KEY_SPECIAL + 10
KEY_F1 :: KEY_SPECIAL + 20 // F1..F12 = KEY_F1 + 0..11

// kitty keypad codes
KEY_KP_0 :: Key(57399)
KEY_KP_DECIMAL :: Key(57409)
KEY_KP_DIVIDE :: Key(57410)
KEY_KP_MULTIPLY :: Key(57411)
KEY_KP_SUBTRACT :: Key(57412)
KEY_KP_ADD :: Key(57413)
KEY_KP_ENTER :: Key(57414)
KEY_KP_EQUAL :: Key(57415)
KEY_MOD_FIRST :: Key(57441) // left shift .. iso level5 shift
KEY_MOD_LAST :: Key(57454)

Mod :: enum u8 { Shift, Alt, Ctrl, Super, Hyper, Meta, Caps, Num }
Mods :: bit_set[Mod; u8]

Key_Kind :: enum u8 { Press, Repeat, Release }

Key_Event :: struct {
	key:  Key,
	mods: Mods,
	kind: Key_Kind,
	text: rune, // associated text (0 if none)
	t:    i64,
}

Input_Item_Kind :: enum u8 { Key, Paste, Kitty_Flags, DA1, Color, Focus }

// Output of the input parser.  Paste text / color replies use `str`.
Input_Item :: struct {
	kind:  Input_Item_Kind,
	key:   Key_Event,
	str:   string,
	num:   int, // color index (-1 fg, -2 bg), kitty flags
}

key_is_modifier :: proc(k: Key) -> bool {
	return k >= KEY_MOD_FIRST && k <= KEY_MOD_LAST
}

mods_without_locks :: proc(m: Mods) -> Mods {
	return m - {.Caps, .Num}
}

// ---------------------------------------------------------------- parser

Key_Parser :: struct {
	buf:      [dynamic]u8,
	in_paste: bool,
	paste:    [dynamic]u8,
}

@(private = "file")
decode_mods :: proc(v: int) -> Mods {
	if v <= 1 do return {}
	return transmute(Mods)u8(v - 1)
}

@(private = "file")
tilde_key :: proc(n: int) -> Key {
	switch n {
	case 2: return KEY_INSERT
	case 3: return KEY_DELETE
	case 5: return KEY_PGUP
	case 6: return KEY_PGDN
	case 7, 1: return KEY_HOME
	case 8, 4: return KEY_END
	case 11: return KEY_F1
	case 12: return KEY_F1 + 1
	case 13: return KEY_F1 + 2
	case 14: return KEY_F1 + 3
	case 15: return KEY_F1 + 4
	case 17: return KEY_F1 + 5
	case 18: return KEY_F1 + 6
	case 19: return KEY_F1 + 7
	case 20: return KEY_F1 + 8
	case 21: return KEY_F1 + 9
	case 23: return KEY_F1 + 10
	case 24: return KEY_F1 + 11
	}
	return 0
}

@(private = "file")
letter_key :: proc(c: u8) -> Key {
	switch c {
	case 'A': return KEY_UP
	case 'B': return KEY_DOWN
	case 'C': return KEY_RIGHT
	case 'D': return KEY_LEFT
	case 'H': return KEY_HOME
	case 'F': return KEY_END
	case 'P': return KEY_F1
	case 'Q': return KEY_F1 + 1
	case 'R': return KEY_F1 + 2
	case 'S': return KEY_F1 + 3
	case 'E': return KEY_SPECIAL + 11 // keypad begin
	}
	return 0
}

// splits "a:b:c" into ints (missing -> default)
@(private = "file")
sub_ints :: proc(s: string, out: []int, def: int) -> int {
	for &o in out do o = def
	n := 0
	rest := s
	for n < len(out) {
		i := strings.index_byte(rest, ':')
		part := rest if i < 0 else rest[:i]
		if part != "" {
			v, ok := strconv.parse_int(part)
			if ok do out[n] = v
		}
		n += 1
		if i < 0 do break
		rest = rest[i + 1:]
	}
	return n
}

// Parses as much as possible; incomplete sequences stay buffered.
// flush_esc = true turns a lone trailing ESC into an Esc key (legacy mode timeout).
key_parser_feed :: proc(p: ^Key_Parser, data: []u8, t: i64, out: ^[dynamic]Input_Item, flush_esc := false) {
	append(&p.buf, ..data)
	b := p.buf[:]
	i := 0
	emit_key :: proc(out: ^[dynamic]Input_Item, k: Key, mods: Mods, kind: Key_Kind, text: rune, t: i64) {
		append(out, Input_Item{kind = .Key, key = Key_Event{k, mods, kind, text, t}})
	}
	for i < len(b) {
		if p.in_paste {
			// look for ESC [ 2 0 1 ~
			end := strings.index(string(b[i:]), "\x1b[201~")
			if end < 0 {
				// keep a possible partial terminator
				keep := 0
				for k in 1 ..< 6 {
					if len(b) - i >= k && strings.has_prefix("\x1b[201~", string(b[len(b) - k:])) do keep = k
				}
				append(&p.paste, ..b[i:len(b) - keep])
				i = len(b) - keep
				break
			}
			append(&p.paste, ..b[i:i + end])
			append(out, Input_Item{kind = .Paste, str = strings.clone(string(p.paste[:]))})
			clear(&p.paste)
			p.in_paste = false
			i += end + 6
			continue
		}
		c := b[i]
		if c != 0x1b {
			// plain bytes (legacy mode, or text the terminal sends raw)
			switch {
			case c == 9: emit_key(out, KEY_TAB, {}, .Press, 0, t)
			case c == 13 || c == 10: emit_key(out, KEY_ENTER, {}, .Press, 0, t)
			case c == 127 || c == 8: emit_key(out, KEY_BACKSPACE, {}, .Press, 0, t)
			case c == 0: emit_key(out, KEY_SPACE, {.Ctrl}, .Press, 0, t)
			case c < 27: emit_key(out, Key('a' + c - 1), {.Ctrl}, .Press, 0, t)
			case c < 32: emit_key(out, Key(c), {}, .Press, 0, t)
			case c < 128:
				if c >= 'A' && c <= 'Z' {
					emit_key(out, Key(c + 32), {.Shift}, .Press, rune(c), t)
				} else {
					emit_key(out, Key(c), {}, .Press, rune(c), t)
				}
			case:
				r, size := utf8.decode_rune(b[i:])
				if r == utf8.RUNE_ERROR && size <= 1 && len(b) - i < 4 && !utf8.full_rune(b[i:]) {
					// incomplete utf-8, wait for more
					remove_range(&p.buf, 0, i)
					return
				}
				emit_key(out, Key(r), {}, .Press, r, t)
				i += size
				continue
			}
			i += 1
			continue
		}
		// ESC ...
		if i + 1 >= len(b) {
			if flush_esc {
				emit_key(out, KEY_ESC, {}, .Press, 0, t)
				i += 1
				continue
			}
			break // wait for more
		}
		n := b[i + 1]
		if n == '[' {
			// CSI: params until a final byte 0x40..0x7e
			j := i + 2
			for j < len(b) && !(b[j] >= 0x40 && b[j] <= 0x7e) do j += 1
			if j >= len(b) do break // incomplete
			final := b[j]
			params := string(b[i + 2:j])
			i = j + 1
			if strings.has_prefix(params, "?") {
				if final == 'u' {
					v, _ := strconv.parse_int(params[1:])
					append(out, Input_Item{kind = .Kitty_Flags, num = v})
				} else if final == 'c' {
					append(out, Input_Item{kind = .DA1})
				}
				continue
			}
			if params == "200" && final == '~' {
				p.in_paste = true
				continue
			}
			if final == 'I' || final == 'O' {
				append(out, Input_Item{kind = .Focus, num = final == 'I' ? 1 : 0})
				continue
			}
			// split by ';'
			fields: [3]string
			nf := 0
			rest := params
			for nf < 3 {
				k := strings.index_byte(rest, ';')
				if k < 0 {
					fields[nf] = rest
					nf += 1
					break
				}
				fields[nf] = rest[:k]
				nf += 1
				rest = rest[k + 1:]
			}
			mv: [2]int
			sub_ints(fields[1], mv[:], 1)
			mods := decode_mods(mv[0])
			kind := Key_Kind.Press
			switch mv[1] {
			case 2: kind = .Repeat
			case 3: kind = .Release
			}
			text: rune = 0
			if nf >= 3 && fields[2] != "" {
				tv: [4]int
				sub_ints(fields[2], tv[:], 0)
				text = rune(tv[0])
			}
			key: Key
			switch final {
			case 'u':
				kv: [3]int
				sub_ints(fields[0], kv[:], 0)
				key = Key(kv[0])
				switch key {
				case 8: key = KEY_BACKSPACE
				case 10: key = KEY_ENTER
				case KEY_KP_ENTER: key = KEY_ENTER
				}
			case '~':
				nv, _ := strconv.parse_int(fields[0])
				key = tilde_key(nv)
			case:
				key = letter_key(final)
			}
			if key != 0 do emit_key(out, key, mods, kind, text, t)
			continue
		}
		if n == ']' {
			// OSC ... terminated by BEL or ESC \
			j := i + 2
			term_len := 0
			for j < len(b) {
				if b[j] == 7 {
					term_len = 1
					break
				}
				if b[j] == 0x1b && j + 1 < len(b) && b[j + 1] == '\\' {
					term_len = 2
					break
				}
				j += 1
			}
			if term_len == 0 do break // incomplete
			body := string(b[i + 2:j])
			i = j + term_len
			// "10;rgb:..." "11;rgb:..." "4;N;rgb:..."
			if strings.has_prefix(body, "10;") {
				append(out, Input_Item{kind = .Color, num = -1, str = strings.clone(body[3:])})
			} else if strings.has_prefix(body, "11;") {
				append(out, Input_Item{kind = .Color, num = -2, str = strings.clone(body[3:])})
			} else if strings.has_prefix(body, "4;") {
				r := body[2:]
				k := strings.index_byte(r, ';')
				if k > 0 {
					idx, ok := strconv.parse_int(r[:k])
					if ok do append(out, Input_Item{kind = .Color, num = idx, str = strings.clone(r[k + 1:])})
				}
			}
			continue
		}
		if n == 'O' {
			if i + 2 >= len(b) do break
			key := letter_key(b[i + 2])
			if key != 0 do emit_key(out, key, {}, .Press, 0, t)
			i += 3
			continue
		}
		// ESC + char = Alt+char (legacy)
		if n >= 32 && n < 127 {
			emit_key(out, Key(n), {.Alt}, .Press, rune(n), t)
			i += 2
			continue
		}
		emit_key(out, KEY_ESC, {}, .Press, 0, t)
		i += 1
	}
	remove_range(&p.buf, 0, i)
}

// ---------------------------------------------------------------- names (kitty style)

@(private = "file")
Named_Key :: struct {
	name: string,
	key:  Key,
}

@(private = "file")
NAMED_KEYS := [?]Named_Key{
	{"space", KEY_SPACE}, {"semicolon", ';'}, {"comma", ','}, {"period", '.'}, {"slash", '/'},
	{"apostrophe", '\''}, {"bracketleft", '['}, {"bracketright", ']'}, {"backslash", '\\'},
	{"minus", '-'}, {"equal", '='}, {"grave", '`'}, {"tab", KEY_TAB}, {"enter", KEY_ENTER},
	{"backspace", KEY_BACKSPACE}, {"escape", KEY_ESC},
	{"kp_0", KEY_KP_0}, {"kp_1", KEY_KP_0 + 1}, {"kp_2", KEY_KP_0 + 2}, {"kp_3", KEY_KP_0 + 3},
	{"kp_4", KEY_KP_0 + 4}, {"kp_5", KEY_KP_0 + 5}, {"kp_6", KEY_KP_0 + 6}, {"kp_7", KEY_KP_0 + 7},
	{"kp_8", KEY_KP_0 + 8}, {"kp_9", KEY_KP_0 + 9}, {"kp_decimal", KEY_KP_DECIMAL},
	{"kp_divide", KEY_KP_DIVIDE}, {"kp_multiply", KEY_KP_MULTIPLY}, {"kp_subtract", KEY_KP_SUBTRACT},
	{"kp_add", KEY_KP_ADD}, {"kp_equal", KEY_KP_EQUAL},
	{"up", KEY_UP}, {"down", KEY_DOWN}, {"left", KEY_LEFT}, {"right", KEY_RIGHT},
	{"home", KEY_HOME}, {"end", KEY_END}, {"page_up", KEY_PGUP}, {"page_down", KEY_PGDN},
	{"insert", KEY_INSERT}, {"delete", KEY_DELETE},
}

key_from_name :: proc(name: string) -> (Key, bool) {
	n := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	if n == "" do return 0, false
	for nk in NAMED_KEYS do if nk.name == n do return nk.key, true
	if strings.has_prefix(n, "f") && len(n) >= 2 {
		if v, ok := strconv.parse_int(n[1:]); ok && v >= 1 && v <= 12 do return KEY_F1 + Key(v - 1), true
	}
	r, size := utf8.decode_rune_in_string(n)
	if size == len(n) && r >= 32 do return Key(r), true
	return 0, false
}

@(private = "file")
KP_LABELS := [10]string{"n0", "n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9"}
@(private = "file")
F_LABELS := [12]string{"F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12"}

// short label for a pad (what is printed on the pad)
key_label :: proc(k: Key) -> string {
	switch k {
	case KEY_SPACE: return "␣"
	case KEY_TAB: return "⇥"
	case KEY_ENTER: return "⏎"
	case KEY_BACKSPACE: return "⌫"
	case KEY_UP: return "↑"
	case KEY_DOWN: return "↓"
	case KEY_LEFT: return "←"
	case KEY_RIGHT: return "→"
	}
	if k >= KEY_KP_0 && k <= KEY_KP_0 + 9 do return KP_LABELS[k - KEY_KP_0]
	switch k {
	case KEY_KP_ADD: return "n+"
	case KEY_KP_SUBTRACT: return "n-"
	case KEY_KP_MULTIPLY: return "n*"
	case KEY_KP_DIVIDE: return "n/"
	case KEY_KP_DECIMAL: return "n."
	}
	if k >= KEY_F1 && k < KEY_F1 + 12 do return F_LABELS[k - KEY_F1]
	if k < 0x110000 {
		buf, n := utf8.encode_rune(rune(k))
		return strings.clone(string(buf[:n]), context.temp_allocator)
	}
	return "?"
}

key_name :: proc(k: Key) -> string {
	for nk in NAMED_KEYS do if nk.key == k do return nk.name
	if k >= KEY_F1 && k < KEY_F1 + 12 do return key_label(k)
	return key_label(k)
}
