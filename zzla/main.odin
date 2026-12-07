package zzla

import "core:fmt"
import "core:os"

USAGE :: `zzla — lo-fi sampler / finger drums for the terminal

usage:
  zzla [project-dir]                    open the TUI (default project: ~/.local/share/zzla/projects/default)
  zzla demo                             open the TUI and play a demo pattern
  zzla serve [project-dir]              run without a TUI (audio + control socket), for scripts / AI
  zzla render <pattern.pat> [-k kit] [-o out.wav] [--bars N] [--loops N] [--tail s] [--metro] [--16bit] [--json]
  zzla kit list | new | check | build | audition | export     (zzla kit for details)
  zzla pat check <file.pat>
  zzla analyze <file.wav> [--json]
  zzla bench [--latency] [--ui] [--seconds N] [--stress]
  zzla ctl <command> [key=value ...] [--json]     control a running zzla (zzla ctl help)
  zzla ctl watch                        stream events (JSON lines)
  zzla mcp                              MCP server on stdio
  zzla guide                            print the AI guide (SKILL.md)
  zzla version
`

main :: proc() {
	args := os.args
	code := run(args[1:] if len(args) > 1 else nil)
	os.exit(code)
}

run :: proc(argv: []string) -> int {
	if len(argv) == 0 do return cmd_tui(nil, false, false)
	switch argv[0] {
	case "help", "-h", "--help":
		fmt.print(USAGE)
		return 0
	case "version", "--version":
		fmt.println("zzla", VERSION)
		return 0
	case "render":
		return cmd_render(argv[1:])
	case "analyze":
		return cmd_analyze(argv[1:])
	case "kit":
		return cmd_kit(argv[1:])
	case "pat", "pattern":
		return cmd_pat(argv[1:])
	case "bench":
		return cmd_bench(argv[1:])
	case "demo":
		return cmd_tui(argv[1:], true, false)
	case "serve":
		return cmd_tui(argv[1:], false, true)
	case "ctl":
		return cmd_ctl(argv[1:])
	case "mcp":
		return cmd_mcp(argv[1:])
	case "guide":
		fmt.print(SKILL_MD)
		return 0
	}
	if len(argv[0]) > 0 && argv[0][0] == '-' {
		eprintf("zzla: unknown option %s\n\n%s", argv[0], USAGE)
		return 2
	}
	// a project directory
	return cmd_tui(argv, false, false)
}

SKILL_MD :: #load("../skills/zzla/SKILL.md", string)
