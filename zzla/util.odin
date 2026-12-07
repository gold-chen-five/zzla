package zzla

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

VERSION :: "0.1.0"
SAMPLE_RATE :: 48000
PPQN :: 96
TICKS_PER_BAR :: PPQN * 4
NUM_BANKS :: 4
PADS_PER_BANK :: 16
NUM_PADS :: NUM_BANKS * PADS_PER_BANK

// ---------------------------------------------------------------- math helpers

db_to_lin :: #force_inline proc "contextless" (db: f32) -> f32 {
	if db <= -120 do return 0
	return math.pow(10, db / 20)
}

lin_to_db :: #force_inline proc "contextless" (x: f32) -> f32 {
	if x <= 1e-6 do return -120
	return 20 * math.log10(x)
}

clampf :: #force_inline proc "contextless" (x, lo, hi: f32) -> f32 {
	return x < lo ? lo : (x > hi ? hi : x)
}

lerpf :: #force_inline proc "contextless" (a, b, t: f32) -> f32 {
	return a + (b - a) * t
}

now_ns :: #force_inline proc "contextless" () -> i64 {
	return time.tick_now()._nsec
}

// ---------------------------------------------------------------- pad ids

// "A01".."D16" -> 0..63
parse_pad_id :: proc(s: string) -> (idx: int, ok: bool) {
	t := strings.trim_space(s)
	if len(t) < 2 || len(t) > 3 do return -1, false
	bank := int(t[0])
	if bank >= 'a' && bank <= 'd' do bank -= 32
	if bank < 'A' || bank > 'D' do return -1, false
	n, nok := strconv.parse_int(t[1:])
	if !nok || n < 1 || n > 16 do return -1, false
	return (bank - 'A') * 16 + (n - 1), true
}

pad_id :: proc(idx: int, allocator := context.temp_allocator) -> string {
	if idx < 0 || idx >= NUM_PADS do return "---"
	return fmt.aprintf("%c%02d", 'A' + idx / 16, idx % 16 + 1, allocator = allocator)
}

pad_id_buf :: proc(buf: []u8, idx: int) -> string {
	if idx < 0 || idx >= NUM_PADS || len(buf) < 3 do return "---"
	buf[0] = u8('A' + idx / 16)
	n := idx % 16 + 1
	buf[1] = u8('0' + n / 10)
	buf[2] = u8('0' + n % 10)
	return string(buf[:3])
}

// ---------------------------------------------------------------- values with units

Unit :: enum { None, Ms, Sec, Hz, Db, St, Pct }

// Parses "450ms", "0.45s", "110Hz", "2kHz", "-18dB", "12", "+3st", "57%".
parse_unit_value :: proc(s: string) -> (v: f64, unit: Unit, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 0 do return 0, .None, false
	lower := strings.to_lower(t, context.temp_allocator)
	mult := 1.0
	num := lower
	switch {
	case strings.has_suffix(lower, "khz"): num = lower[:len(lower) - 3]; unit = .Hz; mult = 1000
	case strings.has_suffix(lower, "hz"):  num = lower[:len(lower) - 2]; unit = .Hz
	case strings.has_suffix(lower, "ms"):  num = lower[:len(lower) - 2]; unit = .Ms
	case strings.has_suffix(lower, "db"):  num = lower[:len(lower) - 2]; unit = .Db
	case strings.has_suffix(lower, "st"):  num = lower[:len(lower) - 2]; unit = .St
	case strings.has_suffix(lower, "%"):   num = lower[:len(lower) - 1]; unit = .Pct
	case strings.has_suffix(lower, "s"):   num = lower[:len(lower) - 1]; unit = .Sec
	}
	if strings.has_prefix(num, "+") do num = num[1:]
	f, fok := strconv.parse_f64(num)
	if !fok do return 0, .None, false
	return f * mult, unit, true
}

// value in milliseconds (accepts ms, s or bare number = ms)
parse_ms :: proc(s: string) -> (f32, bool) {
	v, u, ok := parse_unit_value(s)
	if !ok do return 0, false
	#partial switch u {
	case .None, .Ms: return f32(v), true
	case .Sec:       return f32(v * 1000), true
	}
	return 0, false
}

parse_hz :: proc(s: string) -> (f32, bool) {
	v, u, ok := parse_unit_value(s)
	if !ok || (u != .None && u != .Hz) do return 0, false
	return f32(v), true
}

parse_db :: proc(s: string) -> (f32, bool) {
	v, u, ok := parse_unit_value(s)
	if !ok || (u != .None && u != .Db) do return 0, false
	return f32(v), true
}

parse_plain :: proc(s: string) -> (f32, bool) {
	v, u, ok := parse_unit_value(s)
	if !ok || (u != .None && u != .St && u != .Pct) do return 0, false
	return f32(v), true
}

parse_bool :: proc(s: string) -> (bool, bool) {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "1", "true", "yes", "on": return true, true
	case "0", "false", "no", "off": return false, true
	}
	return false, false
}

// ---------------------------------------------------------------- paths

// The directory helpers return strings in context.temp_allocator.

home_dir :: proc() -> string {
	h := os.get_env("HOME", context.temp_allocator)
	if h == "" do return "/tmp"
	return h
}

config_dir :: proc() -> string {
	x := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	if x != "" do return strings.concatenate({x, "/zzla"}, context.temp_allocator)
	return strings.concatenate({home_dir(), "/.config/zzla"}, context.temp_allocator)
}

data_dir :: proc() -> string {
	x := os.get_env("XDG_DATA_HOME", context.temp_allocator)
	if x != "" do return strings.concatenate({x, "/zzla"}, context.temp_allocator)
	return strings.concatenate({home_dir(), "/.local/share/zzla"}, context.temp_allocator)
}

runtime_dir :: proc() -> string {
	x := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if x != "" do return strings.concatenate({x, "/zzla"}, context.temp_allocator)
	return fmt.tprintf("/tmp/zzla-%d", posix.getuid()) // per user, not per process
}

kits_dir :: proc() -> string {
	return strings.concatenate({config_dir(), "/kits"}, context.temp_allocator)
}

path_join :: proc(parts: ..string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for p, i in parts {
		if p == "" do continue
		if strings.builder_len(b) > 0 && !strings.has_suffix(strings.to_string(b), "/") {
			strings.write_byte(&b, '/')
		}
		q := p
		if strings.builder_len(b) > 0 && strings.has_prefix(q, "/") do q = q[1:]
		strings.write_string(&b, q)
		_ = i
	}
	return strings.to_string(b)
}

dir_of :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	if i < 0 do return "."
	if i == 0 do return "/"
	return path[:i]
}

base_name :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	if i < 0 do return path
	return path[i + 1:]
}

expand_home :: proc(path: string) -> string {
	if strings.has_prefix(path, "~/") do return strings.concatenate({home_dir(), path[1:]}, context.temp_allocator)
	if path == "~" do return home_dir()
	return path
}

abs_path :: proc(path: string) -> string {
	p := expand_home(path)
	if strings.has_prefix(p, "/") do return p
	cwd, err := os.get_working_directory(context.allocator)
	if err != nil do return p
	return path_join(cwd, p)
}

ensure_dir :: proc(path: string) -> bool {
	if os.is_dir(path) do return true
	return os.make_directory_all(path) == nil
}

read_file :: proc(path: string, allocator := context.allocator) -> (string, bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return "", false
	return string(data), true
}

write_file :: proc(path: string, data: string) -> bool {
	return os.write_entire_file(path, transmute([]u8)data) == nil
}

file_mtime :: proc(path: string) -> i64 {
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil do return 0
	return time.time_to_unix_nano(fi.modification_time)
}

is_audio_file :: proc(name: string) -> bool {
	l := strings.to_lower(name, context.temp_allocator)
	return strings.has_suffix(l, ".wav") || strings.has_suffix(l, ".mp3") || strings.has_suffix(l, ".flac")
}

// ---------------------------------------------------------------- misc

eprintf :: proc(format: string, args: ..any) {
	fmt.eprintf(format, ..args)
}

fnv1a :: proc(s: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for c in transmute([]u8)s {
		h ~= u64(c)
		h *= 0x100000001b3
	}
	return h
}

fnv1a_bytes :: proc(b: []u8, h0: u64 = 0xcbf29ce484222325) -> u64 {
	h := h0
	for c in b {
		h ~= u64(c)
		h *= 0x100000001b3
	}
	return h
}

// json string escaping
json_escape :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for r in s {
		switch r {
		case '"':  strings.write_string(b, "\\\"")
		case '\\': strings.write_string(b, "\\\\")
		case '\n': strings.write_string(b, "\\n")
		case '\r': strings.write_string(b, "\\r")
		case '\t': strings.write_string(b, "\\t")
		case:
			if r < 0x20 {
				fmt.sbprintf(b, "\\u%04x", int(r))
			} else {
				strings.write_rune(b, r)
			}
		}
	}
	strings.write_byte(b, '"')
}

// simple deterministic PRNG (xorshift64*)
Rng :: struct { s: u64 }

rng_make :: proc "contextless" (seed: u64) -> Rng {
	s := seed ~ 0x9E3779B97F4A7C15
	if s == 0 do s = 0x1234567
	r := Rng{s}
	for _ in 0 ..< 4 do rng_next(&r)
	return r
}

rng_next :: #force_inline proc "contextless" (r: ^Rng) -> u64 {
	x := r.s
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.s = x
	return x * 0x2545F4914F6CDD1D
}

// uniform in [-1, 1)
rng_bi :: #force_inline proc "contextless" (r: ^Rng) -> f32 {
	return f32(f64(rng_next(r) >> 11) / f64(1 << 53)) * 2 - 1
}

// uniform in [0, 1)
rng_uni :: #force_inline proc "contextless" (r: ^Rng) -> f32 {
	return f32(f64(rng_next(r) >> 11) / f64(1 << 53))
}
