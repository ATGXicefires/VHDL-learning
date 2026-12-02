# Breathing_LED 架構

HW2 呼吸燈：用 PWM 讓 EGO-XZ7 的 LD0 由暗漸亮再漸暗。整個設計是單一 entity `breathing_led`，拆成「節拍 → 亮度上下數 → 量化 → PWM 比較」四段。呼吸快慢（SW1..0）和明暗階數（SW4..2）分別作用在第一段和第三段，所以兩者可以獨立調整，改解析度不會改變呼吸週期。

---

## 1. 資料路徑

![breathing_led 資料路徑](docs/datapath.svg)

- **節拍和 PWM 分開計數**：`step_tick` 決定亮度多久變一次（毫秒級），`pwm_cnt` 每個 CLK 加 1、決定一個亮度值怎麼用占空比呈現（PWM 頻率 100 MHz / 256 ≈ 390.6 kHz，遠高於人眼能察覺的閃爍）。兩者速度差了幾千倍，混在同一個計數器裡就無法各自調整。
- **`step_max` 用查表產生**：`STEP_BASE = CLK_FREQ / 512`，一次呼吸剛好是 512 個 `step_tick`，所以 `step_max = STEP_BASE × (freq_sel + 1) − 1` 就直接對應 1～4 秒。`step_div` 用 `>=` 歸 0，是為了開關由慢切快時，已經超過新上限的 `step_cnt` 也能馬上歸 0，不會一路數到 2^24 才回來。
- **量化放在 `duty` 之後**：`duty` 永遠以 8 bit 平滑上下數，輸出前才用 `res_mask` 遮掉低位元得到 `duty_q`。若改成直接用較少位元計數，每一階的停留時間就得跟著改，呼吸週期也會變。
- **輸出用暫存器**：`pwm_out` 把 `pwm_cnt < duty_q` 的結果打一拍成 `led_r` 再接到 `led`，避免比較器的組合邏輯在計數值變化瞬間產生毛刺。
- generic `CLK_FREQ` 讓 testbench 可以設成 5120，整段呼吸在模擬裡只要 51.2 µs。

## 2. FSM：UP / DOWN

![breathing_led FSM](docs/fsm.svg)

- FSM 只負責「方向」，`duty` 的加減由 `duty_ctr` 依 `state` 執行，符合課程「一個 process 只改一個訊號」的規定。
- 兩個 process 都只在 `step_tick = '1'` 那一拍動作。`duty` 到 255（或 0）時 `duty_ctr` 停住不動，同一拍 FSM 才換向，所以端點各多停一拍：上數 255 拍 + 停 1 拍 + 下數 255 拍 + 停 1 拍 = 512 拍，正好是 `STEP_BASE` 用 512 去除的原因。
- 重置後從 `UP`、`duty = 0` 開始，也就是 LED 從全暗慢慢亮起。

---

## 模組 / 檔案對照

| 檔案 / process | 內容 |
|---|---|
| `breathing_led.vhd` | 頂層與全部邏輯，generic `CLK_FREQ`（預設 100 MHz） |
| └ `step_div` | `step_cnt[23:0]` 數到 `step_max`，產生 `step_tick` |
| └ `fsm` | `state`：UP / DOWN 換向 |
| └ `duty_ctr` | `duty[7:0]` 依 `state` 上 / 下數 |
| └ `pwm_ctr` | `pwm_cnt[7:0]` 0→255 循環 |
| └ `pwm_out` | `pwm_cnt < duty_q` → `led_r` |
| └ 併行敘述 | `step_max`、`res_mask` 查表，`duty_q = duty and res_mask` |
| `breathing_led.xdc` | 腳位：CLK = Y9、SW7 = RST、SW1..0 = `freq_sel`、SW4..2 = `res_sel`、LD0 = `led` |
| `breathing_led_tb.vhd` | testbench，`CLK_FREQ = 5120`，依序測 256 階、16 階、2 階、4 倍週期 |
| `breathing_led_tb_behav.wcfg` | 波形視窗設定 |
| `docs/*.svg` | 本文件的圖 |
