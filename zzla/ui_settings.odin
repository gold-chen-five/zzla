// The SETTINGS view. Every change is applied at once and written to
// ~/.config/zzla/config.ini (keymap presets go to keymap.ini).
package zzla

import "core:fmt"
import "core:strings"

Setting :: enum u8 {
	Backend, Period, Keymap, Theme, Velocity, Accent, Fps, Top, Rec_Source, Rec_Threshold, Rec_Max,
	Metro_Volume, Count_In, Quantize, Learn, Key_Test,
}

SETTING_NAMES := [Setting]string{
	.Backend = "音訊後端", .Period = "緩衝區大小", .Keymap = "鍵位預設", .Theme = "主題",
	.Velocity = "預設力度", .Accent = "Shift 重音力度", .Fps = "畫面幀率", .Top = "頂部顯示",
	.Rec_Source = "錄音來源", .Rec_Threshold = "錄音觸發閾值", .Rec_Max = "最長錄音",
	.Metro_Volume = "節拍器音量", .Count_In = "錄音前預備拍", .Quantize = "錄音量化",
	.Learn = "鍵位學習…", .Key_Test = "按鍵測試…",
}

SETTING_HELP := [Setting]string{
	.Backend = "auto 會先試 JACK（PipeWire），再試 ALSA、PulseAudio。改了會立刻重開音訊",
	.Period = "越小延遲越低。64 幀 ≈ 1.3 ms。有爆音（xrun）就調大",
	.Keymap = "homerow：f d s a / j k l ; …；grid：鍵盤位置對應畫面；custom：用學習模式自己設",
	.Theme = "auto 跟著終端（Omarchy 主題）的顏色；也可以寫 ~/.config/zzla/theme.ini 用 custom",
	.Velocity = "鍵盤沒有力度感應，敲下去就是這個力度",
	.Accent = "按住 Shift 敲墊子時用的力度",
	.Fps = "有動畫時的幀率。靜止時完全不重畫",
	.Top = "最上面一條顯示示波器還是頻譜（F2 也能切換）",
	.Rec_Source = "麥克風，或電腦正在播放的聲音（*.monitor）。⏎ 重新掃描",
	.Rec_Threshold = "錄音時聲音超過這個音量才真正開始",
	.Rec_Max = "錄到這麼長會自動停止",
	.Metro_Volume = "節拍器的音量（Ctrl+M 開關）",
	.Count_In = "音序器錄音前先數一小節",
	.Quantize = "錄進 pattern 的音符對齊到哪個格子",
	.Learn = "⏎ 進入：選墊子，再按想用的鍵（Ctrl+L）",
	.Key_Test = "⏎ 進入：看鍵盤最多能同時按住幾個鍵（Ctrl+K）",
}

BACKENDS := [?]string{"auto", "jack", "alsa", "pulse"}
PERIODS := [?]int{32, 64, 128, 256, 512}
PRESETS := [?]string{"homerow", "grid", "custom"}
FPS_CHOICES := [?]int{30, 60, 120}

setting_value :: proc(app: ^App, st: Setting) -> string {
	c := &app.cfg
	switch st {
	case .Backend: return app.audio.open ? fmt.tprintf("%s（現在：%s）", c.backend, app.audio.backend) : fmt.tprintf("%s（未開啟）", c.backend)
	case .Period: return fmt.tprintf("%d 幀 · %.2f ms", c.period, f64(c.period) * 1000 / SAMPLE_RATE)
	case .Keymap: return app.keymap.preset
	case .Theme: return c.theme
	case .Velocity: return fmt.tprintf("%d", c.velocity)
	case .Accent: return fmt.tprintf("%d", c.accent)
	case .Fps: return fmt.tprintf("%d fps", c.fps)
	case .Top: return c.top == .Scope ? "示波器" : "頻譜"
	case .Rec_Source: return rec_source_name(app)
	case .Rec_Threshold: return fmt.tprintf("%.0f dBFS", c.rec_threshold)
	case .Rec_Max: return fmt.tprintf("%.0f 秒", c.rec_max_sec)
	case .Metro_Volume: return fmt.tprintf("%.0f%%", c.metro_volume * 100)
	case .Count_In: return c.count_in ? "開" : "關"
	case .Quantize: return quantize_name(c.quantize)
	case .Learn, .Key_Test: return ""
	}
	return ""
}

cycle_index :: proc(cur, dir, n: int) -> int {
	return ((cur + dir) % n + n) % n
}

reopen_audio :: proc(app: ^App) {
	audio_out_close(&app.audio)
	ok, err := audio_out_open(&app.audio, app.engine, app.cfg.period, app.cfg.backend)
	if !ok {
		delete(app.audio_err)
		app.audio_err = strings.clone(err)
		toast(app, fmt.tprintf("音訊無法開啟: %s", err), true)
		return
	}
	toastf(app, "音訊：%s，%d 幀（%.2f ms）", app.audio.backend, app.audio.period, f64(app.audio.period) * 1000 / SAMPLE_RATE)
}

set_keymap_preset :: proc(app: ^App, name: string) {
	if name == "custom" {
		// keep the current bindings, just mark them as custom (preset names are literals)
		app.keymap.preset = "custom"
	} else {
		keymap_destroy(&app.keymap)
		app.keymap = keymap_preset(name)
	}
	apply_keymap(app)
	keymap_save(path_join(config_dir(), "keymap.ini", allocator = context.temp_allocator), &app.keymap)
}

setting_adjust :: proc(app: ^App, st: Setting, dir: int, big: bool) {
	c := &app.cfg
	save := true
	switch st {
	case .Backend:
		cur := 0
		for b, i in BACKENDS {
			if b == c.backend {
				cur = i
			}
		}
		delete(c.backend)
		c.backend = strings.clone(BACKENDS[cycle_index(cur, dir, len(BACKENDS))])
		reopen_audio(app)
	case .Period:
		cur := 1
		for p, i in PERIODS {
			if p == c.period {
				cur = i
			}
		}
		c.period = PERIODS[clamp(cur + dir, 0, len(PERIODS) - 1)]
		reopen_audio(app)
	case .Keymap:
		cur := 0
		for p, i in PRESETS {
			if p == app.keymap.preset {
				cur = i
			}
		}
		set_keymap_preset(app, PRESETS[cycle_index(cur, dir, len(PRESETS))])
		save = false
	case .Theme:
		names := [?]string{"auto", "tape", "night", "paper", "custom"}
		cur := 0
		for n, i in names {
			if n == c.theme {
				cur = i
			}
		}
		delete(c.theme)
		c.theme = strings.clone(names[cycle_index(cur, dir, len(names))])
		apply_theme(app)
	case .Velocity:
		c.velocity = clamp(c.velocity + dir * (big ? 10 : 1), 1, 127)
		update_input_mode(app)
	case .Accent:
		c.accent = clamp(c.accent + dir * (big ? 10 : 1), 1, 127)
		update_input_mode(app)
	case .Fps:
		cur := 1
		for f, i in FPS_CHOICES {
			if f == c.fps {
				cur = i
			}
		}
		c.fps = FPS_CHOICES[clamp(cur + dir, 0, len(FPS_CHOICES) - 1)]
	case .Top:
		c.top = c.top == .Scope ? .Spectrum : .Scope
	case .Rec_Source:
		if len(app.rec_sources) == 0 do refresh_rec_sources(app)
		n := len(app.rec_sources) + 1 // + default
		app.rec_src_idx = cycle_index(app.rec_src_idx + 1, dir, n) - 1
		delete(c.rec_source)
		c.rec_source = app.rec_src_idx >= 0 ? strings.clone(app.rec_sources[app.rec_src_idx].name) : ""
	case .Rec_Threshold:
		c.rec_threshold = clampf(c.rec_threshold + f32(dir) * (big ? 10 : 2), -70, -6)
	case .Rec_Max:
		c.rec_max_sec = clampf(c.rec_max_sec + f32(dir) * (big ? 60 : 10), 5, 300)
	case .Metro_Volume:
		c.metro_volume = clampf(c.metro_volume + f32(dir) * (big ? 0.2 : 0.05), 0, 1)
		engine_send(app.engine, Engine_Event{kind = .Metro, flag = app.metro, f = f64(c.metro_volume)})
	case .Count_In:
		c.count_in = !c.count_in
	case .Quantize:
		set_quantize(app, Quantize(cycle_index(int(c.quantize), dir, len(Quantize))))
	case .Learn, .Key_Test:
		save = false
	}
	if save && !config_save(c) do toast(app, "無法寫入 config.ini", true)
	app.need_draw = true
}

setting_activate :: proc(app: ^App, st: Setting) {
	#partial switch st {
	case .Learn: open_learn(app)
	case .Key_Test: open_key_test(app)
	case .Rec_Source:
		refresh_rec_sources(app)
		toastf(app, "找到 %d 個錄音來源", len(app.rec_sources))
	case: setting_adjust(app, st, 1, false)
	}
}

apply_theme :: proc(app: ^App) {
	tdiags := make([dynamic]Diag, context.temp_allocator)
	if app.cfg.theme == "custom" {
		if ut, ok := theme_load_user(path_join(config_dir(), "theme.ini", allocator = context.temp_allocator), &app.term, &tdiags); ok {
			app.theme = ut
		} else {
			toast(app, "沒有 ~/.config/zzla/theme.ini，改用 auto", true)
			app.theme = theme_resolve("auto", &app.term)
		}
	} else {
		app.theme = theme_resolve(app.cfg.theme, &app.term)
	}
	for d in tdiags do toastf(app, "theme.ini:%d %s", d.line, d.msg)
	screen_invalidate(&app.screen)
}

draw_settings_view :: proc(app: ^App, r: Rect) {
	s := &app.screen
	th := &app.theme
	in_r := inset(r, 3, 0)
	text(s, in_r.x, in_r.y, "設定", th.dim, COLOR_KEEP, {.Bold})
	text_right(s, in_r.x + in_r.w, in_r.y, fmt.tprintf("存放在 %s", config_path()), th.faint)
	label_w := 18
	n := len(Setting)
	rows := in_r.h - 5
	first := clamp(app.set_sel - rows + 1, 0, max(n - rows, 0))
	first = min(first, app.set_sel)
	y := in_r.y + 2
	for i in 0 ..< rows {
		si := first + i
		if si >= n do break
		st := Setting(si)
		sel := si == app.set_sel
		if st == .Learn do y += 1 // gap before the actions
		if sel do fill(s, Rect{in_r.x - 1, y, in_r.w + 2, 1}, ' ', th.fg, th.panel2)
		put(s, in_r.x, y, sel ? '▸' : ' ', th.accent)
		text(s, in_r.x + 2, y, SETTING_NAMES[st], sel ? th.fg : th.dim, COLOR_KEEP, sel ? {.Bold} : {})
		v := setting_value(app, st)
		if v != "" {
			vx := in_r.x + 2 + label_w
			if sel {
				x := text(s, vx, y, "◂ ", th.faint)
				x = text(s, x, y, v, th.accent, COLOR_KEEP, {.Bold})
				text(s, x, y, " ▸", th.faint)
			} else {
				text(s, vx + 2, y, v, th.fg)
			}
		}
		y += 1
	}
	// help for the selected item
	hy := in_r.y + in_r.h - 2
	hline(s, in_r.x, hy - 1, in_r.w, th.border)
	text_max(s, in_r.x, hy, SETTING_HELP[Setting(app.set_sel)], in_r.w, th.dim)
	if app.audio.open && app.sink_name != "" {
		text_max(s, in_r.x, hy + 1, fmt.tprintf("輸出裝置：%s%s", app.sink_name, app.bluetooth ? "（藍牙，延遲高）" : ""), in_r.w, app.bluetooth ? th.rec : th.faint)
	} else if !app.audio.open && app.audio_err != "" {
		text_max(s, in_r.x, hy + 1, app.audio_err, in_r.w, th.rec)
	}
}
