# VGA_Screen 架構

HW3 VGA 掃描：EGO-XZ7（xc7z020）的 100 MHz 經 MMCM 產生 4 種像素時脈，`vga_core` 全部跑在像素時脈上，用 8 個畫面產生器輸出色塊、灰階、2D 圖形、圖片 ROM、3D 物體、CD 彈跳與空氣曲棍球，經 mode 多工器和輸出級送到 JA2 的自製電阻 DAC。核心刻意和 `vga_top` 分開，所以 testbench 可以直接餵像素時脈，HDMI 版（`hdmi/hdmi_top`）也能原封不動重用同一個核心。操作方式、接線與驗證結果見 [README.md](README.md)。

## 模組階層

![vga_top 模組階層](docs/hierarchy.svg)

- `clk_gen` 直接例化 `MMCME2_BASE`（VCO 975 MHz 同時除出 25 / 40 / 65 / 108.33 MHz），再用 3 顆 `BUFGMUX_CTRL` 依 `res_sel` 選一個；`BUFGMUX_CTRL` 會等新舊時脈都在低電位才切，所以非同步的開關可以直接接 S，不會產生毛刺。
- `core_rst = RST · locked`：MMCM 鎖定前像素時脈不穩，讓整個核心保持重置。
- sw / btn 是非同步輸入，進 `vga_core` 先過 2 級 FF；按鈕只在 `frame_tick` 取樣（約 16 ms 一次），本身就濾掉彈跳，物件也只在垂直遮沒期間改變，畫面不撕裂。
- 狀態類模組（`btn_ctrl`、`cd_ctrl`、`hockey_ctrl`）和繪圖器分開：前者每個 frame 才更新一次，後者每個像素都要出結果；`cd_ctrl`、`hockey_ctrl` 也會收 `btn_s` 和 `frame_tick`，圖上為了版面只畫出 `btn_ctrl` 的那條。
- `vga_timing` 的 x / y / h_size / v_size / frame_tick 經同一條匯流排送給所有繪圖器；每個繪圖器後面接一條 `delay_line`，補到相同延遲再進 `mode_mux`。

## 像素管線與時序對齊

![像素管線與時序對齊](docs/pipeline.svg)

- 各繪圖器的運算量差很多：色塊只要比較（2 拍），3D 球要算二次式、開根號、貼圖、打光（14 拍），所以延遲（`vga_pkg` 的 `LAT_*`）各不相同。
- 每個繪圖器後面的 `delay_line` 補 `RENDER_LAT − LAT_*` 拍，全部對齊到 `RENDER_LAT = 16`；`mode_mux` 再暫存 1 拍（第 17 拍）。
- 好處是 hs / vs / active 只需要一條固定 17 拍的 `sync_pad`：如果改成依 mode 切換 sync 的延遲，切換那一瞬間同步脈衝會跳動，螢幕會短暫失去同步。
- `x(1:0)`、`y(1:0)` 跟著 sync 一起延遲，給輸出級的 4×4 Bayer 抖動查門檻；輸出級再暫存 1 拍，VGA 腳在第 18 拍出來。HDMI 版再經 `hdmi_422` 4 拍（第 22 拍）。
- `delay_line` 不接 RST：有重置的移位暫存器推論不成 SRL，會多吃很多 FF。

## 空氣曲棍球比賽階段 FSM

![hockey_ctrl phase FSM](docs/hockey_fsm.svg)

- `hockey_ctrl` 每個 CLK 都從目前狀態算出「下一個 frame」，逐級暫存約 30 拍，`frame_tick` 時一次寫回；所以 phase 的轉移條件全部帶 `frame_tick`，中間各級不用對齊延遲。
- `PH_GOAL` 停 `GOAL_WAIT = 60` 個 frame（約 1 秒）讓玩家看清楚誰進球，結束時由失分方開球（`do_serve`），有人先到 `WIN = 7` 分就進 `PH_OVER`。
- 暫停（`paused_r`）不另開狀態，只是 `PH_PLAY` 裡 `run` 的條件；進球那一拍會強制清掉，避免同一拍按下的暫停一路帶到下一局。
- `enable`（mode = 111）是每個條件的前提：切去看別的模式時整個凍結，電腦不會趁你不在偷進球。
- 重置後 `size_q = 0` 不等於任何解析度，第一個 `frame_tick` 一定觸發 `res_changed` 而開球，物件位置才會配合實際解析度。
- `cd_ctrl` 沒有明顯的狀態流程（只有暫停切換、反彈換色與撞角落閃爍計數），所以不另畫 FSM。

## HDMI 版模組階層

![hdmi_top 模組階層](docs/hdmi_hierarchy.svg)

- `hdmi_top` 重用同一份 `clk_gen` 與 `vga_core`，同一個 bitstream 同時輸出 VGA（JA2）與 HDMI（板上 U12 ADV7511 → J12），展示時哪個接口能用就接哪個。
- ZedBoard 式接法只接了 16 條資料線，所以 `hdmi_422` 把 RGB 4:4:4 轉成 YCbCr 4:2:2（Cb / Cr 交替、色度先 [1 2 1]/4 低通），再由 ADV7511 內部 CSC 轉回 RGB。
- `adv7511_cfg` 用 I²C 寫初始化表並定期讀 HPD；它同樣跑在像素時脈上，不必處理跨時脈域。
- ADV7511 回 ACK 之前 `vid_en = 0`，影像腳全部高阻抗：腳位最初是照 ZedBoard 推定的，萬一猜錯也不會去推不明的腳。
- 像素時脈經 `ODDR` 從 IOB 轉送，和資料的輸出 FF 走同樣的路徑，兩者延遲才一致；有雜點時可用 `CLK_INVERT` 反相。

## ADV7511 I²C 設定 FSM

![adv7511_cfg I²C FSM](docs/adv7511_fsm.svg)

- 每個狀態都由 bit 時段組成：1 個時段 = 4 個 1/4 SCL 週期（`qph` 0..3），`step` 是時段結束；SCL / SDA 只拉低或放開（open drain），輸出先經暫存器，避免組合邏輯突波被 slave 當成 SCL 邊緣。
- 開機先等 `T_POWER` 讓 ADV7511 上電，再做 bus clear（9 個 SCL + STOP），讓重置前卡在半個 byte 的 slave 放開 SDA。
- `job` 決定 STOP 之後做什麼：CLEAR → READ（讀 0x42 拿 HPD）→ WRITE（逐筆寫 `INIT_TABLE`）；寫完 `LAST` 才 `ok_r ← 1` 進 `ST_POLL`，之後每 `T_POLL` 讀一次 HPD，HPD 從 0 變 1（剛插上螢幕）就整張表重寫。
- 任何一個 byte 收到 NACK 都走 `ST_STOP → ST_RETRY`，`ok_r`、`hpd_r` 清 0，等 `T_RETRY` 後從 bus clear 重來；`vid_en` 一旦成功過就保持 1，晶片暫時沒回應也不會關掉影像。
- `nxt` 是一串有優先序的 `when ... else`：ACK 先判斷 nak，STOP 先判斷 nak → RETRY，再判斷是否回 POLL，其餘才回 START 做下一筆。

## 模組 / 檔案對照

| 模組 | 檔案 | 角色 |
|---|---|---|
| `vga_top` | [vga_top.vhd](vga_top.vhd) | VGA 版頂層：腳位、`core_rst`、`OUT_BITS`（4 或 1 bit）裁切 |
| `clk_gen` | [clk_gen.vhd](clk_gen.vhd) | MMCM + 3 顆 BUFGMUX_CTRL，依 `res_sel` 產生像素時脈 |
| `vga_core` | [vga_core.vhd](vga_core.vhd) | 輸入同步、所有子模組、mode 多工、Bayer 抖動輸出級 |
| `vga_timing` | [vga_timing.vhd](vga_timing.vhd) | h / v 計數、hs / vs / active、x / y、`frame_tick` |
| `vga_pkg` | [vga_pkg.vhd](vga_pkg.vhd) | 4 種解析度時序表、`RENDER_LAT` 與各 `LAT_*`、按鈕編號 |
| `delay_line` | [delay_line.vhd](delay_line.vhd) | 固定拍數移位暫存器（SRL），對齊管線延遲 |
| `btn_ctrl` | [btn_ctrl.vhd](btn_ctrl.vhd) | 色塊 / 2D 圖形位置大小、3D 角度與物體選擇 |
| `rgb_blocks` | [rgb_blocks.vhd](rgb_blocks.vhd) | R / G / B 三個矩形色塊（LAT 2） |
| `gray_bars` | [gray_bars.vhd](gray_bars.vhd) | 8 色條與 R / G / B / 灰 16 階漸層（LAT 2） |
| `shape2d` | [shape2d.vhd](shape2d.vhd) | 橢圓 / 圓 / 三角形，空心或實心（LAT 5） |
| `image_rom` | [image_rom.vhd](image_rom.vhd)、[image_rom_pkg.vhd](image_rom_pkg.vhd) | 480×480 4 bit 灰階圖片存在 Block RAM（LAT 4） |
| `ball3d` | [ball3d.vhd](ball3d.vhd)、[rot3d_rom_pkg.vhd](rot3d_rom_pkg.vhd) | 3D 球 / 橄欖球，橢球光線投射（LAT 14） |
| `tetra3d` | [tetra3d.vhd](tetra3d.vhd) | 3D 正四面體，邊函數 + 背面剔除（LAT 6） |
| `cd_ctrl` | [cd_ctrl.vhd](cd_ctrl.vhd) | CD 彈跳的位置、反彈、換色、撞角落閃爍 |
| `cd_draw` | [cd_draw.vhd](cd_draw.vhd) | 畫 CD，彩虹反光查 `ATAN_ROM`（LAT 6） |
| `hockey_ctrl` | [hockey_ctrl.vhd](hockey_ctrl.vhd) | 空氣曲棍球規則、phase FSM、電腦玩家、球的物理 |
| `puck_hit` | [puck_hit.vhd](puck_hit.vhd) | 球槌對球的碰撞（`hockey_ctrl` 例化 2 次串接） |
| `hockey_draw` | [hockey_draw.vhd](hockey_draw.vhd) | 場地、球、球槌、七段比分（LAT 5） |
| `game_rom_pkg` | [game_rom_pkg.vhd](game_rom_pkg.vhd) | `cd_draw` 的 `ATAN_ROM` 與 `puck_hit` 的 `NORM_X` / `NORM_Y` 查表（由 tools/gen_rom.py 產生） |
| `hdmi_top` | [hdmi/hdmi_top.vhd](hdmi/hdmi_top.vhd) | HDMI 版頂層：VGA + HDMI 同時輸出、ODDR 時脈轉送、三態影像腳 |
| `hdmi_422` | [hdmi/hdmi_422.vhd](hdmi/hdmi_422.vhd) | RGB 4:4:4 → YCbCr 4:2:2（延遲 4 拍） |
| `adv7511_cfg` | [hdmi/adv7511_cfg.vhd](hdmi/adv7511_cfg.vhd) | I²C 主控 FSM：初始化表、HPD 輪詢、NACK 重試 |
| `adv7511_pkg` | [hdmi/adv7511_pkg.vhd](hdmi/adv7511_pkg.vhd) | ADV7511 位址、`INIT_TABLE`、CSC 係數 |
