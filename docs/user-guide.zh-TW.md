# zzla 使用說明

[English](user-guide.md)

zzla 是在終端機裡執行的 lo-fi 取樣機和手指鼓，用電腦鍵盤來打。

## 1. 安裝

需要 Linux（建議搭配 PipeWire 或 JACK）和 Odin dev-2026-12 以上的版本。

```sh
./build.sh install    # 編譯出 build/zzla，並連結到 ~/.local/bin/zzla
```

第一次執行時會自動建立 `~/.config/zzla/` 和預設專案。

## 2. 第一次開啟

1. **先把系統音量調小**：示範會用正常音量播放。
2. 在 kitty 裡執行 `zzla demo`，會開始播放一段示範 pattern。
3. **把輸入法切到英文**：中文輸入法會吃掉字母鍵（fcitx5 按 `Super+Space`）。
4. 敲 `f`、`d`、`j`、`k` 試試看。按 `F1` 看說明，`Ctrl+Q` 離開。

請用支援 kitty 鍵盤協定的終端機：kitty、ghostty、foot 或新版的 alacritty。其他終端機只收得到「按下」、收不到「放開」，所以 `hold` 模式的墊子不能用。

終端機視窗至少要 60×16。寬度 120 欄以上時，PADS 畫面會多出墊子的詳細資訊；160 欄以上時，最上面一條會同時顯示示波器和頻譜。

## 3. 打鼓

**墊子和 Bank**：共 4 個 Bank（A–D），每個 16 個墊子，總共 64 個。`Ctrl+B` 切到下一個 Bank，`Ctrl+Shift+B` 切到上一個，`Ctrl+1`–`Ctrl+4` 直接跳到 A–D。鼓鍵永遠是打目前這個 Bank。

**預設鍵位（homerow）**：兩隻手放在鍵盤中間那一排：

```
q    w    e    r               u    i    o    p
A12  A11  A10  A09             A13  A14  A15  A16

a    s    d    f               j    k    l    ;
A04  A03  A02  A01             A05  A06  A07  A08
boom rim  kick kick            snare 閉鈸 開鈸 拍手
```

**力度**：一般敲是 100，按住 `Shift` 敲是重音 127。兩個數值都可以在 SETTINGS 改。

**墊子模式**

| 模式 | 行為 |
|---|---|
| `oneshot` | 播放到結束（預設） |
| `hold` | 按住才播放，放開就停（需要 kitty 鍵盤協定） |
| `loop` | 循環播放，再敲一次就停 |

**Choke 組**：同一組（1–8）的墊子會互相截斷，例如閉鈸會切掉開鈸。

**MIDI**：USB MIDI 打擊墊會自動偵測，開著 zzla 時才插上也可以。音符 36–99 對應 A01–D16，力度照實際的。

## 4. 各個畫面

`Tab` / `Shift+Tab` 切換畫面，`F3` 打開目前畫面的動作選單。

### PADS

目前 Bank 的 4×4 墊子，每個都顯示波形。敲鼓鍵也會選中那個墊子。

| 按鍵 | 功能 |
|---|---|
| `↑` `↓` | 選參數 |
| `←` `→` | 調整數值（加 `Shift` 一次調比較多） |
| `Enter` | 試聽（`Shift+Enter` 是重音） |
| `Ctrl` + 方向鍵 | 選別的墊子 |

可以調的參數：
- `gain`（音量，dB）、`pan`（左右）、`tune`（音高，半音）
- `mode`、`choke`、`attack`、`release`、`reverse`（反向）
- `velocity sens`（力度對音量影響多少）
- `start` / `end`（播放範圍）

F3 選單：試聽、匯入音訊檔、複製到下一個墊子、清空這個墊子。

### SAMPLE

選中墊子的大波形，有起點和終點兩個標記。

| 按鍵 | 功能 |
|---|---|
| `↑` / `↓` | 選起點 / 終點標記 |
| `←` `→` | 移動標記（加 `Shift` 一次移比較多） |
| `Ctrl+↑` `Ctrl+↓` | 放大 / 縮小 |
| `PgUp` `PgDn` | 捲動 |
| `Home` | 顯示整段取樣 |
| `Ctrl+←` `Ctrl+→` | 上一個 / 下一個墊子 |
| `Enter` / `F3` | 動作選單 |

動作選單裡有：
- 標準化到 -1 dBFS
- 反向、淡入、淡出
- 裁切到兩個標記之間
- 平均切成 2、4、8 或 16 片，或按鼓點切片（靈敏度低、中、高）
- 匯出成 32-bit float 或 16-bit WAV，存在專案的 `exports/`

切好的片會依序放到後面的墊子上。

**匯入**：把 wav、mp3 或 flac 直接拖進終端機，或按 `Ctrl+O` 開檔案瀏覽器（輸入字母可以跳到那個字母開頭的檔案）。前後的靜音會自動修掉。

**錄音**
1. 先選錄音來源：`F3` → 錄音來源，或到 SETTINGS 選。可以選麥克風，或選名稱結尾是 `.monitor` 的來源，錄電腦正在播放的聲音。
2. 按 `Ctrl+R` 進入待命，聲音超過門檻（預設 -40 dBFS）才真正開始錄。
3. 再按一次 `Ctrl+R` 停止，`Esc` 取消。錄到時間上限（預設 60 秒）也會自動停止。

錄好的聲音會修掉前後的靜音，放到選中的墊子上，並立刻存進專案的 `samples/`。

### SEQ

音序器的格子：每個墊子一列，每小節 16 格。

| 按鍵 | 功能 |
|---|---|
| 方向鍵 | 移動游標（`Shift+←→` 一次跳一拍） |
| `Enter` | 加 / 刪音符（`Shift+Enter` 是重音） |
| `Backspace` | 刪除音符 |
| `Shift+↑` `Shift+↓` | 調整音符力度 |
| `PgUp` `PgDn` / `Home` `End` | 跳一小節 / 跳到開頭或結尾 |
| `Ctrl+↑` `Ctrl+↓` | 選欄位 |
| `Ctrl+←` `Ctrl+→` | 調整欄位 |

欄位有：
- Pattern（1–16）、BPM（40–240）、Swing（50–75%）
- 小節數（1、2、4、8）、量化（off、1/8、1/16、1/16T、1/32）
- 節拍器、預備拍

**錄一段節奏**
1. `Ctrl+Space` 開始播放。
2. `Ctrl+R` 開始疊錄。預備拍開著的話，會先數一小節。
3. 敲墊子。每次循環敲下的音都會按量化寫進 pattern。
4. 再按 `Ctrl+R` 停止。`Ctrl+Z` 可以復原整輪錄音。

想在播放中刪掉音符，就按 `Ctrl+E` 開**擦除模式**，再按住某個墊子，播放頭經過的那個墊子的音符會被擦掉。`Ctrl+T` 是連按測速（tap tempo）。

F3 選單：輸入 BPM、清空 pattern、小節數加倍、複製到下一個 pattern、渲染成 WAV（存在 `renders/`）。

### KITS

鼓組清單，右邊會預覽每個墊子的波形。`↑` `↓` 選鼓組，`Enter` 載入。

內建鼓組：

| 鼓組 | 風格 |
|---|---|
| `basic` | Lo-fi hip hop，80–95 BPM |
| `liquid` | Liquid drum & bass，170–176 BPM：電鋼琴和弦（Am9、Fmaj7）、pad、sub、ride、雨聲 |
| `jungle` | Jungle，160–172 BPM：break 的大鼓和小鼓、ride、crash 和反轉 crash、reese、警笛、rave stab |
| `neuro` | 暗黑 drum & bass，172–176 BPM：硬大鼓、厚小鼓、reese、FM growl、impact、riser、zap |

每組都在 `patterns/` 附一個範例節奏：`zzla render patterns/liquid.pat -k liquid -o liquid.wav`。

F3 選單：重新掃描鼓組資料夾、新增鼓組（複製 `basic` 鼓組）。鼓組的 `kit.ini` 存檔後，zzla 會自動重新載入。

### SETTINGS

`↑` `↓` 選設定，`←` `→` 修改，`Enter` 執行（鍵位學習、按鍵測試、重新掃描錄音來源）。改完會立刻存進 `config.ini`。

| 設定 | 說明 |
|---|---|
| 語言 | `auto` 在語系（`LANG`）是 `zh` 開頭時用繁體中文，其他用英文；也可以選 `en`、`zh-TW`。改了立刻生效 |
| 音訊後端 | `auto` 依序試 JACK（PipeWire）、ALSA、PulseAudio，改了會立刻重開音訊 |
| 緩衝區大小 | 32–512 幀。越小延遲越低；有爆音就調大 |
| 鍵位預設 | `homerow`、`grid` 或 `custom` |
| 主題 | `auto` 跟著終端機的配色；另有 `tape`、`night`、`paper`、`custom` |
| 預設力度 / Shift 重音力度 | 1–127 |
| 畫面幀率 | 有動畫時的幀率，畫面靜止時完全不重畫 |
| 頂部顯示 | 示波器或頻譜（也可以按 `F2`） |
| 錄音來源 / 錄音觸發門檻 / 最長錄音 | 見上面 SAMPLE |
| 節拍器音量 / 錄音前預備拍 / 錄音量化 | 見上面 SEQ |

## 5. 全域按鍵

| 按鍵 | 功能 |
|---|---|
| `Tab` / `Shift+Tab` | 下一個 / 上一個畫面 |
| `Ctrl+Space` / `F5` | 播放 / 停止 |
| `Ctrl+R` | 錄音（SAMPLE 畫面是取樣錄音，其他畫面是疊錄） |
| `Ctrl+B` / `Ctrl+Shift+B` / `Ctrl+1`–`4` | 切換 Bank |
| `Ctrl+E` | 擦除模式 |
| `Ctrl+T` | 連按測速 |
| `Ctrl+M` | 節拍器開關 |
| `Ctrl+Z` / `Ctrl+Y` | 復原 / 重做（最多 64 步） |
| `Ctrl+S` | 儲存專案 |
| `Ctrl+O` | 匯入音訊檔 |
| `Ctrl+L` | 鍵位學習模式 |
| `Ctrl+K` | 按鍵測試 |
| `F1` / `F2` / `F3` / `F12` | 說明 / 示波器或頻譜 / 動作選單 / 效能面板 |
| `Ctrl+Q` | 離開（有未儲存的修改時要按兩次） |
| `Esc` | 返回 / 取消 |

## 6. 自訂鍵位

**預設組**
- `homerow` 是預設值，見第 3 節。
- `grid` 讓鍵盤位置對應畫面上的 4×4：`z x c v` = A01–A04，`a s d f` = A05–A08，`q w e r` = A09–A12，`1 2 3 4` = A13–A16。

**鍵位學習（`Ctrl+L`）**
1. 用方向鍵選一個墊子，或直接敲它現在的鍵。
2. 按 `Enter`，再按想要的新鍵，可以連按好幾個。
3. 按 `Enter` 完成這個墊子。`Backspace` 會清掉它的鍵。
4. 按 `Esc` 儲存並離開。結果會以 `custom` 預設組寫進 `keymap.ini`。

**按鍵測試（`Ctrl+K`）**：同時按住幾個鍵，看鍵盤一次能送出幾個。薄膜鍵盤常常會漏掉某些組合。

也可以直接改 `~/.config/zzla/keymap.ini`：

```ini
[keymap]
preset = custom

[custom]
; P01–P16 是目前 Bank 的第幾個墊子；一個墊子可以有好幾個鍵
P01 = f space
P06 = k h
P08 = semicolon
```

`;` 在這個檔案裡是註解符號，所以分號鍵要寫成 `semicolon`。其他鍵名：`comma`、`period`、`slash`、`apostrophe`、`minus`、`equal`、`bracketleft`、`bracketright`、`backslash`、`grave`、`space`，數字鍵盤是 `kp_0`–`kp_9`。

## 7. 自己做鼓組

一個鼓組就是一個文字檔 `~/.config/zzla/kits/<名稱>/kit.ini`。每個聲音可以是一小段合成配方，或是同一個資料夾裡的 WAV 檔。

```sh
zzla kit new dusty                  # 以 basic 為範本新增
$EDITOR ~/.config/zzla/kits/dusty/kit.ini
zzla kit check dusty                # 有錯會標出行號
zzla kit audition dusty -o /tmp/dusty.wav   # 把每個墊子依序渲染出來試聽
```

如果 zzla 開著，存檔後鼓組會自動重新載入。

```ini
[kit]
name = dusty
seed = 2328              ; 同樣的 seed 加同樣的配方，聲音每次都一樣

[kit.lofi]               ; 整組共用的 lo-fi 處理
bits = 12                ; 或 off
rate = 26000             ; Hz，或 off
saturate = 0.25          ; 0–1
lowpass = 9000           ; Hz，或 off
wow = 0.15               ; 緩慢的音高晃動 0–1
noise = -54              ; 底噪 dBFS，或 off

[pad.A01]
name = kick soft
role = kick              ; kick | snare | hat | clap | low | perc | fx
synth = kick-soft        ; 或：sample = file.wav
choke = 0                ; 其他墊子設定：gain pan tune mode attack release reverse velocity_sens start end

[synth.kick-soft]
layer1 = osc sine pitch 105Hz->44Hz curve 0.3 time 70ms amp decay 420ms
layer2 = noise hp 3000Hz amp decay 4ms gain -22dB
drive = 0.25
```

每個配方最多 4 層，每層是一個聲源加上幾個設定：

| | 寫法 |
|---|---|
| 聲源 | `osc sine\|tri\|square\|saw [Hz]`、`noise [white\|pink]`、`fm <載波Hz> <調變Hz> <index>`、`crackle <每秒幾下>` |
| 音高 | `pitch 110Hz`，或 `pitch 110Hz->42Hz curve 0.3 time 60ms`（音高下滑） |
| 濾波 | `lp\|hp\|bp <Hz> [q 0.1–20] [env <Hz>-><Hz>] [time <ms>]` |
| 音量包絡 | `amp [attack <ms>] decay <ms> [curve 0–1]`，或 `amp gate <ms>` |
| 其他 | `delay <ms>`（延後開始）、`gain <dB>` |

配方可用的鍵：`length`、`drive`、`gain`、`loop = 1`（做成能無縫循環的聲音，搭配墊子的 `mode = loop`），以及 `[kit.lofi]` 的任何一個鍵（只覆蓋這個聲音）。

**墊子角色約定**：
- A01–A02 放 kick
- A03 放短促的打擊聲
- A04 放低音 boom
- A05 放 snare
- A06–A07 放閉鈸和開鈸，兩個放同一個 choke 組
- A08 放拍手

這樣換鼓組時手指位置不用重記。鼓組不符合約定時，`zzla kit check` 會提醒。

更多配方範例見 [skills/zzla/SKILL.md](../skills/zzla/SKILL.md)（英文）。

## 8. Pattern 檔

Pattern 存成純文字（`patterns/01.pat` 等），也可以直接手改：

```
bpm   88
swing 57          ; 50–75 %
bars  2           ; 1、2、4 或 8
grid  16          ; 每小節幾格

A01 | x... .... x.x. .... | x... ..x. x... .... |
A05 | .... x... .... x... | .... x... .... x..o |
A06 | x.x. x.x. x.x. x.x. | x.x. x.x. x.X. x.x. |

@ A05 tick 742 vel 90   ; 不在格子上的音符（每拍 96 tick）
```

格子：`.` 休止，`o` 輕（70），`x` 一般（100），`X` 重音（127）。用 `zzla pat check file.pat` 檢查格式。

## 9. 檔案位置

| 路徑 | 內容 |
|---|---|
| `~/.config/zzla/config.ini` | 設定（SETTINGS 畫面也能改） |
| `~/.config/zzla/keymap.ini` | 鍵位 |
| `~/.config/zzla/theme.ini` | 自訂配色，主題選 `custom` 時使用 |
| `~/.config/zzla/kits/<名稱>/` | 自己的鼓組 |
| `~/.local/share/zzla/projects/default/` | 預設專案 |

`zzla <資料夾>` 會開啟那個專案，資料夾不存在就新建一個。專案裡有：
- `project.ini`：用哪個鼓組、改過的墊子、速度
- `samples/`、`patterns/`
- `exports/`、`renders/`

自訂配色：把主題設成 `custom`，然後寫 `theme.ini`：

```ini
[theme]
base   = tape            ; 從 tape、night 或 paper 開始改
accent = #ff8800         ; 其他可改的：bg fg accent2 rec ok warn kick snare hat clap low perc fx
```

## 10. 命令列

```sh
zzla [專案]                          # 開啟介面
zzla demo                            # 開啟介面並播放示範
zzla serve [專案]                    # 不開畫面，只有音訊和控制
zzla render file.pat -k 鼓組 -o out.wav [--loops N] [--16bit]
zzla kit list | new | check | build | audition | export
zzla pat check file.pat
zzla analyze file.wav [--json]       # 峰值、RMS、起音位置、長度
zzla bench [--latency] [--ui] [--seconds N]
zzla ctl <命令> …                    # 控制正在執行的 zzla
zzla mcp                             # 給 AI 應用程式用的 MCP 伺服器
zzla guide                           # 給 AI 看的說明
```

結束代碼：0 表示成功，1 表示執行失敗，2 表示參數錯誤。加 `--json` 會輸出程式好讀的格式。

## 11. 用腳本和 AI 控制

zzla（或 `zzla serve`）開著的時候，其他程式可以控制它：

```sh
zzla ctl status
zzla ctl pad.trigger A05
zzla ctl pad.set A03 tune=-2 gain=-3dB
zzla ctl pattern.set text=@groove.pat
zzla ctl transport.play
zzla ctl watch                       # 即時事件（JSON，一行一筆）
zzla ctl help                        # 所有命令
```

**能執行命令的 AI**（例如 Claude Code）：把 [skills/zzla/SKILL.md](../skills/zzla/SKILL.md) 給它，或叫它先執行 `zzla guide`。它就能自己寫鼓組和 pattern，並自己檢查。

**MCP 應用程式**：把 zzla 加成伺服器：

```json
{ "mcpServers": { "zzla": { "command": "zzla", "args": ["mcp"] } } }
```

## 12. 延遲

- **用有線耳機**：藍牙會多 100–200 ms。偵測到藍牙輸出時，zzla 會提醒你。
- **把緩衝區調小**（SETTINGS）：64 幀約 1.3 ms。有爆音就調大。
- **看實際數字**：敲幾下墊子後按 `F12`，會顯示按鍵到音訊的實測時間、回呼負載和 xrun 次數。`zzla bench --latency` 會跑完整測試，音量很小。
- **讓慢的鍵盤變快**：便宜的 USB 鍵盤（例如羅技 K120）每 8 ms 才輪詢一次，平均會多 4 ms。改成每 1 ms 輪詢：

```sh
echo 1 | sudo tee /sys/module/usbhid/parameters/kbpoll      # 先試試看：設定後把鍵盤拔掉重插
echo "options usbhid kbpoll=1" | sudo tee /etc/modprobe.d/usbhid-kbpoll.conf   # 重開機後仍然有效
```

如果之後出現掉字或卡鍵，刪掉那個檔案就會恢復原狀。

## 13. 疑難排解

| 狀況 | 怎麼辦 |
|---|---|
| 敲了沒聲音 | 把輸入法切到英文；在 PADS 畫面確認墊子有聲音 |
| 完全沒有聲音 | 按 `F12` 看「音訊」那一行；在 SETTINGS 換一個音訊後端 |
| 有爆音 | 在 SETTINGS 把緩衝區調大 |
| `hold` 墊子沒反應 | 終端機不支援 kitty 鍵盤協定，請改用 kitty、ghostty 或 foot |
| 同時按某些鍵會漏 | 用 `Ctrl+K` 測試，改用鍵盤能同時送出的鍵 |
| 鼓組載入失敗 | 執行 `zzla kit check <名稱>` 看錯在哪一行 |
