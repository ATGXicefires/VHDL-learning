# LED_PingPong 架構

在 EGO-XZ7 的 8 顆直排 LED 上做的雙人對打遊戲：BTNU 守 LD7、BTND 守 LD0，球每走一格移一顆 LED，打回一次就加速 1/8，先拿 4 分獲勝。整個設計是單一 entity `led_pingpong`，球和分數條都直接存成 LED 圖樣（one-hot 球、移入 `'1'` 的分數條），不需要再從「位置 / 分數」解碼。玩法與燒錄步驟見 [README.md](README.md)。

---

## 1. 方塊圖

![led_pingpong 方塊圖](docs/block.svg)

- **按鍵整形分三段**：`sync_meta` → `sync_reg` 兩級 FF 先擋住亞穩態；再每 10 ms（`samp_tick`）取樣一次存進 `btn_q`，彈跳通常小於 5 ms，會夾在兩次取樣之間，所以不需要另外做去彈跳計數器；最後 `btn_sync and not btn_q` 只在按下那次取樣產生 1 個 CLK 的 `press_u` / `press_d`。
- **`press_srv` 只看發球方**：它依 `server` 從 `press_u` / `press_d` 二選一。因為得分方發下一球，遊戲結束時 `server` 也剛好是贏家，所以「發球」和「開新局」共用同一條訊號，輸家怎麼按都沒反應。
- **擊球判定是純組合邏輯**：只有球朝自己飛來（`dir` 對、`state = PLAY`）時按鍵才算數。端點按到是 `hit`；球還沒到就按是 `early`；球在端點、`step_tick` 到了還沒按是 `miss`。`early` 和 `miss` 合成對方的 `point_u` / `point_d`。
- **球速**：`hit` 時 `step_max ← step_max − step_max/8`（一格時間 ×7/8），下限 `STEP_MIN` = 1/12 s，再快人就反應不過來。擊中同時把 `step_cnt` 歸 0，讓對方拿到完整一格的時間；離開 `PLAY` 就回初速 0.25 s。
- **球在端點那拍不移位**：`hit` 或 `miss` 和 `step_tick` 同拍時，`dir` 還沒反向，若照舊移位，one-hot 的唯一一個 `'1'` 會被移出去，球就消失了。
- **輸出經暫存器**：`led_out` 依 `state` 選圖樣（`SERVE` 閃球、`PLAY` 顯示球、其他顯示分數條，`OVER` 時贏家半邊用 `mask_u` / `mask_d` 遮成 4 Hz 閃爍），再打一拍輸出，避免狀態切換瞬間的毛刺讓 LED 閃一下。

## 2. FSM：SERVE / PLAY / SCORE / OVER

![led_pingpong FSM](docs/fsm.svg)

- **SERVE**：`ball`、`dir` 每拍都被設成發球端與朝向對方，所以重置或回到 SERVE 時不用另外初始化球。開機 `server = '0'`，由下方先發。
- **PLAY**：唯一會產生得分的狀態；判定訊號都帶 `state = PLAY` 條件，其他狀態亂按不會誤判。
- **SCORE**：`show_ctr` 只在 SCORE 數，數到 `SHOW_MAX`（約 1 秒）產生 `show_done`。此時 `game_end = bar_u(0) or bar_d(3)`，也就是分數條是否長到另一端，所以獲勝分數由分數條長度（半邊 4 顆）決定，沒有額外的比分比較器。
- **OVER**：`new_game = (state = OVER) and press_srv`，同一拍清空兩條分數條並回 SERVE；`server` 刻意不重設，上一局贏家先發。

---

## 模組 / 檔案對照

| 檔案 / process | 內容 |
|---|---|
| `led_pingpong.vhd` | 頂層與全部邏輯，generic `CLK_FREQ`（預設 100 MHz） |
| └ `sync_meta`、`sync_reg` | 按鍵 2 級 FF 同步 → `btn_sync[1:0]` |
| └ `samp_div`、`btn_prev` | 10 ms 取樣節拍 `samp_tick`、上一次取樣 `btn_q`，組合出 `press_u` / `press_d` |
| └ `step_div`、`speed_ctr` | `step_cnt[26:0]`、`step_max[26:0]` → `step_tick`；擊中加速 |
| └ `ball_ctr`、`dir_ctr`、`server_ctr` | 球位置 `ball[7:0]`、方向 `dir`、發球方 `server` |
| └ `bar_u_ctr`、`bar_d_ctr` | 分數條 `bar_u[3:0]`（LD7..4）、`bar_d[3:0]`（LD3..0） |
| └ `show_ctr`、`fsm` | 比分顯示計時 `show_done`、狀態 `state` |
| └ `blink_div`、`led_out` | 2 Hz / 4 Hz 閃爍、`led_r[7:0]` 輸出暫存器 |
| `led_pingpong.xdc` | 腳位：CLK = Y9、SW7 = RST、BTNU = T18、BTND = R16、LD7..0 |
| `led_pingpong_tb.vhd` | 自我檢查 testbench，打完一整局 |
| `tools/sim.py` | 批次執行 xsim |
| `tools/create_project.tcl`、`tools/build.tcl`、`tools/program.tcl` | 重建專案、合成到 bitstream、燒錄 |
| `docs/*.svg` | 本文件的圖 |
