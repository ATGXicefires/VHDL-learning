# LAB 8：I2C 合成水果（Fruit_Merge_I2C）

在 EGO-XZ7（xc7z020clg484-1）上做的 I2C 實驗，用一個「水果掉進箱子、同等級相碰就合成更大一顆」的小遊戲當載體，經板上 HDMI（J12）輸出 1024x768 @ 60 Hz。

- **主題（1M ↔ 1S）**：按鈕不直接進遊戲。I2C master「M1 控制器」每個 frame 讀按鈕，用 I2C 寫進 slave 0x42「遊戲引擎」。
- **Bonus ①（多 M ↔ 多 S）**：匯流排上有多個 master、多個 slave。M2「記分橋」每個 frame 從 0x42 讀分數，再寫進 slave 0x43「記分板」，螢幕右邊的 SCORE / NEXT 只看記分板。M1 和 M2 同一拍開始，所以每個 frame 都會真的發生一次**仲裁**。
- **Bonus ②（畫面可視化）**：螢幕下方畫出擷取到的一筆 I2C 交易：SCL / SDA 波形，每個 bit 依種類上底色（START/STOP、位址、R/W、ACK、NACK、資料），每個 byte 標上 hex 值，仲裁輸掉的瞬間畫一條紅線。
- **第三方裁判（證明這真的是 I2C）**：Zynq PS 裡 Xilinx 做好的兩個**硬體 I2C 控制器**也接上這條匯流排，和自己寫的 master / slave 對講，結果印在電腦終端機上。見第 1 節。
- **PS → APB 暫存器 → 自己的 master → slave → LED**：PS 經 AXI APB Bridge 寫自己寫的 APB slave（2 個暫存器），master M4 把這兩個值經 I2C 寫進 LED slave 0x44 的 2 個暫存器，點亮 LED。見第 1.1 節。

I2C master / slave 都是自己寫的（`i2c_master.vhd`、`i2c_slave.vhd`），沒有用 IP。HDMI 的部分（ADV7511 設定、YCbCr 4:2:2、時脈轉送）直接沿用 [Pong_HDMI](../Pong_HDMI/README.md) / [VGA_Screen](../VGA_Screen/README.md) 上板驗證過的模組。設計細節見 [ARCHITECTURE.md](ARCHITECTURE.md)。

---

## 1. 怎麼證明這是 I2C

自己寫的 master 只和自己寫的 slave 講話，從外面看無法判定線上跑的是不是 I2C：換成任何自創協定，拔線、晃線的效果都一樣。所以要找一個**照 I2C 規格做、但不是自己寫的**對象來溝通。

同一顆 XC7Z020 的 PS（ARM 那一半）裡有兩個 Xilinx 做在矽晶片上的硬體 I2C 控制器（Cadence IP）。PS 程式只是照 Zynq 技術手冊設定它們的暫存器，START、位址比對、ACK、仲裁、clock stretching 全是硬體自己做的，判讀對錯的不是自己的 VHDL：

| PS 控制器 | 角色 | 驗證什麼 |
|---|---|---|
| I2C0 | master | 讀 0x42 的 ID `A5` 和分數、0x43 的 ID `5C`；鍵盤指令寫進 0x42 → 驗證**自己的 slave** |
| I2C1 | slave 0x50 | 收 M3 寫來的分數，M3 來讀時回終端機上打的值 → 驗證**自己的 master** |

![PS 當裁判](docs/ps_referee.svg)

### 測試步驟

1. 接好 4 條杜邦線（第 2 節），燒錄（第 7 節），打開終端機（115200 8N1）。終端機印出 `0x42 ID=A5 OK`：Xilinx 的硬體 master 讀得到自己寫的 **slave**。PS 每秒都會讀一次，但結果有變（分數、OK ↔ NO ACK、回的值）才印，沒變時約 30 秒印一次證明還在讀；打 `#` 到打完 2 位 hex 之間不會插進別的行。
2. 玩遊戲：終端機上的 `SCORE` 跟著變，`[PS I2C1 slave] FPGA M3 wrote: ...` 也同步收到 M3 寫的分數：自己寫的 **master** 能寫進標準 I2C slave。
3. **在終端機打 `#` 加任意 2 位 hex**，例如 `#7E`。撥 SW5，LED 亮成 `0111 1110`，螢幕也顯示 `PS SLAVE 50 SAYS 7E`：自己的 master 讀到了一個 FPGA 事先不可能知道的值。
   再打 `#01` 和 `#0F` 比較：**第 2 位就是遊戲的重力**，`#01` 水果慢慢飄下來，`#0F` 往下衝，螢幕顯示 `GRAVITY 1` / `GRAVITY F`。M3 讀回的值不只顯示在 LED，還真的被遊戲用上了。
4. **在終端機按鍵盤的 ← → 或 A D 和空白鍵**：水果左右移動、掉落。指令走的是 Xilinx 硬體 master → 自己寫的 slave。螢幕的 `PS REMOTE CMDS` 會跟著加。
5. 拔掉 26 或 28 的杜邦線：終端機立刻報 `NO ACK`，螢幕顯示 `PS SLAVE 50 NO ACK`，LED 不再更新；接回去就恢復。PS 沒有內部迴路可走。
6. 終端機偶爾會出現 `lost arbitration ..., retried`：Xilinx 的控制器和自己的 master 真的在同一條線上仲裁，而且雙方都照規格退讓。
7. APB 那條路（第 1.1 節）：撥 SW5 和 SW4，打 `L` 加 2 位 hex（例如 `L5A`），LED 亮成 `0101 1010`，再按 `B` 讓它閃。

### 1.1 PS 寫暫存器：APB → 自己的 master → slave → LED

![APB 路徑](docs/apb_path.svg)

要做出的路徑：PS → 2 個暫存器 → I2C master ═ SCL / SDA ═ I2C slave → 2 個暫存器 → LED。

- **APB（AMBA Advanced Peripheral Bus）**：ARM 給低速周邊暫存器用的匯流排。一筆傳輸固定 2 拍：SETUP（`PSEL = 1`）擺好位址和資料，ACCESS（`PENABLE = 1`）才寫進去。Zynq PS 對 PL 只開 AXI（`M_AXI_GP0`），所以中間放 Xilinx 的 **AXI APB Bridge**；APB 之後的 slave（`apb_regs.vhd`）是自己寫的。
- **PS 看到的位址**：`0x43C0_0000` 起 4 KB。

| 位址 | 名稱 | 讀 / 寫 | 內容 |
|---|---|---|---|
| `0x43C00000` | REG0 | 讀寫 | 要送到 0x44 暫存器 0 的值（LED） |
| `0x43C00004` | REG1 | 讀寫 | 要送到 0x44 暫存器 1 的值（bit 0 = 閃爍） |
| `0x43C00008` | STAT | 唯讀 | bit 31..16 M4 成功次數、bit 1 上次 NACK、bit 0 忙 |
| `0x43C0000C` | ID | 唯讀 | `0x41504231`（"APB1"），開機時 PS 先讀這個確認 |

- PS 寫 REG0 或 REG1，**M4**（自己寫的 `i2c_master`）就送 `W 0x44 [00][REG0][REG1]`，把兩個值寫進 **LED slave 0x44**（`fm_led_slave.vhd`）的暫存器 0、1。撥 SW5 + SW4，LED 就是 0x44 暫存器 0 的值；暫存器 1 的 bit 0 = 1 時約 1 Hz 閃爍。
- 寫完後 PS 讀 STAT 等 M4 送完，再用自己的硬體 I2C0 讀回 0x44 的兩個暫存器，印 `MATCH`。所以資料真的走 I2C 到了 slave，不是只存在 APB 這邊。
- 終端機的樣子：

```
L5A
[PS APB -> M4  ] W 0x43C00000 = 5A, 0x43C00004 = 00 -> M4 W 0x44 [00][5A][00] OK (M4 sent 1x)
[PS I2C0 master] read back 0x44 [00..01] = 5A 00 MATCH - flip SW5 + SW4 to see the LEDs
```

## 2. 接線（單板 I2C）

匯流排拉到 JA2（Pi-CON，樹莓派 40 pin 排法，3.3 V），分成三組腳位：

| JA2 腳 | FPGA 腳 | 訊號 |
|---|---|---|
| 19 | Y11 | master 側 SCL（M1、M2、M3） |
| 21 | Y10 | master 側 SDA |
| 23 | AB6 | slave 側 SCL（0x42、0x43） |
| 24 | AB4 | slave 側 SDA |
| 26 | AB7 | PS 側 SCL（PS 的 I2C0 + I2C1，經 EMIO） |
| 28 | W6 | PS 側 SDA |
| 20、25、30 | — | GND（示波器 / 邏輯分析儀的地線） |

用 **4 條杜邦線接 19–23、21–24、26–19、28–21**，三組就連成一條真正的 open-drain 匯流排：每個裝置只會把線拉低或放開，高電位靠 FPGA 內建的上拉電阻。拔掉 19–23 或 21–24，M1 / M2 會收到 NACK；拔掉 26–19 或 28–21，PS 就離開匯流排。

- 沒有杜邦線時，撥 **SW3（內部迴路）** 也能玩，FPGA 的兩側在晶片裡直接接起來；PS 不經過內部迴路。
- 示波器接 19（SCL）、21（SDA）就能看到真的 I2C 波形，SCL 約 100 kHz。
- 內建上拉約 10–40 kΩ，100 kHz 夠用；想讓上升邊緣更陡，可以另外接 4.7 kΩ 到 3.3 V。
- **不要碰 JA2-1、17（3.3 V）和 2、4（5 V）**，也不要用 22 腳（還沒確認）。

## 3. 操作

### 開關

| 開關 | 功能 |
|---|---|
| SW7 | 撥上 = 運作，撥下 = 重置 |
| SW0 | 凍結波形（畫面停在目前這筆交易） |
| SW1 | 只顯示有仲裁的交易 |
| SW2 | M2 晚半個 frame 才開始（不會和 M1 撞，當對照組） |
| SW3 | 內部迴路（沒接杜邦線也能玩） |
| SW4 | LED 狀態頁；SW5 撥上時改成選 LED slave 0x44 |
| SW5 | LED 顯示 PS slave 0x50 回的值；和 SW4 一起撥上 = LED slave 0x44（APB 那條路） |

### 按鈕（經 M1 走 I2C 進遊戲）

| 按鈕 | 功能 |
|---|---|
| BTNL / BTNR | 游標左右移動（按住連續移動） |
| BTNC | 放下游標上的水果 |
| BTNU | 重新開始 |

### 電腦鍵盤（終端機，經 PS 的 I2C0 走 I2C 進遊戲）

| 按鍵 | 功能 |
|---|---|
| ← → 或 A D | 游標左右移動（按住連續移動） |
| 空白鍵 | 放下 |
| R | 重新開始 |
| `#` + 2 位 hex | 改 PS slave 0x50 回給 M3 的值，例如 `#7E`；第 2 位是重力（`1` 最輕、`F` 最重、`0` = 預設 6） |
| `L` + 2 位 hex | 經 APB 寫 REG0 → M4 → LED slave 0x44，例如 `L5A`（撥 SW5 + SW4 看） |
| `B` | 切換 REG1 的 bit 0：0x44 的 LED 閃爍 / 不閃 |

### LED

| SW5 = 1、SW4 = 1 | SW5 = 1、SW4 = 0 | SW5 = 0、SW4 = 0 | SW5 = 0、SW4 = 1 |
|---|---|---|---|
| LD7..LD0 = LED slave 0x44 暫存器 0（PS 經 APB 寫、M4 送過來的） | LD7..LD0 = M3 從 PS slave 0x50 讀回的值 | LD7..LD0 = 分數低 8 bit（記分板 slave 0x43 收到的值） | LD0 MMCM 鎖定、LD1 M1 NACK、LD2 M2 NACK、LD3 剛發生仲裁、LD4 遊戲結束、LD5 警戒、LD6 ADV7511 設定完成、LD7 偵測到 HDMI 螢幕 |

## 4. 遊戲規則

- 游標上的水果會跟著 L / R 移動，按 C 放下。放下後約 0.4 秒才能放下一顆。
- 共 10 個等級（L0 最小，L9 最大），顏色和半徑見畫面左邊的等級表。下一顆隨機出現 L0–L3，小的機率較高。
- 兩顆**同等級**的水果碰在一起，就在中間合成一顆高一級的；分數依等級加（表上的 +1、+3、…）。兩顆 L9 合成會一起消失，加 100 分。
- 水果有重力，會滾、會堆、會互相推擠，箱子最多同時 24 顆。
- 重力 = M3 從 PS slave 0x50 讀回的值的低 4 bit，單位 1/16 像素 / frame²：`0` 用預設的 6，`1` 到 `F` 就是 1 到 15。沒人打 `#` 時 PS 回 `00`，遊戲和原本一樣；M3 讀不到 0x50（PS 沒接）時，重力停在最後讀到的值。
- 已經放下超過 1 秒的水果，頂端高過紅色虛線，虛線就開始閃；連續 2 秒都這樣，遊戲結束（GAME OVER），按 U 重來。

## 5. 匯流排上的裝置

| 裝置 | 誰寫的 | 角色 | 做什麼 |
|---|---|---|---|
| M1（master） | 自己 | 控制器 | 每個 frame：`W 0x42 [0x00][按鈕]` |
| M2（master） | 自己 | 記分橋 | 每個 frame：`W 0x42 [0x10]`、`Sr`、`R 0x42` 讀 4 byte；成功後 `W 0x43 [0x00][4 byte]` |
| M3（master） | 自己 | PS 橋 | 每個 frame 的 1/4 處：`W 0x50 [4 byte]`（M2 讀到的那 4 byte），STOP 後 `R 0x50` 讀 1 byte |
| M4（master） | 自己 | APB 橋 | PS 經 APB 寫 REG0 / REG1 時：`W 0x44 [0x00][REG0][REG1]`；仲裁輸了就重送 |
| 0x42（slave） | 自己 | 遊戲引擎 | 寫 0x00 = 按鈕；寫 0x01 = 遠端指令（bit 同按鈕）；讀 0x10–0x13 = 分數高、分數低、狀態、等級；讀 0x1F = `0xA5` |
| 0x43（slave） | 自己 | 記分板 | 0x00–0x03 = 分數高、分數低、狀態、等級（M2 寫進來）；讀 0x1F = `0x5C` |
| 0x44（slave） | 自己 | LED 板 | 0x00 = LED 值、0x01 = 模式（bit 0 閃爍），M4 寫進來；讀 0x1F = `0x4C` |
| PS I2C0（master） | Xilinx 硬體 | 裁判 | 每秒（結果有變才印）：`R 0x42 [0x1F]`、`R 0x42 [0x10]` ×4、`R 0x43 [0x1F]`；按鍵時 `W 0x42 [0x01][指令]`；`L` / `B` 之後 `R 0x44 [0x00]` ×2 |
| PS I2C1（slave 0x50） | Xilinx 硬體 | 裁判 | 收 M3 寫的 4 byte；被讀時回終端機設定的值 |

狀態 byte：bit 7 遊戲結束、bit 6 警戒、bit 5 箱子滿、bit 3..0 最高等級。等級 byte：高 4 bit 是游標上的等級，低 4 bit 是 NEXT 的等級。

**仲裁**：M1 和 M2 在同一個 frame_tick 出發，同一拍送出 START。第 1 個 byte（`0x42 + W`）完全一樣，第 2 個 byte M1 送 `0x00`、M2 送 `0x10`，到 bit 4 才不同：M2 放開 SDA 想送 1，卻讀到 M1 拉成的 0，就知道自己輸了，立刻放開匯流排，等 M1 送 STOP 後再重來。贏的 M1 完全不受影響，送出去的波形沒被破壞，這就是 I2C 仲裁「不破壞資料」的特性。畫面上的 `ARB LOST` 每個 frame 加 1；撥 SW2 錯開後就不再增加（PS 偶爾撞到時還是會加）。

## 6. 畫面

![preload](docs/screen_preload.png)

- **中間**：箱子、紅色警戒虛線、游標和往下的導引線。
- **左邊**：10 個等級的顏色和分數，已經合成到的等級會亮起來；下面是開關和按鈕說明，撥上的開關變綠色。
- **右邊**：
  - `NEXT` 和 `SCORE`：從記分板 0x43 來的，數字有在動，就證明資料走過 I2C。
  - I2C 統計：M1、M2、M3 成功次數、仲裁輸幾次、NACK 幾次，都是 hex。
  - 粉紅色的幾行和 PS 有關：`M3 PS LINK OK`、`PS SLAVE 50 SAYS xx  GRAVITY g`（M3 讀回的值，和由它決定的重力）、`PS REMOTE CMDS`（遊戲收到幾個鍵盤指令）。
  - 匯流排模式（杜邦線 / 內部迴路）和鍵盤說明。
  - 黃色的 `APB M4 W44  LED xx MODE m`：LED slave 0x44 收到的兩個暫存器；M4 收不到 ACK 時變紅色 `NO ACK`。
- **下面**：I2C 波形帶。每個 frame 擷取一筆交易（frame_tick 後的第一個 START）。1 個像素 0.62 µs，1 個 bit 約 16 個像素。
  - 底色：灰 = START / STOP、藍 = 位址、紫 = R/W、綠 = ACK、紅 = NACK、橘 = 資料。
  - byte 標籤：位址顯示成 `42W`，資料顯示成 hex；沒收到 ACK 時後面加 `N`。
  - 粉紅直線：有 master 在這裡輸掉仲裁。

PS 沒接上（或 PS 程式沒在跑）時，M3 收不到 ACK，遊戲照常：

![nops](docs/screen_nops.png)

## 7. 建置、燒錄、模擬

需要 Vivado 2026.1 和 ARM 編譯器 `arm-none-eabi-gcc`。這台電腦用的是 Arm 官方的 [Arm GNU Toolchain](https://developer.arm.com/downloads/-/arm-gnu-toolchain-downloads) 14.2.rel1（`arm-gnu-toolchain-14.2.rel1-mingw-w64-x86_64-arm-none-eabi.zip`），解壓到 `D:\arm-gnu-toolchain-14.2`。

PS 程式不經過 Vitis：這套 Vitis 2026.1 缺 Zynq-7000 的支援檔，建不出 platform，而且安裝資料夾要系統管理員權限才能補。所以 `ps_app/` 是 bare metal 程式（自己的 `startup.S`、`lscript.ld`，直接寫 PS 的 I2C / UART 暫存器），用 Arm 的編譯器直接編，放在晶片內的 OCM 執行，不用 DDR。

FPGA（含 PS 的 block design），最後會匯出 `fm_top.xsa`：

```powershell
vivado -mode batch -source tools/create_project.tcl
```

```powershell
vivado -mode batch -source tools/build.tcl
```

PS 程式（`ps_app/main.c` → `ps_app/ps_app.elf`；`ps_app/ps7_init.tcl` 直接從 `fm_top.xsa` 取出）：

```powershell
python tools/build_ps.py
```

燒錄 bitstream 並執行 PS 程式（xsdb，PL 和 PS 一起）：

```powershell
D:\Vivado\2026.1\Vivado\bin\xsdb.bat tools/program.tcl
```

或直接雙擊 `一鍵燒錄\Fruit_Merge_I2C.bat`。偵測不到 FPGA 時，先把 SW8 全部撥 ON 再重新上電。燒好後用終端機（PuTTY、Tera Term 或 VS Code Serial Monitor）開板上 USB-UART 的 COM 埠，115200 8N1。

模擬（Vivado xsim，結果在 `sim_out/`）：

```powershell
python tools/sim.py i2c
```

```powershell
python tools/sim.py bus
```

```powershell
python tools/sim.py phys
```

```powershell
python tools/sim.py presets
```

| 指令 | 內容 |
|---|---|
| `i2c` | `i2c_tb`：2 master + 2 slave。測寫入讀回、5 byte 寫入、NACK、同一拍開始的仲裁（同一 slave、不同 slave）、錯開 3 拍開始的時脈同步、起跑時間差從 -4 到 +4 個 1/4 bit 逐拍掃過，印 `i2c_tb PASS` |
| `bus` | `fm_bus_tb`：M1 / M2 / M3 + 遊戲 + 記分板，PS 的兩個控制器用替身（`ps_slave_model` 會 clock stretching）。測 M3 寫 0x50、讀回外面決定的值、PS master 和 M1 同時開始時輸掉仲裁並重試、遠端指令只放下 1 顆、遠端 L 移動距離、讀 ID `A5`、0x50 不在時不影響遊戲；APB 讀 ID、寫 REG0 / REG1 後 M4 把值送到 0x44（STAT 忙 → 不忙、讀回 REG0、閃爍）、PS master 讀回 0x44、M4 和 M1 / M2 同一拍出發時輸掉仲裁再重送，印 `fm_bus_tb PASS` |
| `phys` | `fm_phys_tb`：落地停住、同級合成、14 顆堆疊不互相陷進去、清空，印 `fm_phys_tb PASS` |
| `frame <preset>` | `fm_frame_tb`：擷取一整張畫面存成 PNG。preset 有 `empty`、`preload`、`drops`（真的經 I2C 按按鈕放水果）、`stagger`、`nojumper`、`nops`（PS 沒接）、`loop` |
