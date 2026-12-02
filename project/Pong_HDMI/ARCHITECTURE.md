# Pong_HDMI 架構

1024x768 @ 60 Hz 的 HDMI 桌球遊戲。`pong_top` 只負責時脈、按鈕轉控制向量和 HDMI 輸出（ADV7511 設定、YCbCr 4:2:2、時脈轉送都直接沿用 `VGA_Screen/hdmi` 上板驗證過的模組）；遊戲本體全部在 `pong_core`，裡面 2D 側視球桌和 3D 球桌各有一組「規則物理（`*_ctrl`）＋ 畫面（`*_draw`）」，兩組同時存在，用 SW0 選要輸出哪一個。整個設計只有一個 65 MHz 像素時脈域，遊戲邏輯每幀只在垂直遮沒期間走一步，所以不需要跨時脈域，也不會畫面撕裂。操作與規則見 [README.md](README.md)。

---

## 1. 頂層階層

![pong_top 階層](docs/hierarchy.svg)

- **只有一個時脈域**：`clk65` 用 MMCM 把 100 MHz 變成 65 MHz（VCO 975 MHz，和 `VGA_Screen` 的 `clk_gen` 相同、已上板驗證），經 BUFG 後遊戲、繪圖、HDMI、I2C 全部用它，不用處理跨時脈域。
- **`core_rst = RST and locked`**：MMCM 鎖定前像素時脈不穩，讓核心和 `adv7511_cfg` 一直保持重置，才不會從亂掉的狀態開始。
- **按鈕先轉成 `ctrl` 向量**：遊戲邏輯只認 `ctrl(6..0)`，不認按鈕。BTNR / BTNL 同時接到 3D 的左右和 2D 雙人的 P2 上下（兩種模式不會同時用到）；將來接鍵盤時只要把解出來的 `ctrl` OR 進來。
- **時脈用 ODDR 轉送**：和資料一樣從 IOB 出去，時脈與資料到 ADV7511 的延遲才一致；`CLK_INVERT` 留著當畫面有雜點時的備案。
- **`vid_en` 之前影像腳高阻抗**：ADV7511 第一次回 ACK 才驅動 `hdmi_d` 等腳，腳位萬一不對也不會去推別的晶片。

## 2. pong_core 資料流

![pong_core 資料流](docs/core_dataflow.svg)

- **輸入同步**：開關和按鈕是非同步訊號，`sync_meta` → `sync_reg` 兩級 FF 之後才給遊戲邏輯用，避免亞穩態。
- **2D、3D 各自保留狀態**：沒選到的那個 `enable = 0`，`ph` 不前進、按鍵不取樣，整個凍結；切回來可以接著玩，不需要存檔機制。
- **兩個 draw 一直在算**：`mux_reg` 每拍依 `mode3d` 挑一個，切 SW0 立刻換畫面。
- **延遲對齊**：2D 繪圖 3 拍、3D 繪圖 5 拍，2D 用 `dly2d` 補 2 拍到 `RENDER_LAT = 5`；`hs / vs / active` 要再多 1 拍（`mux_reg`），所以 `dly_sync` 是 6 拍。不對齊的話物件會往右偏，sync 和顏色也會錯位。
- **遮沒時強制輸出黑**：`rgb_out` 在 `active = 0` 時清成 0，螢幕靠遮沒期的黑色量黑色準位。
- **`status`**：依 `mode3d` 選 2D 或 3D 的 `gphase`、`paused`，給 LD1–LD5。

## 3. 2D 遊戲流程（pong2d_ctrl）

![pong2d_ctrl 遊戲流程](docs/fsm_2d.svg)

- 程式裡沒有 enum 狀態型別，流程是 `gph`（`gphase_type`，2 bit，2D / 3D 共用編碼）加上 `paused_r`；暫停只是 `GP_PLAY` 裡的子狀態，所以畫成虛線框裡的兩個狀態。
- 用 `pong_pkg` 共用的 2 bit 編碼，是為了讓 `pong_core` 的 LED 和繪圖用同一套判斷，不用分 2D / 3D 兩份。
- `gph` 只在 `s6`（每幀一次）更新，`wcnt` 在 `gph` 改變時歸 0，所以「停 60 幀」「電腦 50 幀後發球」都只是比 `wcnt`。
- 2D 雙人時兩邊都是人，發球鍵用發球方自己的「上」（`press_srv`），兩個人不會搞不清楚該誰發；BTNC 只管暫停和開新局，所以 2D 不需要暫停保護。
- 漏接（`dead5`）時 `drift = 1`，得分停頓期間球繼續飛出去；其他死球停在原地，看得出是怎麼丟分的。

## 4. 3D 遊戲流程（pong3d_ctrl）

![pong3d_ctrl 遊戲流程](docs/fsm_3d.svg)

- 狀態骨架和 2D 完全相同，差在發球鍵：3D 只有一個玩家，BTNC 同時是發球、暫停、開新局鍵。
- 因為發球和暫停共用 BTNC，電腦發球的同一瞬間按 BTNC 會一開球就暫停，所以加了 `PAUSE_GUARD`：進 `GP_PLAY` 後 15 幀內 `press_c` 不切換 `paused_r`。
- `server_p` 同時當 `p_scored` 輸出（得分方發下一球，所以兩者相同），`pong3d_draw` 用它決定得分停頓時外圈閃綠或閃紅。
- 死球時 ph5 把 `bz` 夾在 0 .. `Z_FAR`，球停在擊球面上，停頓期間看得到它從哪裡漏掉。

## 5. 遊戲邏輯只在垂直遮沒期間更新

![垂直遮沒更新時序](docs/vblank_timing.svg)

- `vga_timing` 在最後一條可視列結束後（`hcnt = 0, vcnt = 768`）送出一拍 `frame_tick`，`*_ctrl` 收到後用 `ph = 1..7` 依序算完一步，前後只要 7 個 CLK。
- 整個可見區狀態都不變，`*_draw` 每個像素讀到的都是同一份狀態，所以不會有上半幀舊位置、下半幀新位置的撕裂。
- 拆成 7 拍而不是一拍算完，是為了讓後一步用前一步的結果（例如擊球判斷用的是已經反彈過的位置），每一拍的組合邏輯也比較短，65 MHz 收得住時序。
- 遮沒期有約 51 000 個 CLK，7 拍只用掉一點點；模擬時 `GAME_TICKS > 1`，其餘步每隔 `STEP_CLKS = 16` 拍補一次，也都還在遮沒內。
- 按鍵也只在 `tick` 取樣，間隔約 16 ms，順便濾掉按鈕彈跳，不用另外的去彈跳電路。

## 6. 模組 / 檔案對照

| 模組 | 檔案 | 角色 |
|---|---|---|
| `pong_top` | `pong_top.vhd` | 頂層：MMCM、`core_rst`、按鈕 → `ctrl`、HDMI（照 `VGA_Screen/hdmi/hdmi_top`）、LED |
| `clk65` | `clk65.vhd` | MMCME2_BASE + BUFG，100 MHz → 65 MHz 像素時脈 |
| `pong_core` | `pong_core.vhd` | 輸入同步、掃描時序、遊戲步進、2D / 3D 選擇、延遲對齊、`status` |
| `pong_pkg` | `pong_pkg.vhd` | `ctrl` 位元、`gphase_type`、球桌尺寸、透視縮放表 `SCALE`、7 段數字 |
| `pong2d_ctrl` | `pong2d_ctrl.vhd` | 2D 側視球桌的規則、物理、電腦對手 |
| `pong2d_draw` | `pong2d_draw.vhd` | 2D 畫面，延遲 3 拍 |
| `pong3d_ctrl` | `pong3d_ctrl.vhd` | 3D 球桌的規則、物理、電腦對手 |
| `pong3d_draw` | `pong3d_draw.vhd` | 3D 透視畫面，延遲 5 拍 |
| `vga_timing` | `../VGA_Screen/vga_timing.vhd` | 掃描計數、`hs / vs / active`、`frame_tick` |
| `vga_pkg` | `../VGA_Screen/vga_pkg.vhd` | 時序表、`coord_type`、`rgb_type` |
| `delay_line` | `../VGA_Screen/delay_line.vhd` | 固定拍數移位暫存器（`dly2d`、`dly_sync`） |
| `hdmi_422` | `../VGA_Screen/hdmi/hdmi_422.vhd` | RGB444 → YCbCr 4:2:2，延遲 4 拍 |
| `adv7511_cfg` | `../VGA_Screen/hdmi/adv7511_cfg.vhd` | I2C 設定 ADV7511、讀 HPD、產生 `vid_en` |
| `adv7511_pkg` | `../VGA_Screen/hdmi/adv7511_pkg.vhd` | ADV7511 暫存器設定表 |
| — | `pong.xdc` | 時脈、開關、按鈕、LED 腳位（HDMI 腳位引用 `../VGA_Screen/hdmi/hdmi_adv7511.xdc`） |
| `pong_game_tb` | `pong_game_tb.vhd` | 機器人對打三局，檢查規則 |
| `pong_frame_tb` | `pong_frame_tb.vhd` | 擷取一整張畫面 |
| — | `tools/sim.py`、`tools/*.tcl` | 批次模擬、建專案、產生 bitstream、燒錄 |
