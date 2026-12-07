# zzla User Guide

[繁體中文](user-guide.zh-TW.md)

zzla is a lo-fi sampler and finger-drum machine that runs in the terminal. You play it with the computer keyboard.

## 1. Install

You need Linux (PipeWire or JACK recommended) and Odin dev-2026-12 or newer.

```sh
./build.sh install    # builds build/zzla and links ~/.local/bin/zzla
```

The first run creates `~/.config/zzla/` and a default project.

## 2. First launch

1. **Turn your system volume down first.** The demo plays at full level.
2. Run `zzla demo` in kitty. A demo pattern starts playing.
3. **Switch your input method to English.** A Chinese IME swallows letter keys (fcitx5: `Super+Space`).
4. Hit `f`, `d`, `j`, `k` to play pads. Press `F1` for help, `Ctrl+Q` to quit.

Use a terminal that supports the kitty keyboard protocol: kitty, ghostty, foot or a recent alacritty. Other terminals only report key presses, not releases, so `hold` pads do not work there.

The terminal must be at least 60×16. At 120 columns or wider, PADS shows a pad inspector. At 160 columns or wider, the top strip shows both the oscilloscope and the spectrum.

## 3. Playing

**Pads and banks.** There are 4 banks (A–D) of 16 pads, 64 pads in total. `Ctrl+B` switches to the next bank, `Ctrl+Shift+B` to the previous one, and `Ctrl+1`–`Ctrl+4` jump to banks A–D. The pad keys always play the current bank.

**Default keys (homerow).** Both hands rest on the middle row:

```
q    w    e    r               u    i    o    p
A12  A11  A10  A09             A13  A14  A15  A16

a    s    d    f               j    k    l    ;
A04  A03  A02  A01             A05  A06  A07  A08
boom rim  kick kick            snare hat  hat  clap
                                    closed open
```

**Velocity.** A normal hit uses velocity 100. Hold `Shift` for an accent (127). Both values can be changed in SETTINGS.

**Pad modes**

| Mode | Behaviour |
|---|---|
| `oneshot` | Plays to the end. This is the default. |
| `hold` | Plays while the key is held (needs the kitty protocol). |
| `loop` | Loops. Hit the pad again to stop it. |

**Choke groups.** Pads in the same choke group (1–8) cut each other off. Closed and open hats are the classic example.

**MIDI.** USB MIDI pads are detected automatically, even if you plug them in later. Notes 36–99 play A01–D16 with real velocity.

## 4. Views

`Tab` / `Shift+Tab` cycle through the views. `F3` opens the action menu of the current view.

### PADS

The 4×4 grid of the current bank, each pad with its waveform. Hitting a pad key also selects that pad.

| Key | Action |
|---|---|
| `↑` `↓` | Choose a parameter |
| `←` `→` | Change the value (`Shift` = bigger steps) |
| `Enter` | Audition (`Shift+Enter` = accent) |
| `Ctrl` + arrows | Select another pad |

Parameters: `gain` (dB), `pan`, `tune` (semitones), `mode`, `choke`, `attack`, `release`, `reverse`, `velocity sens` (how much velocity changes the volume), `start`, `end`.

F3 menu: audition, import a file, copy to the next pad, clear the pad.

### SAMPLE

A large waveform of the selected pad, with start and end markers.

| Key | Action |
|---|---|
| `↑` / `↓` | Select the start or end marker |
| `←` `→` | Move the marker (`Shift` = bigger steps) |
| `Ctrl+↑` `Ctrl+↓` | Zoom in / out |
| `PgUp` `PgDn` | Scroll |
| `Home` | Show the whole sample |
| `Ctrl+←` `Ctrl+→` | Previous / next pad |
| `Enter` / `F3` | Action menu |

The action menu offers:
- normalize to −1 dBFS
- reverse, fade in, fade out
- crop to the markers
- slice into 2, 4, 8 or 16 equal parts, or slice at transients (low, medium or high sensitivity)
- export as 32-bit float or 16-bit WAV (saved to `exports/` in the project)

Slices go onto the following pads.

**Importing.** Drag a wav, mp3 or flac file onto the terminal, or press `Ctrl+O` to open the file browser. In the browser, type a letter to jump to it. Silence at both ends is trimmed.

**Recording**
1. Choose the source: `F3` → Recording source, or the SETTINGS view. Pick a microphone, or an entry ending in `.monitor` to record what the computer is playing.
2. Press `Ctrl+R` to arm. Recording starts when the sound crosses the threshold (default −40 dBFS).
3. Press `Ctrl+R` again to stop, or `Esc` to cancel. Recording also stops at the length limit (default 60 s).

The take is trimmed, placed on the selected pad, and saved to `samples/` right away.

### SEQ

A step grid with one row per pad and 16 steps per bar.

| Key | Action |
|---|---|
| Arrows | Move the cursor (`Shift+←→` = jump one beat) |
| `Enter` | Add or remove a note (`Shift+Enter` = accent) |
| `Backspace` | Delete the note |
| `Shift+↑` `Shift+↓` | Change the note's velocity |
| `PgUp` `PgDn` / `Home` `End` | Jump one bar / to the start or end |
| `Ctrl+↑` `Ctrl+↓` | Choose a field |
| `Ctrl+←` `Ctrl+→` | Change the field |

The fields are pattern (1–16), BPM (40–240), swing (50–75 %), bars (1, 2, 4 or 8), quantize (off, 1/8, 1/16, 1/16T, 1/32), metronome and count-in.

**Recording a beat**
1. Press `Ctrl+Space` to play.
2. Press `Ctrl+R` to overdub. With count-in on, one bar of clicks comes first.
3. Play the pads. Each hit is quantized into the pattern on every pass of the loop.
4. Press `Ctrl+R` again to stop. `Ctrl+Z` undoes the whole pass.

To remove notes while playing, turn on **erase mode** with `Ctrl+E`, then hold a pad: its notes are erased as the playhead passes. `Ctrl+T` is tap tempo.

F3 menu: type a BPM, clear the pattern, double its length, copy to the next pattern, render to WAV (saved to `renders/`).

### KITS

The list of kits, with a preview of all their pad waveforms. `↑` `↓` select a kit and `Enter` loads it.

Built-in kits:

| Kit | Style |
|---|---|
| `basic` | Lo-fi hip hop, 80–95 BPM |
| `liquid` | Liquid drum & bass, 170–176 BPM: electric-piano chords (Am9, Fmaj7), pad, sub, ride, rain |
| `jungle` | Jungle, 160–172 BPM: break kick and snare, ride, crash and reversed crash, reese, siren, rave stab |
| `neuro` | Dark drum & bass, 172–176 BPM: hard kicks, big snare, reese, FM growl, impact, riser, zap |

Each has an example groove in `patterns/`: `zzla render patterns/liquid.pat -k liquid -o liquid.wav`.

F3 menu: rescan the kit folder, create a new kit (a copy of the `basic` kit). zzla reloads a kit automatically when you save its `kit.ini`.

### SETTINGS

`↑` `↓` select a setting, `←` `→` change it, and `Enter` runs it (learn mode, key test, rescan sources). Changes are saved to `config.ini` immediately.

| Setting | Notes |
|---|---|
| Language | `auto` uses Traditional Chinese when the locale (`LANG`) starts with `zh`, otherwise English; also `en`, `zh-TW`. Applies immediately. |
| Audio backend | `auto` tries JACK (PipeWire), then ALSA, then PulseAudio. Changing it reopens the audio. |
| Buffer size | 32–512 frames. Smaller means lower latency. Raise it if you hear crackles. |
| Keymap preset | `homerow`, `grid`, or `custom` |
| Theme | `auto` follows the terminal colours; also `tape`, `night`, `paper`, `custom` |
| Default velocity / Shift accent | 1–127 |
| Frame rate | Frame rate while animating. A still screen is not redrawn at all. |
| Top display | Oscilloscope or spectrum (also `F2`) |
| Recording source / threshold / max length | See SAMPLE above |
| Metronome volume / count-in / recording quantize | See SEQ above |

## 5. Global keys

| Key | Action |
|---|---|
| `Tab` / `Shift+Tab` | Next / previous view |
| `Ctrl+Space` / `F5` | Play / stop |
| `Ctrl+R` | Record (sampling in SAMPLE, overdub elsewhere) |
| `Ctrl+B` / `Ctrl+Shift+B` / `Ctrl+1`–`4` | Change bank |
| `Ctrl+E` | Erase mode |
| `Ctrl+T` | Tap tempo |
| `Ctrl+M` | Metronome on/off |
| `Ctrl+Z` / `Ctrl+Y` | Undo / redo (64 steps) |
| `Ctrl+S` | Save the project |
| `Ctrl+O` | Import an audio file |
| `Ctrl+L` | Keymap learn mode |
| `Ctrl+K` | Key test |
| `F1` / `F2` / `F3` / `F12` | Help / scope or spectrum / action menu / performance panel |
| `Ctrl+Q` | Quit (press twice if there are unsaved changes) |
| `Esc` | Back / cancel |

## 6. Custom keys

**Presets**
- `homerow` is the default (shown in section 3).
- `grid` mirrors the 4×4 grid on screen: `z x c v` = A01–A04, `a s d f` = A05–A08, `q w e r` = A09–A12, `1 2 3 4` = A13–A16.

**Learn mode (`Ctrl+L`)**
1. Pick a pad with the arrows, or hit its current key.
2. Press `Enter`, then press the new key or keys.
3. Press `Enter` to finish that pad. `Backspace` clears its keys.
4. Press `Esc` to save and exit. The result is written to `keymap.ini` as the `custom` preset.

**Key test (`Ctrl+K`).** Hold several keys at once to see how many your keyboard can send together. Membrane keyboards often drop some combinations.

You can also edit `~/.config/zzla/keymap.ini` by hand:

```ini
[keymap]
preset = custom

[custom]
; P01–P16 = pad position in the current bank; several keys allowed
P01 = f space
P06 = k h
P08 = semicolon
```

`;` starts a comment in this file, so the semicolon key is written `semicolon`. Other key names: `comma`, `period`, `slash`, `apostrophe`, `minus`, `equal`, `bracketleft`, `bracketright`, `backslash`, `grave`, `space`, and `kp_0`–`kp_9` for the number pad.

## 7. Making kits

A kit is one text file, `~/.config/zzla/kits/<name>/kit.ini`. Every sound is either a short synthesis recipe or a WAV file in the same folder.

```sh
zzla kit new dusty                  # start from a copy of basic
$EDITOR ~/.config/zzla/kits/dusty/kit.ini
zzla kit check dusty                # errors come with line numbers
zzla kit audition dusty -o /tmp/dusty.wav   # all pads one after another
```

If zzla is running, the kit reloads as soon as you save the file.

```ini
[kit]
name = dusty
seed = 2328              ; same seed + same recipe = the same sound every time

[kit.lofi]               ; lo-fi chain for the whole kit
bits = 12                ; or off
rate = 26000             ; Hz, or off
saturate = 0.25          ; 0–1
lowpass = 9000           ; Hz, or off
wow = 0.15               ; slow pitch wobble 0–1
noise = -54              ; hiss in dBFS, or off

[pad.A01]
name = kick soft
role = kick              ; kick | snare | hat | clap | low | perc | fx
synth = kick-soft        ; or: sample = file.wav
choke = 0                ; other pad keys: gain pan tune mode attack release reverse velocity_sens start end

[synth.kick-soft]
layer1 = osc sine pitch 105Hz->44Hz curve 0.3 time 70ms amp decay 420ms
layer2 = noise hp 3000Hz amp decay 4ms gain -22dB
drive = 0.25
```

Each recipe has up to four layers. Each layer is a source plus clauses:

| | Syntax |
|---|---|
| Sources | `osc sine\|tri\|square\|saw [Hz]`, `noise [white\|pink]`, `fm <carrierHz> <modHz> <index>`, `crackle <clicks per second>` |
| Pitch | `pitch 110Hz` or `pitch 110Hz->42Hz curve 0.3 time 60ms` |
| Filter | `lp\|hp\|bp <Hz> [q 0.1–20] [env <Hz>-><Hz>] [time <ms>]` |
| Envelope | `amp [attack <ms>] decay <ms> [curve 0–1]`, or `amp gate <ms>` |
| Other | `delay <ms>` (start later), `gain <dB>` |

Recipe keys: `length`, `drive`, `gain`, `loop = 1` (seamless loop; pair it with pad `mode = loop`), plus any `[kit.lofi]` key to override the kit setting.

**Role convention.** Keep kicks on A01–A02, a short percussion sound on A03, a low boom on A04, the snare on A05, closed and open hats on A06–A07 (same choke group), and a clap on A08. Your fingers then stay in the same place when you change kits. `zzla kit check` warns when a kit breaks this convention.

More recipes: [skills/zzla/SKILL.md](../skills/zzla/SKILL.md).

## 8. Pattern files

Patterns are saved as plain text (`patterns/01.pat` and so on) and can be edited by hand:

```
bpm   88
swing 57          ; 50–75 %
bars  2           ; 1, 2, 4 or 8
grid  16          ; cells per bar

A01 | x... .... x.x. .... | x... ..x. x... .... |
A05 | .... x... .... x... | .... x... .... x..o |
A06 | x.x. x.x. x.x. x.x. | x.x. x.x. x.X. x.x. |

@ A05 tick 742 vel 90   ; an off-grid note (96 ticks per quarter note)
```

Cells: `.` rest, `o` soft (70), `x` normal (100), `X` accent (127). Check a file with `zzla pat check file.pat`.

## 9. Files

| Path | Contents |
|---|---|
| `~/.config/zzla/config.ini` | Settings (also editable in SETTINGS) |
| `~/.config/zzla/keymap.ini` | Keys |
| `~/.config/zzla/theme.ini` | Custom colours, used with theme `custom` |
| `~/.config/zzla/kits/<name>/` | Your kits |
| `~/.local/share/zzla/projects/default/` | Default project |

`zzla <folder>` opens a project folder, or creates it if it does not exist. A project contains `project.ini` (kit, pad changes, tempo), `samples/`, `patterns/`, `exports/` and `renders/`.

To make a custom theme, set the theme to `custom` and write `theme.ini`:

```ini
[theme]
base   = tape            ; start from tape, night or paper
accent = #ff8800         ; also: bg fg accent2 rec ok warn kick snare hat clap low perc fx
```

## 10. Command line

```sh
zzla [project]                       # open the TUI
zzla demo                            # TUI with a demo pattern
zzla serve [project]                 # run without a screen (audio + control)
zzla render file.pat -k kit -o out.wav [--loops N] [--16bit]
zzla kit list | new | check | build | audition | export
zzla pat check file.pat
zzla analyze file.wav [--json]       # peak, RMS, onsets, length
zzla bench [--latency] [--ui] [--seconds N]
zzla ctl <command> …                 # control a running zzla
zzla mcp                             # MCP server for AI apps
zzla guide                           # the AI guide
```

Exit codes: 0 means success, 1 means the command failed, 2 means bad usage. Add `--json` for machine-readable output.

## 11. Scripts and AI

While zzla (or `zzla serve`) is running, other programs can control it:

```sh
zzla ctl status
zzla ctl pad.trigger A05
zzla ctl pad.set A03 tune=-2 gain=-3dB
zzla ctl pattern.set text=@groove.pat
zzla ctl transport.play
zzla ctl watch                       # live events as JSON lines
zzla ctl help                        # every command
```

**AI that can run commands** (for example Claude Code): give it [skills/zzla/SKILL.md](../skills/zzla/SKILL.md), or have it run `zzla guide`. It can then write kits and patterns and check them itself.

**MCP apps:** add zzla as a server:

```json
{ "mcpServers": { "zzla": { "command": "zzla", "args": ["mcp"] } } }
```

## 12. Latency

- **Use wired headphones.** Bluetooth adds 100–200 ms, and zzla warns you when it detects Bluetooth output.
- **Lower the buffer size** in SETTINGS. 64 frames is about 1.3 ms. Raise it if you hear crackles.
- **Check the numbers.** Hit a few pads, then press `F12` to see the measured key-to-audio time, callback load and xruns. `zzla bench --latency` runs a full test (quiet).
- **Speed up a slow keyboard.** Cheap USB keyboards (such as the Logitech K120) are polled only every 8 ms, which adds about 4 ms on average. To poll every 1 ms:

```sh
echo 1 | sudo tee /sys/module/usbhid/parameters/kbpoll      # try it: unplug and replug the keyboard
echo "options usbhid kbpoll=1" | sudo tee /etc/modprobe.d/usbhid-kbpoll.conf   # keep it after reboot
```

If keys start to drop or stick, delete that file to undo it.

## 13. Troubleshooting

| Problem | What to do |
|---|---|
| Keys make no sound | Switch the input method to English. Check that the pad has a sound (PADS view). |
| No sound at all | Press `F12` and look at the audio line. Try another backend in SETTINGS. |
| Crackles | Raise the buffer size in SETTINGS. |
| `hold` pads do not work | Your terminal lacks the kitty keyboard protocol. Use kitty, ghostty or foot. |
| Some key combinations drop | Check them with `Ctrl+K`. Choose keys your keyboard can send together. |
| A kit fails to load | Run `zzla kit check <name>` to see the error and its line. |
