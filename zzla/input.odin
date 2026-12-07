package zzla

import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"

// The input thread reads the terminal, and a pad key goes straight to the
// audio engine's queue: it never waits for the UI frame loop.

UI_Event_Kind :: enum u8 { Key, Pad_Hit, Pad_Release, Paste, Erase_Hit }

UI_Event :: struct {
	kind: UI_Event_Kind,
	key:  Key_Event,
	pad:  int,
	vel:  int,
	str:  string,
	midi: bool,
}

UI_Queue :: struct {
	lock:   sync.Mutex,
	events: [dynamic]UI_Event,
	wake:   sync.Sema,
}

ui_queue_push :: proc(q: ^UI_Queue, ev: UI_Event) {
	sync.mutex_lock(&q.lock)
	append(&q.events, ev)
	sync.mutex_unlock(&q.lock)
	sync.sema_post(&q.wake)
}

// swaps the pending events into `out`
ui_queue_take :: proc(q: ^UI_Queue, out: ^[dynamic]UI_Event) {
	sync.mutex_lock(&q.lock)
	q.events, out^ = out^, q.events
	sync.mutex_unlock(&q.lock)
}

Input :: struct {
	thr:          ^thread.Thread,
	fd:           posix.FD,
	quit:         bool,
	kitty:        bool,
	pads_enabled: bool,
	erase_mode:   bool,
	bank:         i32,
	velocity:     i32,
	accent:       i32,
	keytab:       ^Keymap_Table,
	engine:       ^Engine,
	uiq:          ^UI_Queue,
	reads:        u64,
}

input_set_keytab :: proc(inp: ^Input, t: ^Keymap_Table) -> ^Keymap_Table {
	return sync.atomic_exchange(&inp.keytab, t)
}

@(private = "file")
input_route :: proc(inp: ^Input, it: ^Input_Item) {
	#partial switch it.kind {
	case .Paste:
		ui_queue_push(inp.uiq, UI_Event{kind = .Paste, str = it.str})
		return
	case .Key:
	case:
		return
	}
	ev := it.key
	if key_is_modifier(ev.key) do return
	mods := mods_without_locks(ev.mods)
	slot := -1
	if sync.atomic_load(&inp.pads_enabled) && mods <= {.Shift} {
		slot = keymap_table_lookup(sync.atomic_load(&inp.keytab), ev.key)
	}
	if slot < 0 {
		ui_queue_push(inp.uiq, UI_Event{kind = .Key, key = ev})
		return
	}
	pad := int(sync.atomic_load(&inp.bank)) * 16 + slot
	switch ev.kind {
	case .Press:
		vel := .Shift in mods ? sync.atomic_load(&inp.accent) : sync.atomic_load(&inp.velocity)
		if sync.atomic_load(&inp.erase_mode) {
			auto_off: f64 = inp.kitty ? 0 : SAMPLE_RATE / 4
			spsc_push(&inp.engine.q_input, Engine_Event{kind = .Erase, pad = i16(pad), flag = true, f = auto_off})
			ui_queue_push(inp.uiq, UI_Event{kind = .Erase_Hit, pad = pad, vel = int(vel)})
			return
		}
		e := Engine_Event{kind = .Trigger, pad = i16(pad), vel = u8(vel), t_read = ev.t, t_queued = now_ns()}
		if !spsc_push(&inp.engine.q_input, e) do sync.atomic_add(&inp.engine.dropped, 1)
		ui_queue_push(inp.uiq, UI_Event{kind = .Pad_Hit, pad = pad, vel = int(vel), key = ev})
	case .Release:
		if sync.atomic_load(&inp.erase_mode) {
			spsc_push(&inp.engine.q_input, Engine_Event{kind = .Erase, pad = i16(pad), flag = false})
		}
		spsc_push(&inp.engine.q_input, Engine_Event{kind = .Release, pad = i16(pad)})
		ui_queue_push(inp.uiq, UI_Event{kind = .Pad_Release, pad = pad, key = ev})
	case .Repeat:
	}
}

@(private = "file")
input_loop :: proc(data: rawptr) {
	inp := (^Input)(data)
	parser: Key_Parser
	items := make([dynamic]Input_Item)
	buf: [4096]u8
	for !sync.atomic_load(&inp.quit) {
		pfd := posix.pollfd{fd = inp.fd, events = {.IN}}
		r := posix.poll(&pfd, 1, 30)
		clear(&items)
		if r > 0 {
			if .HUP in pfd.revents || .ERR in pfd.revents || .NVAL in pfd.revents {
				// terminal went away
				ui_queue_push(inp.uiq, UI_Event{kind = .Key, key = Key_Event{key = 'q', mods = {.Ctrl}}})
				break
			}
			n := posix.read(inp.fd, &buf[0], len(buf))
			t := now_ns()
			if n <= 0 do continue
			inp.reads += 1
			key_parser_feed(&parser, buf[:n], t, &items)
		} else if len(parser.buf) > 0 && !inp.kitty {
			// legacy terminals: a lone ESC after a short pause is the Esc key
			key_parser_feed(&parser, nil, now_ns(), &items, true)
		}
		for &it in items do input_route(inp, &it)
	}
	delete(items)
	delete(parser.buf)
	delete(parser.paste)
}

input_start :: proc(inp: ^Input) {
	inp.thr = thread.create_and_start_with_data(inp, input_loop, context, .High)
}

input_stop :: proc(inp: ^Input) {
	if inp.thr == nil do return
	sync.atomic_store(&inp.quit, true)
	thread.join(inp.thr)
	thread.destroy(inp.thr)
	inp.thr = nil
}

// ---------------------------------------------------------------- MIDI (raw ALSA devices, no extra library)

// note 36 (C1) -> A01 ... note 99 -> D16
MIDI_BASE_NOTE :: 36

Midi_Parser :: struct {
	status: u8,
	data:   [2]u8,
	n:      int,
}

Midi_Msg :: struct {
	kind: enum u8 { None, Note_On, Note_Off },
	note: u8,
	vel:  u8,
}

midi_parse_byte :: proc(p: ^Midi_Parser, b: u8) -> Midi_Msg {
	if b >= 0xF8 do return {} // realtime
	if b >= 0x80 {
		p.status = b >= 0xF0 ? 0 : b
		p.n = 0
		return {}
	}
	if p.status == 0 do return {}
	p.data[p.n] = b
	p.n += 1
	kind := p.status & 0xF0
	need := (kind == 0xC0 || kind == 0xD0) ? 1 : 2
	if p.n < need do return {}
	p.n = 0 // running status
	switch kind {
	case 0x90:
		if p.data[1] == 0 do return Midi_Msg{.Note_Off, p.data[0], 0}
		return Midi_Msg{.Note_On, p.data[0], p.data[1]}
	case 0x80:
		return Midi_Msg{.Note_Off, p.data[0], 0}
	}
	return {}
}

Midi :: struct {
	thr:     ^thread.Thread,
	quit:    bool,
	engine:  ^Engine,
	uiq:     ^UI_Queue,
	devices: int, // devices currently open
}

@(private = "file")
Midi_Dev :: struct {
	path:   string,
	fd:     posix.FD,
	parser: Midi_Parser,
}

@(private = "file")
midi_loop :: proc(data: rawptr) {
	m := (^Midi)(data)
	devs := make([dynamic]Midi_Dev)
	last_scan: i64 = 0
	buf: [256]u8
	for !sync.atomic_load(&m.quit) {
		now := now_ns()
		if now - last_scan > 2_000_000_000 {
			last_scan = now
			infos, err := os.read_all_directory_by_path("/dev/snd", context.temp_allocator)
			if err == nil {
				for fi in infos {
					if !strings.has_prefix(fi.name, "midiC") do continue
					p := strings.concatenate({"/dev/snd/", fi.name})
					known := false
					for d in devs do if d.path == p do known = true
					if known {
						delete(p)
						continue
					}
					fd := posix.open(strings.clone_to_cstring(p, context.temp_allocator), {.NONBLOCK} /* O_RDONLY is 0 */)
					if fd < 0 {
						delete(p)
						continue
					}
					append(&devs, Midi_Dev{path = p, fd = fd})
				}
			}
			sync.atomic_store(&m.devices, len(devs))
			free_all(context.temp_allocator)
		}
		if len(devs) == 0 {
			// nothing to read: sleep in poll on nothing
			posix.poll(nil, 0, 200)
			continue
		}
		pfds := make([]posix.pollfd, len(devs), context.temp_allocator)
		for d, i in devs do pfds[i] = posix.pollfd{fd = d.fd, events = {.IN}}
		r := posix.poll(raw_data(pfds), posix.nfds_t(len(pfds)), 100)
		if r <= 0 do continue
		for i := len(devs) - 1; i >= 0; i -= 1 {
			if .IN not_in pfds[i].revents && .HUP not_in pfds[i].revents && .ERR not_in pfds[i].revents do continue
			n := posix.read(devs[i].fd, &buf[0], len(buf))
			if n <= 0 {
				if .HUP in pfds[i].revents || .ERR in pfds[i].revents {
					posix.close(devs[i].fd)
					delete(devs[i].path)
					ordered_remove(&devs, i)
				}
				continue
			}
			t := now_ns()
			for b in buf[:n] {
				msg := midi_parse_byte(&devs[i].parser, b)
				if msg.kind == .None do continue
				pad := int(msg.note) - MIDI_BASE_NOTE
				if pad < 0 || pad >= NUM_PADS do continue
				if msg.kind == .Note_On {
					engine_send_midi(m.engine, Engine_Event{kind = .Trigger, pad = i16(pad), vel = msg.vel, t_read = t, t_queued = now_ns()})
					ui_queue_push(m.uiq, UI_Event{kind = .Pad_Hit, pad = pad, vel = int(msg.vel), midi = true})
				} else {
					engine_send_midi(m.engine, Engine_Event{kind = .Release, pad = i16(pad)})
					ui_queue_push(m.uiq, UI_Event{kind = .Pad_Release, pad = pad, midi = true})
				}
			}
		}
		free_all(context.temp_allocator)
	}
	for d in devs {
		posix.close(d.fd)
		delete(d.path)
	}
	delete(devs)
}

midi_start :: proc(m: ^Midi) {
	m.thr = thread.create_and_start_with_data(m, midi_loop, context, .High)
}

midi_stop :: proc(m: ^Midi) {
	if m.thr == nil do return
	sync.atomic_store(&m.quit, true)
	thread.join(m.thr)
	thread.destroy(m.thr)
	m.thr = nil
}
