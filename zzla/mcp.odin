// MCP server on stdio (JSON-RPC 2.0, one message per line).
// It only translates: live tools are the control-socket commands, offline tools
// run this same binary's CLI (`zzla kit check …`), so there is one implementation.
package zzla

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

MCP_PROTOCOL :: "2025-06-18"

Mcp_Tool :: struct {
	name:   string,
	desc:   string,
	schema: string,
}

MCP_OFFLINE_TOOLS := [?]Mcp_Tool{
	{"guide", "The zzla guide for AI: kit recipe syntax, pattern format, role convention, workflow. Read this first.", `{"type":"object","properties":{}}`},
	{"kit_get", "Read a kit's kit.ini text (built-in lofi-basic or a user kit).", `{"type":"object","properties":{"kit":{"type":"string","description":"kit name or path"}},"required":["kit"]}`},
	{"kit_check", "Check kit.ini text (or an existing kit) for errors with line numbers and role-convention warnings. Does not save.", `{"type":"object","properties":{"text":{"type":"string","description":"kit.ini content"},"kit":{"type":"string","description":"or: an existing kit name/path"}}}`},
	{"kit_save", "Save kit.ini text as ~/.config/zzla/kits/<name>/kit.ini after checking it. A running zzla reloads it automatically if it is the loaded kit.", `{"type":"object","properties":{"name":{"type":"string","description":"kit name (directory name)"},"text":{"type":"string","description":"kit.ini content"},"overwrite":{"type":"boolean","description":"replace an existing kit"}},"required":["name","text"]}`},
	{"kit_audition", "Synthesise every pad of a kit, check levels (silent / clipping) and write one WAV with all sounds in a row.", `{"type":"object","properties":{"kit":{"type":"string","description":"kit name or path"},"out":{"type":"string","description":"output WAV path (optional)"}},"required":["kit"]}`},
	{"pattern_check", "Check pattern text (zzla pattern format) and report notes/bars/bpm or errors with line numbers.", `{"type":"object","properties":{"text":{"type":"string","description":"pattern text"}},"required":["text"]}`},
	{"render_pattern", "Render pattern text with a kit to a WAV file offline (no running zzla needed).", `{"type":"object","properties":{"text":{"type":"string","description":"pattern text"},"kit":{"type":"string","description":"kit name or path (default lofi-basic)"},"out":{"type":"string","description":"output WAV path"},"loops":{"type":"number","description":"repeat count (default 1)"}},"required":["text","out"]}`},
	{"analyze", "Analyse a WAV/MP3/FLAC file: length, peak, RMS, DC offset, clipped samples, onset times.", `{"type":"object","properties":{"file":{"type":"string","description":"audio file path"}},"required":["file"]}`},
}

@(private = "file")
g_self_exe: string

@(private = "file")
self_exe :: proc() -> string {
	if g_self_exe != "" do return g_self_exe
	buf: [4096]u8
	n := posix.readlink("/proc/self/exe", &buf[0], len(buf))
	g_self_exe = n > 0 ? strings.clone(string(buf[:n])) : strings.clone(os.args[0])
	return g_self_exe
}

// runs `zzla <args>` and returns stdout (or stderr when it failed)
@(private = "file")
run_self :: proc(args: ..string) -> (out: string, ok: bool) {
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, self_exe())
	append(&cmd, ..args)
	state, stdout, stderr, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	if err != nil do return fmt.tprintf("cannot run zzla: %v", err), false
	so := strings.trim_space(string(stdout))
	se := strings.trim_space(string(stderr))
	ok = state.exit_code == 0
	if !ok && so == "" do return se, false
	if se != "" && !ok do return fmt.tprintf("%s\n%s", so, se), false
	return so, ok
}

@(private = "file")
tmp_file :: proc(name, text: string) -> (string, bool) {
	dir := runtime_dir()
	if !ensure_dir(dir) do return "", false
	p := path_join(dir, fmt.tprintf("mcp-%d-%s", posix.getpid(), name), allocator = context.temp_allocator)
	return p, write_file(p, text)
}

@(private = "file")
mcp_write :: proc(s: string) {
	os.write_string(os.stdout, s)
	os.write_string(os.stdout, "\n")
}

@(private = "file")
mcp_result :: proc(id: json.Value, result: string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	mcp_write_id(&b, id)
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result)
	strings.write_byte(&b, '}')
	mcp_write(strings.to_string(b))
}

@(private = "file")
mcp_error :: proc(id: json.Value, code: int, msg: string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	mcp_write_id(&b, id)
	fmt.sbprintf(&b, `,"error":{{"code":%d,"message":`, code)
	json_escape(&b, msg)
	strings.write_string(&b, "}}")
	mcp_write(strings.to_string(b))
}

@(private = "file")
mcp_write_id :: proc(b: ^strings.Builder, id: json.Value) {
	#partial switch x in id {
	case json.Integer: fmt.sbprintf(b, "%d", x)
	case json.Float: fmt.sbprintf(b, "%v", x)
	case json.String: json_escape(b, string(x))
	case: strings.write_string(b, "null")
	}
}

// tool result: text content + error flag
@(private = "file")
tool_text :: proc(text: string, is_error: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"content":[{"type":"text","text":`)
	json_escape(&b, text)
	fmt.sbprintf(&b, `}],"isError":%v}`, is_error)
	return strings.to_string(b)
}

@(private = "file")
live_tool_name :: proc(cmd: string) -> string {
	n, _ := strings.replace_all(cmd, ".", "_", context.temp_allocator)
	return n
}

@(private = "file")
tools_list_json :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"tools":[`)
	n := 0
	for t in MCP_OFFLINE_TOOLS {
		if n > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, `{"name":`)
		json_escape(&b, t.name)
		strings.write_string(&b, `,"description":`)
		json_escape(&b, t.desc)
		strings.write_string(&b, `,"inputSchema":`)
		strings.write_string(&b, t.schema)
		strings.write_byte(&b, '}')
		n += 1
	}
	for &c in CTL_COMMANDS {
		if c.name == "subscribe" || c.name == "help" do continue
		strings.write_string(&b, `,{"name":`)
		json_escape(&b, live_tool_name(c.name))
		strings.write_string(&b, `,"description":`)
		json_escape(&b, fmt.tprintf("[needs a running zzla] %s", c.desc))
		strings.write_string(&b, `,"inputSchema":`)
		ctl_schema(&b, &c)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b)
}

@(private = "file")
str_arg :: proc(args: json.Object, k: string) -> string {
	s, _ := arg_string(args, k)
	return s
}

@(private = "file")
call_tool :: proc(name: string, args: json.Object) -> string {
	switch name {
	case "guide":
		return tool_text(SKILL_MD, false)
	case "kit_get":
		ref, ok := kit_resolve(str_arg(args, "kit"))
		if !ok do return tool_text(fmt.tprintf("kit '%s' not found", str_arg(args, "kit")), true)
		text, tok := kit_text(ref)
		if !tok do return tool_text("cannot read kit", true)
		return tool_text(text, false)
	case "kit_check":
		target := str_arg(args, "kit")
		text, has_text := arg_string(args, "text")
		if has_text {
			p, ok := tmp_file("kit.ini", text)
			if !ok {
				return tool_text("cannot write temp file", true)
			}
			target = p
		}
		// removed here, at the end of the case: a defer inside the `if` above
		// would delete the file before the check runs
		defer if has_text {
			os.remove(target)
		}
		if target == "" {
			return tool_text("give 'text' or 'kit'", true)
		}
		out, ok := run_self("kit", "check", target, "--json")
		return tool_text(out, !ok)
	case "kit_save":
		kname := strings.trim_space(str_arg(args, "name"))
		text := str_arg(args, "text")
		if kname == "" || strings.contains_any(kname, "/\\") || kname[0] == '.' do return tool_text("bad kit name", true)
		p, ok := tmp_file("kit.ini", text)
		if !ok do return tool_text("cannot write temp file", true)
		out, cok := run_self("kit", "check", p, "--json")
		os.remove(p)
		if !cok do return tool_text(fmt.tprintf("not saved, the kit has errors:\n%s", out), true)
		dir := path_join(kits_dir(), kname, allocator = context.temp_allocator)
		ini := path_join(dir, "kit.ini", allocator = context.temp_allocator)
		ow, _ := arg_bool(args, "overwrite")
		if os.exists(ini) && !ow do return tool_text(fmt.tprintf("%s exists; pass overwrite=true to replace it", ini), true)
		if !ensure_dir(dir) || !write_file(ini, text) do return tool_text(fmt.tprintf("cannot write %s", ini), true)
		return tool_text(fmt.tprintf("saved %s\ncheck: %s\nnext: kit_audition {\"kit\":\"%s\"} to hear and level-check it", ini, out, kname), false)
	case "kit_audition":
		out_path := str_arg(args, "out")
		if out_path == "" do out_path = path_join(runtime_dir(), fmt.tprintf("audition-%s.wav", base_name(str_arg(args, "kit"))), allocator = context.temp_allocator)
		out, ok := run_self("kit", "audition", str_arg(args, "kit"), "-o", out_path, "--json")
		return tool_text(fmt.tprintf("%s\nwav: %s", out, out_path), !ok)
	case "pattern_check":
		p, ok := tmp_file("check.pat", str_arg(args, "text"))
		if !ok do return tool_text("cannot write temp file", true)
		defer os.remove(p)
		out, cok := run_self("pat", "check", p, "--json")
		return tool_text(out, !cok)
	case "render_pattern":
		p, ok := tmp_file("render.pat", str_arg(args, "text"))
		if !ok do return tool_text("cannot write temp file", true)
		defer os.remove(p)
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, "render", p, "-o", expand_home(str_arg(args, "out")), "--json")
		if k := str_arg(args, "kit"); k != "" do append(&cmd, "-k", k)
		if l, lok := arg_number(args, "loops"); lok do append(&cmd, "--loops", fmt.tprintf("%v", l))
		out, rok := run_self(..cmd[:])
		return tool_text(out, !rok)
	case "analyze":
		out, ok := run_self("analyze", expand_home(str_arg(args, "file")), "--json")
		return tool_text(out, !ok)
	}
	// live tools -> control socket
	for &c in CTL_COMMANDS {
		if live_tool_name(c.name) != name do continue
		a := "{}"
		if args != nil {
			m, merr := json.marshal(json.Value(args), {}, context.temp_allocator)
			if merr == nil do a = string(m)
		}
		sock := os.get_env("ZZLA_SOCK", context.temp_allocator)
		if sock == "" do sock = path_join(runtime_dir(), "current", allocator = context.temp_allocator)
		resp, ok := ctl_request(sock, c.name, a)
		if !ok do return tool_text("zzla is not running. Ask the user to open `zzla` in a terminal (or run `zzla serve`), then try again.", true)
		v, perr := json.parse_string(resp, .JSON, true, context.temp_allocator)
		obj, is_obj := v.(json.Object)
		if perr != .None || !is_obj do return tool_text(resp, true)
		if okv, _ := obj["ok"].(json.Boolean); !okv {
			e, _ := obj["error"].(json.String)
			return tool_text(string(e), true)
		}
		res := obj["result"]
		if ro, rok := res.(json.Object); rok {
			if t, tok := ro["text"].(json.String); tok do return tool_text(string(t), false)
		}
		m, _ := json.marshal(res, {pretty = true, sort_maps_by_key = true}, context.temp_allocator)
		return tool_text(string(m), false)
	}
	return ""
}

@(private = "file")
mcp_handle :: proc(line: string) {
	v, err := json.parse_string(line, .JSON, true, context.temp_allocator)
	if err != .None {
		mcp_error(nil, -32700, "parse error")
		return
	}
	msg, is_obj := v.(json.Object)
	if !is_obj {
		mcp_error(nil, -32600, "invalid request")
		return
	}
	method, _ := msg["method"].(json.String)
	id, has_id := msg["id"]
	params, _ := msg["params"].(json.Object)
	if !has_id do return // notification (initialized, cancelled, …)
	switch string(method) {
	case "initialize":
		pv := MCP_PROTOCOL
		if s, ok := params["protocolVersion"].(json.String); ok do pv = string(s)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, `{"protocolVersion":`)
		json_escape(&b, pv)
		fmt.sbprintf(&b, `,"capabilities":{{"tools":{{"listChanged":false}}}},"serverInfo":{{"name":"zzla","version":"%s"}},"instructions":`, VERSION)
		json_escape(&b, "zzla is a terminal sampler / finger-drum app. Call `guide` first. Offline tools (kit_*, pattern_check, render_pattern, analyze) work without the app; the other tools control a running zzla.")
		strings.write_byte(&b, '}')
		mcp_result(id, strings.to_string(b))
	case "ping":
		mcp_result(id, "{}")
	case "tools/list":
		mcp_result(id, tools_list_json())
	case "tools/call":
		name, _ := params["name"].(json.String)
		args, _ := params["arguments"].(json.Object)
		r := call_tool(string(name), args)
		if r == "" {
			mcp_error(id, -32602, fmt.tprintf("unknown tool '%s'", name))
			return
		}
		mcp_result(id, r)
	case "resources/list":
		mcp_result(id, `{"resources":[]}`)
	case "prompts/list":
		mcp_result(id, `{"prompts":[]}`)
	case:
		mcp_error(id, -32601, fmt.tprintf("method not found: %s", method))
	}
}

cmd_mcp :: proc(argv: []string) -> int {
	posix.sigignore(.SIGPIPE)
	carry := make([dynamic]u8)
	buf: [65536]u8
	for {
		n, err := os.read(os.stdin, buf[:])
		if err != nil || n <= 0 do break
		append(&carry, ..buf[:n])
		for {
			nl := -1
			for b, i in carry {
				if b == '\n' {
					nl = i
					break
				}
			}
			if nl < 0 do break
			line := strings.trim_space(string(carry[:nl]))
			if line != "" do mcp_handle(line)
			remove_range(&carry, 0, nl + 1)
			free_all(context.temp_allocator)
		}
	}
	return 0
}
