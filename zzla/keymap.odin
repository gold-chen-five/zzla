package zzla

import "core:fmt"
import "core:strconv"
import "core:strings"

// Maps keyboard keys to pad slots (1..16 of the current bank).

Keymap_Entry :: struct {
	key:  Key,
	slot: i8,
}

Keymap :: struct {
	preset:  string,
	entries: [dynamic]Keymap_Entry,
}

// immutable snapshot read by the input thread
Keymap_Table :: struct {
	n:     int,
	keys:  [192]Key,
	slots: [192]i8,
}

PRESET_HOMEROW := [16]Key{'f', 'd', 's', 'a', 'j', 'k', 'l', ';', 'r', 'e', 'w', 'q', 'u', 'i', 'o', 'p'}
PRESET_GRID := [16]Key{'z', 'x', 'c', 'v', 'a', 's', 'd', 'f', 'q', 'w', 'e', 'r', '1', '2', '3', '4'}

keymap_preset :: proc(name: string) -> Keymap {
	km: Keymap
	km.preset = name
	src := name == "grid" ? PRESET_GRID : PRESET_HOMEROW
	if name != "grid" do km.preset = "homerow"
	for k, i in src do append(&km.entries, Keymap_Entry{k, i8(i)})
	return km
}

keymap_destroy :: proc(km: ^Keymap) {
	delete(km.entries)
	km.entries = nil
}

keymap_slot_of :: proc(km: ^Keymap, k: Key) -> int {
	for e in km.entries do if e.key == k do return int(e.slot)
	return -1
}

keymap_keys_of :: proc(km: ^Keymap, slot: int, out: []Key) -> int {
	n := 0
	for e in km.entries {
		if int(e.slot) == slot && n < len(out) {
			out[n] = e.key
			n += 1
		}
	}
	return n
}

keymap_first_key :: proc(km: ^Keymap, slot: int) -> (Key, bool) {
	for e in km.entries do if int(e.slot) == slot do return e.key, true
	return 0, false
}

keymap_clear_slot :: proc(km: ^Keymap, slot: int) {
	w := 0
	for e in km.entries {
		if int(e.slot) == slot do continue
		km.entries[w] = e
		w += 1
	}
	resize(&km.entries, w)
	km.preset = "custom"
}

// binds key to slot (a key can only belong to one slot)
keymap_bind :: proc(km: ^Keymap, slot: int, k: Key) {
	w := 0
	for e in km.entries {
		if e.key == k do continue
		km.entries[w] = e
		w += 1
	}
	resize(&km.entries, w)
	append(&km.entries, Keymap_Entry{k, i8(slot)})
	km.preset = "custom"
}

keymap_table :: proc(km: ^Keymap) -> ^Keymap_Table {
	t := new(Keymap_Table)
	for e in km.entries {
		if t.n >= len(t.keys) do break
		t.keys[t.n] = e.key
		t.slots[t.n] = e.slot
		t.n += 1
	}
	return t
}

keymap_table_lookup :: #force_inline proc "contextless" (t: ^Keymap_Table, k: Key) -> int {
	if t == nil do return -1
	for i in 0 ..< t.n do if t.keys[i] == k do return int(t.slots[i])
	return -1
}

@(private = "file")
parse_slot :: proc(s: string) -> (int, bool) {
	t := strings.trim_space(s)
	if len(t) == 0 do return -1, false
	if t[0] == 'P' || t[0] == 'p' || t[0] == 'A' || t[0] == 'a' do t = t[1:]
	v, ok := strconv.parse_int(t)
	if !ok || v < 1 || v > 16 do return -1, false
	return v - 1, true
}

keymap_load :: proc(path: string, diags: ^[dynamic]Diag) -> Keymap {
	text, ok := read_file(path)
	if !ok do return keymap_preset("homerow")
	defer delete(text)
	ini, _ := ini_parse(text, diags)
	defer ini_destroy(&ini)
	preset, _ := ini_get(&ini, "keymap", "preset")
	preset = strings.to_lower(strings.trim_space(preset), context.temp_allocator)
	if preset != "custom" do return keymap_preset(preset == "grid" ? "grid" : "homerow")
	km: Keymap
	km.preset = "custom"
	for e in ini.entries {
		if !strings.equal_fold(e.section, "custom") do continue
		slot, sok := parse_slot(e.key)
		if !sok {
			append(diags, Diag{e.line, fmt.tprintf("keymap: '%s' is not a pad slot (P01..P16 or A01..A16)", e.key), false})
			continue
		}
		for name in strings.fields(e.value, context.temp_allocator) {
			k, kok := key_from_name(name)
			if !kok {
				append(diags, Diag{e.line, fmt.tprintf("keymap: unknown key name '%s'", name), false})
				continue
			}
			if keymap_slot_of(&km, k) >= 0 {
				append(diags, Diag{e.line, fmt.tprintf("keymap: key '%s' is used twice", name), true})
				continue
			}
			append(&km.entries, Keymap_Entry{k, i8(slot)})
		}
	}
	if len(km.entries) == 0 {
		keymap_destroy(&km)
		return keymap_preset("homerow")
	}
	return km
}

keymap_save :: proc(path: string, km: ^Keymap) -> bool {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "; zzla keymap — preset = homerow | grid | custom\n")
	strings.write_string(&b, "; [custom] maps a pad slot (P01..P16 of the current bank) to one or more keys.\n")
	strings.write_string(&b, "; key names: a-z 0-9 space semicolon comma period slash apostrophe minus equal\n")
	strings.write_string(&b, ";            bracketleft bracketright backslash grave kp_0..kp_9 kp_add ...\n\n")
	fmt.sbprintf(&b, "[keymap]\npreset = %s\n\n[custom]\n", km.preset)
	for slot in 0 ..< 16 {
		keys: [16]Key
		n := keymap_keys_of(km, slot, keys[:])
		if n == 0 do continue
		fmt.sbprintf(&b, "P%02d =", slot + 1)
		for k in keys[:n] do fmt.sbprintf(&b, " %s", key_name(k))
		strings.write_byte(&b, '\n')
	}
	ensure_dir(dir_of(path))
	return write_file(path, strings.to_string(b))
}
