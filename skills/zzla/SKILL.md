---
name: zzla
description: Make drum kits, patterns and sounds for zzla, the lo-fi sampler / finger-drum TUI, and control a running zzla. Use when the user asks for a new kit, a beat/pattern, to tweak pads, to render audio, or to drive zzla from the terminal.
---

# zzla — guide for AI

zzla is a terminal sampler: 4 banks × 16 pads (A01–D16), synthesised or sampled sounds,
a 96 PPQN step sequencer, everything driven from the keyboard. You can:

1. **Write kits** (`kit.ini`): every sound is a small synthesis recipe, so a kit is plain text.
2. **Write patterns** (`.pat`): a readable step grid.
3. **Control a running zzla**: `zzla ctl …` (or the MCP tools of `zzla mcp`).
4. **Render and measure** offline: `zzla render`, `zzla kit audition`, `zzla analyze`.

Always verify your work with the tools; never claim a kit sounds right without running
`zzla kit build` / `audition` and reading the numbers.

## Built-in kits

`basic` (lo-fi hip hop), `liquid` (liquid drum & bass), `jungle`, `neuro` (dark drum & bass).
All follow the role convention below. `zzla kit export liquid /tmp/x` writes one out as a
starting point; `patterns/*.pat` has a groove for each.

## Workflow for a new kit

```sh
zzla kit new dusty            # copies basic to ~/.config/zzla/kits/dusty/kit.ini
$EDITOR ~/.config/zzla/kits/dusty/kit.ini
zzla kit check dusty          # syntax + role convention; errors carry line numbers
zzla kit build dusty          # synthesises every pad, flags SILENT / CLIPS
zzla kit audition dusty -o /tmp/dusty.wav   # all pads in a row (+ --json for numbers)
zzla ctl kit.load dusty       # load it into the running app (it also auto-reloads on save)
```

Fix every error and every `SILENT` / `CLIPS` line before handing a kit over.
Peaks are normalised to −1 dBFS and then the recipe `gain` is applied, so use `gain` for
balance between pads (hats −4…−6 dB, ghost notes −12 dB, ambience −12 dB).

## kit.ini

```ini
[kit]
name   = dusty
author = you
seed   = 2328            ; same seed + same recipe = identical sound every time

[kit.lofi]               ; shared lo-fi chain (each recipe may override any key)
bits     = 12            ; 2..24 or off
rate     = 26000         ; Hz, 1000..48000 or off (sample-rate reduction)
saturate = 0.25          ; tape saturation 0..1
lowpass  = 9000          ; Hz or off (24 dB/oct)
wow      = 0.15          ; slow pitch wobble 0..1
noise    = -54           ; hiss in dBFS (follows the signal) or off

[pad.A01]
name  = kick soft
role  = kick             ; kick | snare | hat | clap | low | perc | fx
synth = kick-soft        ; -> [synth.kick-soft]   (or: sample = file.wav, relative to the kit dir)
; optional pad keys: gain (dB), pan (-1..1), tune (semitones), mode (oneshot|hold|loop),
; choke (0..8), attack (ms), release (ms), reverse (bool), velocity_sens (0..1),
; start / end (frames at 48 kHz, end -1 = to the end)

[synth.kick-soft]
length = 480ms           ; optional; default = longest layer
layer1 = osc sine pitch 105Hz->44Hz curve 0.3 time 70ms amp decay 420ms curve 0.6
layer2 = noise hp 3000Hz amp decay 4ms gain -22dB
drive  = 0.25            ; soft clipping 0..1
gain   = 0dB             ; level after normalising
loop   = 0               ; 1 = crossfade the end into the start (seamless loop pads)
```

Comments start with `;` (also at the end of a line). Units: `Hz`, `kHz`, `ms`, `s`, `dB`.

### Layer syntax (up to layer1..layer4 per recipe)

```
layer<N> = <source> [clauses…]

source:   osc sine|tri|square|saw [<Hz>]
          noise [white|pink]
          fm <carrierHz> <modHz> <index>
          crackle <clicks-per-second>          ; vinyl crackle
clauses:  pitch <Hz> | pitch <Hz>-><Hz> [curve 0..1] [time <ms>]   ; pitch sweep
          lp|hp|bp <Hz>[-><Hz>] [q 0.1..20] [env <Hz>-><Hz>] [time <ms>]   ; filter (+ sweep)
          amp [attack <ms>] decay <ms> [curve 0..1]                ; exponential-ish decay
          amp gate <ms>                                           ; hold, then release
          delay <ms>                                              ; start later (clap echoes)
          gain <dB>
```

`curve` after `pitch` shapes the sweep (low = fast drop); after `amp` it shapes the decay
(high = snappier). Errors say exactly which word was unexpected and on which line.

### Recipe cookbook (lo-fi, all tested)

| sound | recipe |
|---|---|
| deep kick | `osc sine pitch 105Hz->44Hz curve 0.3 time 70ms amp decay 420ms curve 0.6` + `noise hp 3000Hz amp decay 4ms gain -22dB`, drive 0.25 |
| punchy kick | `osc sine pitch 160Hz->48Hz curve 0.25 time 45ms amp decay 300ms curve 0.55` + `osc tri pitch 300Hz->60Hz time 20ms amp decay 40ms gain -10dB`, drive 0.55 |
| snare | `osc tri pitch 230Hz->180Hz time 30ms amp decay 120ms` + `noise bp 2500Hz q 0.8 amp decay 190ms curve 0.8` + `noise hp 6000Hz amp decay 60ms gain -10dB` |
| closed hat | `noise hp 7000Hz q 0.9 amp decay 45ms curve 0.9` + `noise bp 9000Hz q 1.2 amp decay 30ms gain -6dB`, gain -4dB |
| open hat | `noise hp 6500Hz amp decay 380ms curve 0.6`, gain -5dB, same choke group as the closed hat |
| clap | three `noise bp 1400Hz q 1.5 amp decay 12ms` layers at `delay 0/11/22ms` + a tail `amp decay 210ms delay 30ms` |
| rim | `osc tri pitch 820Hz amp decay 25ms curve 0.9` + `noise bp 3200Hz q 4 amp decay 15ms gain -4dB` |
| 808-ish boom | `osc sine pitch 62Hz->38Hz curve 0.4 time 120ms amp decay 1100ms curve 0.5`, length 1200ms, lowpass 4000 |
| bell | `fm 880Hz 1232Hz 2.5 amp decay 900ms curve 0.8` + `osc sine pitch 1760Hz amp decay 400ms gain -12dB` |
| vinyl bed | `crackle 14 bp 2500Hz q 0.7 amp gate 3990ms` + `noise pink lp 3000Hz amp gate 3990ms gain -24dB`, length 4000ms, loop 1, pad mode loop |

Dustier: lower `rate` (12000–20000), `bits` 8–10, `lowpass` 5000–7000, `wow` 0.3.
Cleaner: `bits = off`, `rate = off`, `saturate` 0.1.

## Pad role convention (please keep it)

So fingers do not have to relearn positions when the kit changes:

| pad | role | default key (homerow) |
|---|---|---|
| A01–A02 | kick (main, second) | f, d |
| A03 | short perc: rim, stick | s |
| A04 | low: boom, sub | a |
| A05 | main snare | j |
| A06–A07 | closed / open hat, **same choke group** | k, l |
| A08 | clap / snap | ; |
| A09–A16 | free: perc, ambience, melodic one-shots, slices | r e w q / u i o p |

`zzla kit check` prints warnings (not errors) when a kit breaks the convention.

## Pattern format (.pat)

```
# comment
bpm   88          ; 40..240
swing 57          ; 50..75 (%), delays every second 1/16
bars  2           ; 1, 2, 4 or 8 (4/4 only)
grid  16          ; cells per bar in the rows below (16 = 1/16 notes, 32 = 1/32)

A01 | x... .... x.x. .... | x... ..x. x... .... |
A05 | .... x... .... x... | .... x... .... x..o |
A06 | x.x. x.x. x.x. x.x. | x.x. x.x. x.X. x.x. |

@ A05 tick 742 vel 90       ; off-grid note: tick from the pattern start, 96 per quarter
```

- Cells: `.` rest, `o` velocity 70, `x` 100, `X` 127. Spaces and `|` are only for reading.
- One row per pad; each bar must have exactly `grid` cells.
- `zzla pat check file.pat` validates; `zzla render file.pat -k dusty -o out.wav --loops 2`
  renders offline; `zzla analyze out.wav --json` gives peak / RMS / onsets.

Groove tips: kick on 1 and the "and" of 3, snare on 2 and 4, hats on 8ths with an `o`
before the snare, ghost snares (`o` on A14 in basic) on the 16th before a backbeat,
swing 55–60 for lo-fi.

## Controlling the running app (`zzla ctl`)

The TUI (or `zzla serve`, the headless version) listens on
`$XDG_RUNTIME_DIR/zzla/current`. Positional values fill arguments in order.

```sh
zzla ctl status                         # kit, pattern, bpm, playing, audio …
zzla ctl help                           # every command + arguments
zzla ctl kit.list | kit.load dusty | kit.reload
zzla ctl pad.get A05                    # params of one pad (omit pad for all)
zzla ctl pad.set A05 tune=-1 gain=-2dB    # any pad key from kit.ini (mode, choke, pan, …)
zzla ctl pad.trigger A01 110
zzla ctl pad.assign A09 file=~/loops/break.wav    # or from=A05
zzla ctl pattern.get                    # current pattern as text
zzla ctl pattern.set text=@groove.pat   # replace it (undo with Ctrl+Z in the app)
zzla ctl pattern.select 2 | pattern.clear pad=A06
zzla ctl transport.play | transport.stop | transport.bpm 92 | transport.swing 58
zzla ctl transport.record on=true | transport.metronome on=false
zzla ctl sample.load ~/sounds/vox.wav pad=A13
zzla ctl sample.slice A13 count=8          # or transients=true sensitivity=0.6
zzla ctl sample.record start | stop        # records the selected input onto a pad
zzla ctl render out=/tmp/take.wav loops=4
zzla ctl project.save
zzla ctl watch pad.hit,transport           # JSON event stream
```

Add `--json` for the raw response `{"id":1,"ok":true,"result":{…}}`. Exit code 1 means
the command failed (message on stderr), 2 means bad usage.

## MCP

`zzla mcp` speaks MCP over stdio. Tools: `guide`, `kit_get`, `kit_check`, `kit_save`,
`kit_audition`, `pattern_check`, `render_pattern`, `analyze` (offline), plus every ctl
command with `_` instead of `.` (`pad_set`, `pattern_set`, …) for the running app.

## Limits

- 48 kHz only; samples are stored as 32-bit float WAV in the project's `samples/`.
- Up to 32 voices; a kit defines up to 64 pads (A01–D16), recipes up to 4 layers.
- 4/4 only, patterns of 1/2/4/8 bars, 16 patterns per project.
