// Control protocol: one JSON object per line over a unix socket.
//   request  {"id":1,"cmd":"pad.set","args":{"pad":"A03","tune":-2}}
//   response {"id":1,"ok":true,"result":{...}}  /  {"id":1,"ok":false,"error":"..."}
//   event    {"event":"pad.hit","data":{...}}     (after "subscribe")
package zzla

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"

// ================================================================ command table (also the MCP tool list)

Ctl_Type :: enum u8 { String, Number, Integer, Boolean, Pad, Strings }

Ctl_Arg :: struct {
	name:     string,
	type:     Ctl_Type,
	desc:     string,
	required: bool,
}

Ctl_Cmd :: struct {
	name: string,
	desc: string,
	args: []Ctl_Arg,
}

CTL_COMMANDS := [?]Ctl_Cmd{
	{"status", "State of the running zzla: kit, pattern, bpm, transport, audio, selection.", nil},
	{"help", "List every command with its arguments (JSON Schema).", nil},
	{"kit.list", "List available kits (built-in basic + ~/.config/zzla/kits/*).", nil},
	{"kit.load", "Load a kit by name, directory or kit.ini path. User samples on pads the kit does not define are kept.", {
		{"kit", .String, "kit name (e.g. basic), directory or kit.ini path", true},
	}},
	{"kit.reload", "Reload the current kit from disk (after editing kit.ini).", nil},
	{"pad.get", "Parameters of one pad, or a summary of all pads that have a sound.", {
		{"pad", .Pad, "A01..D16 (omit for all pads)", false},
	}},
	{"pad.set", "Change pad parameters. Values accept units like '-3dB', '20ms'.", {
		{"pad", .Pad, "A01..D16", true},
		{"gain", .String, "dB, -60..+6", false},
		{"pan", .Number, "-1 (left) .. 1 (right)", false},
		{"tune", .Number, "semitones, -24..24", false},
		{"mode", .String, "oneshot | hold | loop", false},
		{"choke", .Integer, "choke group 0..8 (0 = none)", false},
		{"attack", .String, "ms", false},
		{"release", .String, "ms", false},
		{"reverse", .Boolean, "play backwards", false},
		{"velocity_sens", .Number, "0..1", false},
		{"start", .Integer, "start frame (48 kHz)", false},
		{"end", .Integer, "end frame, -1 = end of sample", false},
		{"name", .String, "display name", false},
		{"role", .String, "kick | snare | hat | clap | low | perc | fx", false},
	}},
	{"pad.trigger", "Play a pad now (like hitting its key).", {
		{"pad", .Pad, "A01..D16", true},
		{"vel", .Integer, "velocity 1..127 (default 100)", false},
	}},
	{"pad.assign", "Put a sound on a pad: an audio file (wav/mp3/flac) or a copy of another pad.", {
		{"pad", .Pad, "target pad A01..D16", true},
		{"file", .String, "audio file path", false},
		{"from", .Pad, "copy the sound and parameters of this pad", false},
	}},
	{"transport.play", "Start the sequencer.", nil},
	{"transport.stop", "Stop the sequencer (also ends recording).", nil},
	{"transport.bpm", "Set the tempo of the current pattern.", {
		{"bpm", .Number, "40..240", true},
	}},
	{"transport.swing", "Set swing of the current pattern (applies to 1/16 offbeats).", {
		{"swing", .Number, "50..75 (%)", true},
	}},
	{"transport.record", "Turn sequencer overdub recording on/off (starts playback with a count-in).", {
		{"on", .Boolean, "true / false (omit to toggle)", false},
	}},
	{"transport.metronome", "Metronome on/off.", {
		{"on", .Boolean, "true / false (omit to toggle)", false},
	}},
	{"pattern.get", "Pattern in the zzla text format (see `zzla guide`).", {
		{"pattern", .Integer, "1..16 (default: current)", false},
	}},
	{"pattern.set", "Replace a pattern with text in the zzla pattern format. Undoable in the TUI.", {
		{"text", .String, "pattern text (CLI: text=@file.pat reads a file)", true},
		{"pattern", .Integer, "1..16 (default: current)", false},
	}},
	{"pattern.select", "Switch to another pattern.", {
		{"pattern", .Integer, "1..16", true},
	}},
	{"pattern.clear", "Remove notes from a pattern (all, or only one pad's).", {
		{"pattern", .Integer, "1..16 (default: current)", false},
		{"pad", .Pad, "only this pad", false},
	}},
	{"sample.load", "Load an audio file onto a pad (silence trimmed).", {
		{"file", .String, "wav / mp3 / flac path", true},
		{"pad", .Pad, "target pad (default: selected)", false},
	}},
	{"sample.record", "Record from the selected input source onto a pad. Starts when sound crosses the threshold.", {
		{"action", .String, "start | stop | cancel", true},
		{"pad", .Pad, "target pad (default: selected)", false},
	}},
	{"sample.slice", "Cut a pad's sound into pieces on the following pads.", {
		{"pad", .Pad, "source pad (default: selected)", false},
		{"count", .Integer, "equal slices: 2, 4, 8 or 16", false},
		{"transients", .Boolean, "cut at detected hits instead", false},
		{"sensitivity", .Number, "0..1 for transient detection (default 0.5)", false},
	}},
	{"project.save", "Save the project (pads, user samples, patterns).", nil},
	{"render", "Render the current pattern with the current pads to a WAV file.", {
		{"out", .String, "output path (default: <project>/renders/...)", false},
		{"loops", .Number, "how many times to play the pattern (default 2)", false},
	}},
	{"ui.view", "Switch the TUI view.", {
		{"view", .String, "pads | sample | seq | kits | settings", true},
	}},
	{"subscribe", "Receive events on this connection: pad.hit, transport, pattern.changed, pad.changed, kit.loaded, sample.record.", {
		{"events", .Strings, "event names (omit for all)", false},
	}},
}

ctl_find :: proc(name: string) -> ^Ctl_Cmd {
	for &c in CTL_COMMANDS {
		if c.name == name {
			return &c
		}
	}
	return nil
}

ctl_type_schema :: proc(b: ^strings.Builder, a: Ctl_Arg) {
	switch a.type {
	case .String, .Pad: strings.write_string(b, `{"type":"string"`)
	case .Number: strings.write_string(b, `{"type":"number"`)
	case .Integer: strings.write_string(b, `{"type":"integer"`)
	case .Boolean: strings.write_string(b, `{"type":"boolean"`)
	case .Strings: strings.write_string(b, `{"type":"array","items":{"type":"string"}`)
	}
	strings.write_string(b, `,"description":`)
	json_escape(b, a.desc)
	strings.write_byte(b, '}')
}

ctl_schema :: proc(b: ^strings.Builder, c: ^Ctl_Cmd) {
	strings.write_string(b, `{"type":"object","properties":{`)
	for a, i in c.args {
		if i > 0 do strings.write_byte(b, ',')
		json_escape(b, a.name)
		strings.write_byte(b, ':')
		ctl_type_schema(b, a)
	}
	strings.write_string(b, `},"required":[`)
	n := 0
	for a in c.args {
		if !a.required do continue
		if n > 0 do strings.write_byte(b, ',')
		json_escape(b, a.name)
		n += 1
	}
	strings.write_string(b, "]}")
}

// ================================================================ server

Ctl_Client :: struct {
	fd:   posix.FD,
	id:   u64,
	rbuf: [dynamic]u8,
	subs: [dynamic]string, // "*" = everything
	dead: bool,
}

Ctl_Request :: struct {
	client: u64,
	line:   string,
}

Control_Server :: struct {
	running:   bool,
	path:      string,
	link:      string,
	listen_fd: posix.FD,
	thr:       ^thread.Thread,
	quit:      bool,
	lock:      sync.Mutex,
	clients:   [dynamic]^Ctl_Client,
	reqs:      [dynamic]Ctl_Request,
	next_id:   u64,
	wake:      ^sync.Sema,
}

@(private = "file")
make_sockaddr :: proc(path: string) -> (addr: posix.sockaddr_un, ok: bool) {
	if len(path) >= len(addr.sun_path) do return addr, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	return addr, true
}

// removes sockets of zzla instances that are gone
@(private = "file")
clean_stale_sockets :: proc(dir: string) {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for fi in infos {
		if !strings.has_suffix(fi.name, ".sock") do continue
		pid, ok := strconv.parse_int(strings.trim_suffix(fi.name, ".sock"))
		if !ok do continue
		if posix.kill(posix.pid_t(pid), posix.Signal(0)) != .OK && posix.errno() == .ESRCH {
			posix.unlink(strings.clone_to_cstring(path_join(dir, fi.name, allocator = context.temp_allocator), context.temp_allocator))
		}
	}
}

control_start :: proc(ctl: ^Control_Server, app: ^App) {
	dir := runtime_dir()
	if !ensure_dir(dir) {
		toastf(app, tr("Cannot create the control socket: %s", "控制 socket 無法建立：%s"), dir)
		return
	}
	posix.chmod(strings.clone_to_cstring(dir, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
	clean_stale_sockets(dir)
	ctl.path = path_join(dir, fmt.tprintf("%d.sock", posix.getpid()))
	ctl.link = path_join(dir, "current")
	addr, aok := make_sockaddr(ctl.path)
	if !aok do return
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return
	cpath := strings.clone_to_cstring(ctl.path, context.temp_allocator)
	posix.unlink(cpath)
	old := posix.umask({.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH})
	r := posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr)))
	posix.umask(old)
	if r != .OK {
		posix.close(fd)
		toastf(app, tr("Cannot bind the control socket: %s", "控制 socket 無法繫結：%s"), ctl.path)
		return
	}
	posix.chmod(cpath, {.IRUSR, .IWUSR})
	if posix.listen(fd, 8) != .OK {
		posix.close(fd)
		return
	}
	clink := strings.clone_to_cstring(ctl.link, context.temp_allocator)
	posix.unlink(clink)
	posix.symlink(cpath, clink)
	ctl.listen_fd = fd
	ctl.wake = &app.uiq.wake
	ctl.running = true
	ctl.thr = thread.create_and_start_with_data(ctl, control_thread, context)
}

control_stop :: proc(ctl: ^Control_Server) {
	if !ctl.running do return
	sync.atomic_store(&ctl.quit, true)
	thread.join(ctl.thr)
	thread.destroy(ctl.thr)
	posix.close(ctl.listen_fd)
	for cl in ctl.clients {
		posix.close(cl.fd)
		delete(cl.rbuf)
		for s in cl.subs do delete(s)
		delete(cl.subs)
		free(cl)
	}
	clear(&ctl.clients)
	cpath := strings.clone_to_cstring(ctl.path, context.temp_allocator)
	posix.unlink(cpath)
	// drop `current` if it still points at us
	buf: [512]u8
	n := posix.readlink(strings.clone_to_cstring(ctl.link, context.temp_allocator), &buf[0], len(buf))
	if n > 0 && string(buf[:n]) == ctl.path do posix.unlink(strings.clone_to_cstring(ctl.link, context.temp_allocator))
	ctl.running = false
}

@(private = "file")
control_thread :: proc(data: rawptr) {
	ctl := (^Control_Server)(data)
	pfds := make([dynamic]posix.pollfd)
	ids := make([dynamic]u64)
	defer delete(pfds)
	defer delete(ids)
	buf: [8192]u8
	for !sync.atomic_load(&ctl.quit) {
		clear(&pfds)
		clear(&ids)
		append(&pfds, posix.pollfd{fd = ctl.listen_fd, events = {.IN}})
		append(&ids, 0)
		sync.mutex_lock(&ctl.lock)
		// reap dead clients
		for i := len(ctl.clients) - 1; i >= 0; i -= 1 {
			cl := ctl.clients[i]
			if !cl.dead do continue
			posix.close(cl.fd)
			delete(cl.rbuf)
			for s in cl.subs do delete(s)
			delete(cl.subs)
			free(cl)
			ordered_remove(&ctl.clients, i)
		}
		for cl in ctl.clients {
			append(&pfds, posix.pollfd{fd = cl.fd, events = {.IN}})
			append(&ids, cl.id)
		}
		sync.mutex_unlock(&ctl.lock)
		r := posix.poll(raw_data(pfds), posix.nfds_t(len(pfds)), 200)
		if r <= 0 do continue
		if .IN in pfds[0].revents {
			cfd := posix.accept(ctl.listen_fd, nil, nil)
			if cfd >= 0 {
				tv := posix.timeval{tv_sec = 0, tv_usec = 300_000}
				posix.setsockopt(cfd, posix.SOL_SOCKET, .SNDTIMEO, &tv, posix.socklen_t(size_of(tv)))
				cl := new(Ctl_Client)
				cl.fd = cfd
				sync.mutex_lock(&ctl.lock)
				ctl.next_id += 1
				cl.id = ctl.next_id
				append(&ctl.clients, cl)
				sync.mutex_unlock(&ctl.lock)
			}
		}
		for i in 1 ..< len(pfds) {
			if pfds[i].revents == {} do continue
			n := posix.recv(pfds[i].fd, &buf[0], len(buf), {})
			sync.mutex_lock(&ctl.lock)
			cl: ^Ctl_Client
			for c in ctl.clients {
				if c.id == ids[i] {
					cl = c
				}
			}
			if cl == nil {
				sync.mutex_unlock(&ctl.lock)
				continue
			}
			if n <= 0 {
				cl.dead = true
				sync.mutex_unlock(&ctl.lock)
				continue
			}
			append(&cl.rbuf, ..buf[:n])
			got := false
			for {
				nl := -1
				for b, j in cl.rbuf {
					if b == '\n' {
						nl = j
						break
					}
				}
				if nl < 0 do break
				line := strings.trim_space(string(cl.rbuf[:nl]))
				if line != "" {
					append(&ctl.reqs, Ctl_Request{cl.id, strings.clone(line)})
					got = true
				}
				remove_range(&cl.rbuf, 0, nl + 1)
			}
			if len(cl.rbuf) > 4 << 20 do cl.dead = true // runaway client
			sync.mutex_unlock(&ctl.lock)
			if got && ctl.wake != nil do sync.sema_post(ctl.wake)
		}
	}
}

@(private = "file")
client_send_locked :: proc(cl: ^Ctl_Client, data: string) {
	if cl.dead do return
	off := 0
	for off < len(data) {
		rem := len(data) - off
		n := posix.send(cl.fd, raw_data(data[off:]), c.size_t(rem), {.NOSIGNAL})
		if n <= 0 {
			cl.dead = true
			return
		}
		off += int(n)
	}
}

control_poll :: proc(ctl: ^Control_Server, app: ^App) {
	if !ctl.running do return
	sync.mutex_lock(&ctl.lock)
	if len(ctl.reqs) == 0 {
		sync.mutex_unlock(&ctl.lock)
		return
	}
	reqs := ctl.reqs
	ctl.reqs = make([dynamic]Ctl_Request)
	sync.mutex_unlock(&ctl.lock)
	defer {
		for r in reqs do delete(r.line)
		delete(reqs)
	}
	for r in reqs {
		resp := ctl_handle_line(app, r.client, r.line)
		sync.mutex_lock(&ctl.lock)
		for cl in ctl.clients {
			if cl.id == r.client {
				client_send_locked(cl, resp)
			}
		}
		sync.mutex_unlock(&ctl.lock)
	}
	app.need_draw = true
}

control_event :: proc(ctl: ^Control_Server, name: string, data: string) {
	if !ctl.running do return
	line := ""
	sync.mutex_lock(&ctl.lock)
	defer sync.mutex_unlock(&ctl.lock)
	for cl in ctl.clients {
		want := false
		for s in cl.subs {
			if s == "*" || s == name {
				want = true
			}
		}
		if !want do continue
		if line == "" {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, `{"event":`)
			json_escape(&b, name)
			strings.write_string(&b, `,"data":`)
			strings.write_string(&b, data != "" ? data : "{}")
			strings.write_string(&b, "}\n")
			line = strings.to_string(b)
		}
		client_send_locked(cl, line)
	}
}

// ================================================================ request handling

@(private = "file")
write_json_value :: proc(b: ^strings.Builder, v: json.Value) {
	#partial switch x in v {
	case json.Integer: fmt.sbprintf(b, "%d", x)
	case json.Float: fmt.sbprintf(b, "%v", x)
	case json.String: json_escape(b, string(x))
	case json.Boolean: fmt.sbprintf(b, "%v", x)
	case: strings.write_string(b, "null")
	}
}

ctl_handle_line :: proc(app: ^App, client: u64, line: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	v, err := json.parse_string(line, .JSON, true, context.temp_allocator)
	if err != .None {
		fmt.sbprintf(&b, "{{\"id\":null,\"ok\":false,\"error\":\"invalid JSON (%v)\"}}\n", err)
		return strings.to_string(b)
	}
	obj, is_obj := v.(json.Object)
	if !is_obj {
		strings.write_string(&b, "{\"id\":null,\"ok\":false,\"error\":\"request must be a JSON object\"}\n")
		return strings.to_string(b)
	}
	id := obj["id"]
	cmd, _ := obj["cmd"].(json.String)
	args, _ := obj["args"].(json.Object)
	res := strings.builder_make(context.temp_allocator)
	e := ctl_exec(app, client, string(cmd), args, &res)
	strings.write_string(&b, `{"id":`)
	write_json_value(&b, id)
	if e != "" {
		strings.write_string(&b, `,"ok":false,"error":`)
		json_escape(&b, e)
	} else {
		strings.write_string(&b, `,"ok":true,"result":`)
		r := strings.to_string(res)
		strings.write_string(&b, r != "" ? r : "{}")
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

// "line 3: …; line 7: …" for the errors (not warnings) in diags.
errors_summary :: proc(diags: []Diag, prefix: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for d in diags {
		if d.warn {
			continue
		}
		if strings.builder_len(b) > 0 {
			strings.write_string(&b, "; ")
		}
		fmt.sbprintf(&b, "%s %d: %s", prefix, d.line, d.msg)
	}
	return strings.to_string(b)
}

// ---- argument helpers

arg_value :: proc(args: json.Object, k: string) -> (json.Value, bool) {
	if args == nil do return nil, false
	v, ok := args[k]
	if !ok do return nil, false
	if _, null := v.(json.Null); null do return nil, false
	return v, true
}

arg_string :: proc(args: json.Object, k: string) -> (string, bool) {
	v, ok := arg_value(args, k)
	if !ok do return "", false
	#partial switch x in v {
	case json.String: return string(x), true
	case json.Integer: return fmt.tprintf("%d", x), true
	case json.Float: return fmt.tprintf("%v", x), true
	case json.Boolean: return x ? "true" : "false", true
	}
	return "", false
}

arg_number :: proc(args: json.Object, k: string) -> (f64, bool) {
	v, ok := arg_value(args, k)
	if !ok do return 0, false
	#partial switch x in v {
	case json.Integer: return f64(x), true
	case json.Float: return f64(x), true
	case json.String:
		f, fok := parse_plain(string(x))
		return f64(f), fok
	}
	return 0, false
}

arg_bool :: proc(args: json.Object, k: string) -> (bool, bool) {
	v, ok := arg_value(args, k)
	if !ok do return false, false
	#partial switch x in v {
	case json.Boolean: return bool(x), true
	case json.Integer: return x != 0, true
	case json.String: return parse_bool(string(x))
	}
	return false, false
}

// "A03" or 1..64
arg_pad :: proc(args: json.Object, k: string) -> (idx: int, present: bool, err: string) {
	v, ok := arg_value(args, k)
	if !ok do return 0, false, ""
	#partial switch x in v {
	case json.Integer:
		if x >= 1 && x <= NUM_PADS do return int(x) - 1, true, ""
	case json.String:
		if i, pok := parse_pad_id(string(x)); pok do return i, true, ""
	}
	return 0, true, fmt.tprintf("'%s' must be a pad id A01..D16", k)
}

pad_json :: proc(app: ^App, b: ^strings.Builder, i: int, full: bool) {
	p := &app.pads[i]
	strings.write_string(b, `{"pad":`)
	json_escape(b, pad_id(i))
	strings.write_string(b, `,"name":`)
	json_escape(b, p.name)
	fmt.sbprintf(b, `,"role":"%s","empty":%v`, role_name(p.role), p.sample == nil)
	if p.sample != nil {
		lo, hi := pad_sample_range(p)
		fmt.sbprintf(b, `,"seconds":%.4f,"user":%v`, f64(hi - lo) / SAMPLE_RATE, p.user)
	}
	if full {
		pp := p.params
		fmt.sbprintf(b, `,"gain":%.2f,"pan":%.3f,"tune":%.3f,"mode":"%s","choke":%d,"attack":%.1f,"release":%.1f,"reverse":%v,"velocity_sens":%.2f,"start":%d,"end":%d`,
			pp.gain_db, pp.pan, pp.tune, pad_mode_name(pp.mode), pp.choke, pp.attack_ms, pp.release_ms, pp.reverse, pp.vel_sens, pp.start, pp.end)
		if p.sample != nil do fmt.sbprintf(b, `,"frames":%d`, p.sample.frames)
		if p.saved_path != "" {
			strings.write_string(b, `,"file":`)
			json_escape(b, p.saved_path)
		}
	}
	strings.write_byte(b, '}')
}

@(private = "file")
pattern_index_arg :: proc(app: ^App, args: json.Object) -> (int, string) {
	if n, ok := arg_number(args, "pattern"); ok {
		if n < 1 || n > MAX_PATTERNS do return 0, "pattern must be 1..16"
		return int(n) - 1, ""
	}
	return app.cur_pat, ""
}

ctl_exec :: proc(app: ^App, client: u64, cmd: string, args: json.Object, b: ^strings.Builder) -> string {
	c := ctl_find(cmd)
	if c == nil do return fmt.tprintf("unknown command '%s' (try help)", cmd)
	for a in c.args {
		if !a.required do continue
		if _, ok := arg_value(args, a.name); !ok do return fmt.tprintf("%s: missing argument '%s'", cmd, a.name)
	}
	switch cmd {
	case "status":
		p := cur_pattern(app)
		fmt.sbprintf(b, `{{"version":"%s","pid":%d,"project":`, VERSION, posix.getpid())
		json_escape(b, app.project_dir)
		strings.write_string(b, `,"kit":`)
		json_escape(b, app.kit.name)
		fmt.sbprintf(b, `,"bank":"%c","selected":"%s","view":"%s","playing":%v,"recording":%v,"sample_recording":"%v"`,
			'A' + app.bank, pad_id(app.selected), strings.to_lower(VIEW_NAMES[app.view], context.temp_allocator), app.playing, app.rec, app.rec_state)
		fmt.sbprintf(b, `,"pattern":%d,"bpm":%v,"swing":%v,"bars":%d,"notes":%d,"metronome":%v,"quantize":"%s","dirty":%v`,
			app.cur_pat + 1, p.bpm, p.swing, p.bars, len(p.notes), app.metro, quantize_name(app.cfg.quantize), app.dirty)
		tick := engine_tick(app.engine)
		fmt.sbprintf(b, `,"position_ticks":%.1f,"ppqn":%d`, tick, PPQN)
		fmt.sbprintf(b, `,"audio":{{"open":%v,"backend":"%s","period":%d,"buffer_ms":%.2f}}`,
			app.audio.open, app.audio.backend, app.audio.period, f64(app.audio.period) * 1000 / SAMPLE_RATE)
		fmt.sbprintf(b, `,"keymap":"%s","headless":%v}}`, app.keymap.preset, app.headless)
	case "help":
		strings.write_string(b, `{"commands":[`)
		for &cc, i in CTL_COMMANDS {
			if i > 0 do strings.write_byte(b, ',')
			strings.write_string(b, `{"name":`)
			json_escape(b, cc.name)
			strings.write_string(b, `,"description":`)
			json_escape(b, cc.desc)
			strings.write_string(b, `,"args":`)
			ctl_schema(b, &cc)
			strings.write_byte(b, '}')
		}
		strings.write_string(b, "]}")
	case "kit.list":
		refs := kit_list(context.temp_allocator)
		strings.write_string(b, `{"kits":[`)
		for r, i in refs {
			if i > 0 do strings.write_byte(b, ',')
			strings.write_string(b, `{"name":`)
			json_escape(b, r.name)
			strings.write_string(b, `,"path":`)
			json_escape(b, r.builtin ? "builtin" : r.path)
			fmt.sbprintf(b, `,"loaded":%v}`, r.builtin == app.kit_ref.builtin && r.name == app.kit_ref.name)
		}
		strings.write_string(b, "]}")
	case "kit.load", "kit.reload":
		name := ""
		if cmd == "kit.load" {
			name, _ = arg_string(args, "kit")
		} else {
			name = app.kit_ref.builtin ? BUILTIN_KIT_NAME : app.kit_ref.path
		}
		ref, ok := kit_resolve(name)
		if !ok do return fmt.tprintf("kit '%s' not found", name)
		diags := make([dynamic]Diag, context.temp_allocator)
		if k, kok := kit_load_ref(ref, &diags); !kok {
			return errors_summary(diags[:], "kit.ini line")
		} else {
			kit_destroy(&k)
		}
		if !load_kit(app, ref) do return "kit failed to load"
		strings.write_string(b, `{"kit":`)
		json_escape(b, app.kit.name)
		strings.write_byte(b, '}')
	case "pad.get":
		idx, has, perr := arg_pad(args, "pad")
		if perr != "" do return perr
		if has {
			pad_json(app, b, idx, true)
		} else {
			strings.write_string(b, `{"pads":[`)
			n := 0
			for i in 0 ..< NUM_PADS {
				if app.pads[i].sample == nil do continue
				if n > 0 do strings.write_byte(b, ',')
				pad_json(app, b, i, false)
				n += 1
			}
			strings.write_string(b, "]}")
		}
	case "pad.set":
		idx, _, perr := arg_pad(args, "pad")
		if perr != "" do return perr
		p := &app.pads[idx]
		if p.sample == nil do return fmt.tprintf("%s is empty", pad_id(idx))
		np := p.params
		changed := false
		for a in c.args {
			if a.name == "pad" || a.name == "name" || a.name == "role" do continue
			val, has := arg_string(args, a.name)
			if !has do continue
			known, perr2 := pad_param_set(&np, a.name, val)
			if !known || perr2 != "" do return fmt.tprintf("%s: %s", a.name, perr2 != "" ? perr2 : "unknown")
			changed = true
		}
		// keep start/end sane
		if p.sample != nil {
			np.start = clamp(np.start, 0, i32(max(p.sample.frames - 64, 0)))
			if np.end >= 0 do np.end = clamp(np.end, np.start + 64, i32(p.sample.frames))
		}
		name, has_name := arg_string(args, "name")
		role_s, has_role := arg_string(args, "role")
		push_undo_pad(app, idx, "ctl pad.set")
		if has_name {
			delete(p.name)
			p.name = strings.clone(name)
		}
		if has_role {
			r, rok := role_from_string(role_s)
			if !rok do return fmt.tprintf("unknown role '%s'", role_s)
			p.role = r
		}
		if changed {
			p.params = np
			sync_pad(app, idx)
		}
		app.dirty = true
		pad_json(app, b, idx, true)
	case "pad.trigger":
		idx, _, perr := arg_pad(args, "pad")
		if perr != "" do return perr
		vel := 100
		if v, ok := arg_number(args, "vel"); ok do vel = clamp(int(v), 1, 127)
		trigger_pad_ui(app, idx, vel)
		fmt.sbprintf(b, `{{"pad":"%s","vel":%d,"empty":%v}}`, pad_id(idx), vel, app.pads[idx].sample == nil)
	case "pad.assign", "sample.load":
		idx := app.selected
		if i, has, perr := arg_pad(args, "pad"); perr != "" {
			return perr
		} else if has {
			idx = i
		}
		if file, has := arg_string(args, "file"); has {
			path := expand_home(file)
			if !os.is_file(path) do return fmt.tprintf("file not found: %s", path)
			if !import_file(app, path, idx) do return fmt.tprintf("cannot decode %s", path)
		} else if from, fhas, ferr := arg_pad(args, "from"); fhas {
			if ferr != "" do return ferr
			src := &app.pads[from]
			if src.sample == nil do return fmt.tprintf("%s is empty", pad_id(from))
			assign_user_sample(app, idx, sample_clone(src.sample), src.name, tr("Copy pad", "複製墊子"))
			app.pads[idx].params = src.params
			app.pads[idx].role = src.role
			sync_pad(app, idx)
		} else {
			return "give 'file' or 'from'"
		}
		pad_json(app, b, idx, true)
	case "transport.play":
		transport_play(app)
		strings.write_string(b, `{"playing":true}`)
	case "transport.stop":
		transport_stop(app)
		strings.write_string(b, `{"playing":false}`)
	case "transport.bpm":
		v, ok := arg_number(args, "bpm")
		if !ok || v < 40 || v > 240 do return "bpm must be 40..240"
		set_bpm(app, f32(v))
		fmt.sbprintf(b, `{{"bpm":%v}}`, cur_pattern(app).bpm)
	case "transport.swing":
		v, ok := arg_number(args, "swing")
		if !ok || v < 50 || v > 75 do return "swing must be 50..75"
		set_swing(app, f32(v))
		fmt.sbprintf(b, `{{"swing":%v}}`, cur_pattern(app).swing)
	case "transport.record":
		on, has := arg_bool(args, "on")
		if !has do on = !app.rec
		if on != app.rec do toggle_seq_record(app)
		fmt.sbprintf(b, `{{"recording":%v,"playing":%v}}`, app.rec, app.playing)
	case "transport.metronome":
		on, has := arg_bool(args, "on")
		if !has do on = !app.metro
		set_metronome(app, on)
		fmt.sbprintf(b, `{{"metronome":%v}}`, app.metro)
	case "pattern.get":
		pi, perr := pattern_index_arg(app, args)
		if perr != "" do return perr
		p := &app.patterns[pi]
		fmt.sbprintf(b, `{{"pattern":%d,"bpm":%v,"swing":%v,"bars":%d,"notes":%d,"text":`, pi + 1, p.bpm, p.swing, p.bars, len(p.notes))
		json_escape(b, pattern_write(p, context.temp_allocator))
		strings.write_byte(b, '}')
	case "pattern.set":
		pi, perr := pattern_index_arg(app, args)
		if perr != "" do return perr
		text, _ := arg_string(args, "text")
		diags := make([dynamic]Diag, context.temp_allocator)
		np, ok := pattern_parse(text, &diags)
		if !ok {
			return errors_summary(diags[:], "line")
		}
		push_undo_pattern(app, pi, app.patterns[pi], "ctl pattern.set")
		app.patterns[pi] = np
		if pi == app.cur_pat {
			sync_pattern(app)
			sync_transport(app)
		}
		app.dirty = true
		control_event(&app.ctl, "pattern.changed", fmt.tprintf(`{{"pattern":%d}}`, pi + 1))
		fmt.sbprintf(b, `{{"pattern":%d,"notes":%d,"bars":%d,"bpm":%v,"warnings":%d}}`, pi + 1, len(np.notes), np.bars, np.bpm, len(diags))
	case "pattern.select":
		pi, perr := pattern_index_arg(app, args)
		if perr != "" do return perr
		select_pattern(app, pi)
		fmt.sbprintf(b, `{{"pattern":%d,"notes":%d}}`, pi + 1, len(cur_pattern(app).notes))
	case "pattern.clear":
		pi, perr := pattern_index_arg(app, args)
		if perr != "" do return perr
		p := &app.patterns[pi]
		snap := pattern_clone(p)
		removed := 0
		if pad, has, padErr := arg_pad(args, "pad"); padErr != "" {
			pattern_destroy(&snap)
			return padErr
		} else if has {
			removed = pattern_remove_range(p, pad, 0, pattern_length(p))
		} else {
			removed = len(p.notes)
			clear(&p.notes)
		}
		if removed > 0 {
			push_undo_pattern(app, pi, snap, "ctl pattern.clear")
			if pi == app.cur_pat do sync_pattern(app)
			app.dirty = true
		} else {
			pattern_destroy(&snap)
		}
		fmt.sbprintf(b, `{{"removed":%d}}`, removed)
	case "sample.record":
		action, _ := arg_string(args, "action")
		if i, has, perr := arg_pad(args, "pad"); perr != "" {
			return perr
		} else if has {
			select_pad(app, i)
		}
		switch action {
		case "start":
			if app.rec_state != .Idle do return "already recording"
			sample_record_toggle(app)
			if app.rec_state == .Idle do return "could not open the input device"
		case "stop":
			if app.rec_state == .Idle do return "not recording"
			sample_record_stop(app)
		case "cancel":
			if app.rec_state != .Idle do cancel_sample_recording(app)
		case:
			return "action must be start, stop or cancel"
		}
		fmt.sbprintf(b, `{{"state":"%v","pad":"%s","source":`, app.rec_state, pad_id(app.selected))
		json_escape(b, rec_source_name(app))
		strings.write_byte(b, '}')
	case "sample.slice":
		idx := app.selected
		if i, has, perr := arg_pad(args, "pad"); perr != "" {
			return perr
		} else if has {
			idx = i
		}
		if app.pads[idx].sample == nil do return fmt.tprintf("%s is empty", pad_id(idx))
		tr, _ := arg_bool(args, "transients")
		count := 4
		if n, ok := arg_number(args, "count"); ok do count = int(n)
		if !tr && count != 2 && count != 4 && count != 8 && count != 16 do return "count must be 2, 4, 8 or 16"
		sens := 0.5
		if s, ok := arg_number(args, "sensitivity"); ok do sens = clamp(s, 0, 1)
		n := slice_pad(app, idx, count, tr, f32(sens))
		fmt.sbprintf(b, `{{"slices":%d,"first":"%s"}}`, n, pad_id(idx))
	case "project.save":
		if !project_save(app) do return "save failed"
		strings.write_string(b, `{"project":`)
		json_escape(b, app.project_dir)
		strings.write_byte(b, '}')
	case "render":
		out, _ := arg_string(args, "out")
		loops := 2.0
		if l, ok := arg_number(args, "loops"); ok do loops = clamp(l, 0.25, 64)
		path, ok := project_render(app, expand_home(out), loops)
		if !ok do return fmt.tprintf("cannot write %s", path)
		strings.write_string(b, `{"out":`)
		json_escape(b, path)
		strings.write_byte(b, '}')
	case "ui.view":
		vs, _ := arg_string(args, "view")
		found := false
		for v in View {
			if strings.equal_fold(VIEW_NAMES[v], vs) {
				app.view = v
				found = true
			}
		}
		if !found do return "view must be pads, sample, seq, kits or settings"
		if app.view == .Kits do refresh_kits(app)
		fmt.sbprintf(b, `{{"view":"%s"}}`, strings.to_lower(VIEW_NAMES[app.view], context.temp_allocator))
	case "subscribe":
		ctl := &app.ctl
		sync.mutex_lock(&ctl.lock)
		for cl in ctl.clients {
			if cl.id != client do continue
			for s in cl.subs do delete(s)
			clear(&cl.subs)
			if v, ok := arg_value(args, "events"); ok {
				if arr, aok := v.(json.Array); aok {
					for e in arr {
						if s, sok := e.(json.String); sok {
							append(&cl.subs, strings.clone(string(s)))
						}
					}
				} else if s, sok := v.(json.String); sok {
					for part in strings.split(string(s), ",", context.temp_allocator) do append(&cl.subs, strings.clone(strings.trim_space(part)))
				}
			}
			if len(cl.subs) == 0 do append(&cl.subs, strings.clone("*"))
		}
		sync.mutex_unlock(&ctl.lock)
		strings.write_string(b, `{"subscribed":true}`)
	case:
		return fmt.tprintf("command '%s' is not implemented", cmd)
	}
	return ""
}

// ================================================================ client: zzla ctl

ctl_socket_path :: proc(a: ^Args) -> string {
	if p, ok := arg_flag(a, "--sock", "-s"); ok do return p
	if p := os.get_env("ZZLA_SOCK", context.temp_allocator); p != "" do return p
	return path_join(runtime_dir(), "current", allocator = context.temp_allocator)
}

ctl_connect :: proc(path: string) -> (posix.FD, bool) {
	addr, ok := make_sockaddr(path)
	if !ok do return -1, false
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return -1, false
	if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		posix.close(fd)
		return -1, false
	}
	return fd, true
}

ctl_send_all :: proc(fd: posix.FD, data: string) -> bool {
	off := 0
	for off < len(data) {
		rem := len(data) - off
		n := posix.send(fd, raw_data(data[off:]), c.size_t(rem), {.NOSIGNAL})
		if n <= 0 do return false
		off += int(n)
	}
	return true
}

// reads one line (blocking)
ctl_read_line :: proc(fd: posix.FD, carry: ^[dynamic]u8) -> (string, bool) {
	buf: [8192]u8
	for {
		for b, i in carry {
			if b == '\n' {
				line := strings.clone(string(carry[:i]), context.temp_allocator)
				remove_range(carry, 0, i + 1)
				return line, true
			}
		}
		n := posix.recv(fd, &buf[0], len(buf), {})
		if n <= 0 do return "", false
		append(carry, ..buf[:n])
	}
}

// one request -> raw response line ("" + false when zzla is not running)
ctl_request :: proc(sock: string, cmd: string, args_json: string) -> (string, bool) {
	fd, ok := ctl_connect(sock)
	if !ok do return "", false
	defer posix.close(fd)
	req := fmt.tprintf("{{\"id\":1,\"cmd\":\"%s\",\"args\":%s}}\n", cmd, args_json != "" ? args_json : "{}")
	if !ctl_send_all(fd, req) do return "", false
	carry := make([dynamic]u8, context.temp_allocator)
	return ctl_read_line(fd, &carry)
}

// builds the args object from `key=value` / positional words
ctl_args_json :: proc(c: ^Ctl_Cmd, words: []string) -> (string, string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '{')
	n := 0
	pos := 0
	for w in words {
		key, val: string
		if eq := strings.index_byte(w, '='); eq > 0 {
			key = w[:eq]
			val = w[eq + 1:]
		} else {
			if c == nil || pos >= len(c.args) do return "", fmt.tprintf("unexpected argument '%s'", w)
			key = c.args[pos].name
			val = w
			pos += 1
		}
		typ := Ctl_Type.String
		known := false
		if c != nil {
			for a in c.args {
				if a.name == key {
					typ = a.type
					known = true
				}
			}
		}
		if strings.has_prefix(val, "@") {
			txt, rok := read_file(val[1:], context.temp_allocator)
			if !rok do return "", fmt.tprintf("cannot read %s", val[1:])
			val = txt
			typ = .String
		} else if val == "-" && (key == "text") {
			data, rerr := os.read_entire_file_from_file(os.stdin, context.temp_allocator)
			if rerr != nil do return "", "cannot read stdin"
			val = string(data)
		}
		if n > 0 do strings.write_byte(&b, ',')
		json_escape(&b, key)
		strings.write_byte(&b, ':')
		if !known {
			if _, ok := strconv.parse_f64(val); ok do typ = .Number
			if val == "true" || val == "false" do typ = .Boolean
		}
		switch typ {
		case .Number, .Integer:
			f, ok := strconv.parse_f64(val)
			if !ok do return "", fmt.tprintf("%s must be a number", key)
			if typ == .Integer do fmt.sbprintf(&b, "%d", int(f))
			else do fmt.sbprintf(&b, "%v", f)
		case .Boolean:
			bv, ok := parse_bool(val)
			if !ok do return "", fmt.tprintf("%s must be true/false", key)
			fmt.sbprintf(&b, "%v", bv)
		case .Strings:
			strings.write_byte(&b, '[')
			for part, i in strings.split(val, ",", context.temp_allocator) {
				if i > 0 do strings.write_byte(&b, ',')
				json_escape(&b, strings.trim_space(part))
			}
			strings.write_byte(&b, ']')
		case .String, .Pad:
			json_escape(&b, val)
		}
		n += 1
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b), ""
}

ctl_print_help :: proc() {
	fmt.println("usage: zzla ctl <command> [value ...] [key=value ...] [--json] [--sock path]")
	fmt.println("       zzla ctl watch [event,...]      stream events as JSON lines")
	fmt.println("values: positional values fill the arguments in order; text=@file reads a file; text=- reads stdin\n")
	for &c in CTL_COMMANDS {
		fmt.printf("  %-20s %s\n", c.name, c.desc)
		for a in c.args {
			fmt.printf("  %-20s   %s%s  %s\n", "", a.name, a.required ? "" : "?", fmt.tprintf("(%v) %s", a.type, a.desc))
		}
	}
	fmt.println("\nexamples:\n  zzla ctl status\n  zzla ctl pad.trigger A01 110\n  zzla ctl pad.set A03 tune=-2 gain=-3dB\n  zzla ctl pattern.set text=@groove.pat\n  zzla ctl transport.bpm 92")
}

cmd_ctl :: proc(argv: []string) -> int {
	a := parse_args(argv)
	if len(a.pos) == 0 || a.pos[0] == "help" && len(a.pos) == 1 && !has_flag(&a, "--json") {
		ctl_print_help()
		return len(a.pos) == 0 ? 2 : 0
	}
	sock := ctl_socket_path(&a)
	_, js := arg_flag(&a, "--json")
	cmd := a.pos[0]
	if cmd == "watch" {
		fd, ok := ctl_connect(sock)
		if !ok {
			eprintf("zzla: no running zzla at %s (start `zzla` or `zzla serve`)\n", sock)
			return 1
		}
		defer posix.close(fd)
		evs := "[]"
		if len(a.pos) > 1 {
			b := strings.builder_make(context.temp_allocator)
			strings.write_byte(&b, '[')
			for e, i in strings.split(strings.join(a.pos[1:], ",", context.temp_allocator), ",", context.temp_allocator) {
				if i > 0 do strings.write_byte(&b, ',')
				json_escape(&b, strings.trim_space(e))
			}
			strings.write_byte(&b, ']')
			evs = strings.to_string(b)
		}
		ctl_send_all(fd, fmt.tprintf("{{\"id\":1,\"cmd\":\"subscribe\",\"args\":{{\"events\":%s}}}}\n", evs))
		carry := make([dynamic]u8)
		first := true
		for {
			line, rok := ctl_read_line(fd, &carry)
			if !rok do break
			if first {
				first = false
				continue // the subscribe reply
			}
			fmt.println(line)
			free_all(context.temp_allocator)
		}
		return 0
	}
	c := ctl_find(cmd)
	if c == nil {
		eprintf("zzla: unknown command '%s' (zzla ctl help)\n", cmd)
		return 2
	}
	args, aerr := ctl_args_json(c, a.pos[1:])
	if aerr != "" {
		eprintf("zzla: %s\n", aerr)
		return 2
	}
	resp, ok := ctl_request(sock, cmd, args)
	if !ok {
		eprintf("zzla: no running zzla at %s (start `zzla` or `zzla serve`)\n", sock)
		return 1
	}
	if js {
		fmt.println(resp)
		return strings.contains(resp, `"ok":true`) ? 0 : 1
	}
	v, perr := json.parse_string(resp, .JSON, true, context.temp_allocator)
	obj, is_obj := v.(json.Object)
	if perr != .None || !is_obj {
		fmt.println(resp)
		return 1
	}
	if okv, _ := obj["ok"].(json.Boolean); !okv {
		e, _ := obj["error"].(json.String)
		eprintf("zzla: %s\n", string(e))
		return 1
	}
	res := obj["result"]
	if ro, rok := res.(json.Object); rok {
		if t, tok := ro["text"].(json.String); tok {
			fmt.print(string(t))
			return 0
		}
	}
	out, _ := json.marshal(res, {pretty = true, sort_maps_by_key = true}, context.temp_allocator)
	fmt.println(string(out))
	return 0
}

has_flag :: proc(a: ^Args, name: string) -> bool {
	_, ok := arg_flag(a, name)
	return ok
}
