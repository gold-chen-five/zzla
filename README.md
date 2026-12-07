# zzla

A lo-fi sampler and finger-drum machine for the terminal, written in Odin.

- 64 pads (4 banks), configurable keys; default home row `f d s a` / `j k l ;` / `r e w q` / `u i o p`
- Four built-in kits synthesized from text recipes: basic (lo-fi), liquid, jungle, neuro (drum & bass)
- Sampling: import wav/mp3/flac, record from mic or system audio, slice
- Sequencer with quantized overdub, swing and undo
- Low latency: 64-frame period (1.33 ms) on JACK/PipeWire
- AI control: `zzla ctl`, `zzla mcp`, [skills/zzla/SKILL.md](skills/zzla/SKILL.md)

## Build

Requires Linux and Odin (dev-2026-12 or newer).

```sh
./build.sh            # build/zzla
./build.sh install    # also link ~/.local/bin/zzla
./build.sh test
```

## Use

```sh
zzla demo             # open the TUI with a demo pattern
zzla [project-dir]
zzla --help
```

Use a terminal with the kitty keyboard protocol (kitty, ghostty, foot). Press `F1` for keys.

User guide: [English](docs/user-guide.md) · [繁體中文](docs/user-guide.zh-TW.md)
