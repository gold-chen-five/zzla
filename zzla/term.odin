package zzla

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"

RGB :: struct {
	r, g, b: u8,
}

Term :: struct {
	in_fd:      posix.FD,
	out_fd:     posix.FD,
	orig:       posix.termios,
	raw:        bool,
	w, h:       int,
	kitty_kb:   bool,
	has_fg:     bool,
	has_bg:     bool,
	fg, bg:     RGB,
	bg_changed: bool,
	palette:    [16]RGB,
	pal_ok:     [16]bool,
}

KITTY_FLAGS :: 1 | 2 | 8 | 16 // disambiguate, event types, all keys as escapes, associated text

term_write :: proc(t: ^Term, s: string) {
	data := transmute([]u8)s
	for len(data) > 0 {
		n := posix.write(t.out_fd, raw_data(data), uint(len(data)))
		if n <= 0 {
			if posix.errno() == .EINTR || posix.errno() == .EAGAIN do continue
			return
		}
		data = data[n:]
	}
}

term_size :: proc(t: ^Term) -> (w, h: int) {
	Winsize :: struct {
		row, col, xpix, ypix: u16,
	}
	ws: Winsize
	r := linux.ioctl(linux.Fd(t.out_fd), linux.TIOCGWINSZ, uintptr(&ws))
	if int(r) != 0 || ws.col == 0 do return 80, 24
	return int(ws.col), int(ws.row)
}

term_is_tty :: proc(fd: posix.FD) -> bool {
	return bool(posix.isatty(fd))
}

term_raw :: proc(t: ^Term) -> bool {
	if posix.tcgetattr(t.in_fd, &t.orig) != .OK do return false
	r := t.orig
	r.c_iflag -= {.IGNBRK, .BRKINT, .PARMRK, .ISTRIP, .INLCR, .IGNCR, .ICRNL, .IXON}
	r.c_oflag -= {.OPOST}
	r.c_lflag -= {.ECHO, .ECHONL, .ICANON, .ISIG, .IEXTEN}
	r.c_cflag -= {.PARENB}
	r.c_cflag += {.CS8}
	r.c_cc[.VMIN] = 1
	r.c_cc[.VTIME] = 0
	if posix.tcsetattr(t.in_fd, .TCSAFLUSH, &r) != .OK do return false
	t.raw = true
	return true
}

parse_osc_rgb :: proc(s: string) -> (RGB, bool) {
	// rgb:rrrr/gggg/bbbb  (1-4 hex digits each)
	if !strings.has_prefix(s, "rgb:") do return {}, false
	parts := strings.split(s[4:], "/", context.temp_allocator)
	if len(parts) != 3 do return {}, false
	vals: [3]u8
	for p, i in parts {
		v, ok := strconv.parse_uint(p, 16)
		if !ok || len(p) == 0 do return {}, false
		maxv := (uint(1) << (uint(len(p)) * 4)) - 1
		vals[i] = u8(v * 255 / maxv)
	}
	return RGB{vals[0], vals[1], vals[2]}, true
}

// Asks the terminal for kitty keyboard support and its colours.
// Must run in raw mode before the input thread starts.
term_probe :: proc(t: ^Term) {
	q := strings.builder_make(context.temp_allocator)
	strings.write_string(&q, "\x1b[?u")
	strings.write_string(&q, "\x1b]10;?\x1b\\\x1b]11;?\x1b\\")
	for i in 0 ..< 16 do strings.write_string(&q, posix_itoa_osc(i))
	strings.write_string(&q, "\x1b[c")
	term_write(t, strings.to_string(q))

	parser: Key_Parser
	defer {
		delete(parser.buf)
		delete(parser.paste)
	}
	items := make([dynamic]Input_Item, context.temp_allocator)
	deadline := time.tick_now()._nsec + 400 * 1_000_000
	buf: [4096]u8
	done := false
	for !done {
		rem := (deadline - time.tick_now()._nsec) / 1_000_000
		if rem <= 0 do break
		pfd := posix.pollfd{fd = t.in_fd, events = {.IN}}
		if posix.poll(&pfd, 1, i32(rem)) <= 0 do break
		n := posix.read(t.in_fd, &buf[0], len(buf))
		if n <= 0 do break
		clear(&items)
		key_parser_feed(&parser, buf[:n], 0, &items)
		for it in items {
			#partial switch it.kind {
			case .Kitty_Flags:
				t.kitty_kb = true
			case .DA1:
				done = true
			case .Color:
				c, ok := parse_osc_rgb(it.str)
				if !ok do continue
				switch {
				case it.num == -1: t.fg = c; t.has_fg = true
				case it.num == -2: t.bg = c; t.has_bg = true
				case it.num >= 0 && it.num < 16: t.palette[it.num] = c; t.pal_ok[it.num] = true
				}
			}
		}
	}
}

@(private = "file")
posix_itoa_osc :: proc(i: int) -> string {
	return fmt.tprintf("\x1b]4;%d;?\x1b\\", i)
}

term_enter :: proc(t: ^Term) -> bool {
	t.in_fd = 0
	t.out_fd = 1
	if !term_is_tty(t.in_fd) || !term_is_tty(t.out_fd) do return false
	if !term_raw(t) do return false
	term_write(t, "\x1b[?1049h\x1b[?25l\x1b[?7l\x1b[?2004h\x1b[2J")
	term_probe(t)
	if t.kitty_kb do term_write(t, "\x1b[>27u") // push KITTY_FLAGS
	t.w, t.h = term_size(t)
	return true
}

// Sets the terminal's own background, which also covers its padding and the
// pixels outside the cell grid. COLOR_DEFAULT puts the original back.
term_set_background :: proc(t: ^Term, c: Color) {
	if c != COLOR_DEFAULT {
		term_write(t, fmt.tprintf("\x1b]11;#%06x\x1b\\", u32(c)))
		t.bg_changed = true
		return
	}
	if !t.bg_changed do return
	t.bg_changed = false
	if t.has_bg {
		term_write(t, fmt.tprintf("\x1b]11;#%02x%02x%02x\x1b\\", t.bg.r, t.bg.g, t.bg.b))
	} else {
		term_write(t, "\x1b]111\x1b\\")
	}
}

term_leave :: proc(t: ^Term) {
	if !t.raw do return
	term_set_background(t, COLOR_DEFAULT)
	if t.kitty_kb do term_write(t, "\x1b[<u")
	term_write(t, "\x1b[0m\x1b[?2004l\x1b[?7h\x1b[?25h\x1b[?1049l")
	posix.tcsetattr(t.in_fd, .TCSAFLUSH, &t.orig)
	t.raw = false
}
