# LAB 8：I2C 合成水果（Fruit_Merge_I2C）

在 EGO-XZ7（xc7z020clg484-1）上做的 I2C 實驗，用一個「水果掉進箱子、同等級相碰就合成更大一顆」的小遊戲當載體，經板上 HDMI（J12）輸出 1024x768 @ 60 Hz。

- **主題（1M ↔ 1S）**：按鈕不直接進遊戲。I2C master「M1 控制器」每個 frame 讀按鈕，用 I2C 寫進 slave 0x42「遊戲引擎」。
- **Bonus ①（多 M ↔ 多 S）**：匯流排上共有 2 個 master、2 個 slave。M2「記分橋」每個 frame 從 0x42 讀分數，再寫進 slave 0x43「記分板」，螢幕右邊的 SCORE / NEXT 只看記分板。兩個 master 同一拍開始，所以每個 frame 都會真的發生一次**仲裁**。
- **Bonus ②（畫面可視化）**：螢幕下方畫出擷取到的一筆 I2C 交易：SCL / SDA 波形，每個 bit 依種類上底色（START/STOP、位址、R/W、ACK、NACK、資料），每個 byte 標上 hex 值，仲裁輸掉的瞬間畫一條紅線。

I2C master / slave 都是自己寫的（`i2c_master.vhd`、`i2c_slave.vhd`），沒有用 IP。HDMI 的部分（ADV7511 設定、YCbCr 4:2:2、時脈轉送）直接沿用 [Pong_HDMI](../Pong_HDMI/README.md) / [VGA_Screen](../VGA_Screen/README.md) 上板驗證過的模組。設計細節見 [ARCHITECTURE.md](ARCHITECTURE.md)。

---

## 1. 接線（單板 I2C）

匯流排拉到 JA2（Pi-CON，樹莓派 40 pin 排法，3.3 V），分成 master 側和 slave 側兩組腳位：

| JA2 腳 | FPGA 腳 | 訊號 |
|---|---|---|
| 19 | Y11 | master 側 SCL |
| 21 | Y10 | master 側 SDA |
| 23 | AB6 | slave 側 SCL |
| 24 | AB4 | slave 側 SDA |
| 20、25 | — | GND（示波器 / 邏輯分析儀的地線） |

用 **2 條杜邦線接 19–23、21–24**，兩側就連成一條真正的 open-drain 匯流排：每個裝置只會把線拉低或放開，高電位靠 FPGA 內建的上拉電阻。拔掉任何一條線，master 會收到 NACK，畫面和 LED 都會顯示。

- 沒有杜邦線時，撥 **SW3（內部迴路）** 也能玩，兩側在晶片裡直接接起來。
- 示波器接 19（SCL）、21（SDA）就能看到真的 I2C 波形，SCL 約 100 kHz。
- 內建上拉約 10–40 kΩ，100 kHz 夠用；想讓上升邊緣更陡，可以另外接 4.7 kΩ 到 3.3 V。
- **不要碰 JA2-1、17（3.3 V）和 2、4（5 V）**，也不要用 22 腳（還沒確認）。

## 2. 操作

### 開關

| 開關 | 功能 |
|---|---|
| SW7 | 撥上 = 運作，撥下 = 重置 |
| SW0 | 凍結波形（畫面停在目前這筆交易） |
| SW1 | 只顯示有仲裁的交易 |
| SW2 | M2 晚半個 frame 才開始（不會和 M1 撞，當對照組） |
| SW3 | 內部迴路（沒接杜邦線也能玩） |
| SW4 | LED 顯示頁 |

### 按鈕（經 M1 走 I2C 進遊戲）

| 按鈕 | 功能 |
|---|---|
| BTNL / BTNR | 游標左右移動（按住連續移動） |
| BTNC | 放下游標上的水果 |
| BTNU | 重新開始 |

### LED

| SW4 = 0 | SW4 = 1 |
|---|---|
| LD7..LD0 = 分數低 8 bit（記分板 slave 0x43 收到的值） | LD0 MMCM 鎖定、LD1 M1 NACK、LD2 M2 NACK、LD3 剛發生仲裁、LD4 遊戲結束、LD5 警戒、LD6 ADV7511 設定完成、LD7 偵測到 HDMI 螢幕 |

## 3. 遊戲規則

- 游標上的水果會跟著 L / R 移動，按 C 放下。放下後約 0.4 秒才能放下一顆。
- 共 10 個等級（L0 最小，L9 最大），顏色和半徑見畫面左邊的等級表。下一顆隨機出現 L0–L3，小的機率較高。
- 兩顆**同等級**的水果碰在一起，就在中間合成一顆高一級的；分數依等級加（表上的 +1、+3、…）。兩顆 L9 合成會一起消失，加 100 分。
- 水果有重力，會滾、會堆、會互相推擠，箱子最多同時 24 顆。
- 已經放下超過 1 秒的水果，頂端高過紅色虛線，虛線就開始閃；連續 2 秒都這樣，遊戲結束（GAME OVER），按 U 重來。

## 4. 匯流排上的裝置

| 裝置 | 角色 | 每個 frame 做什麼 |
|---|---|---|
| M1（master） | 控制器 | `W 0x42 [0x00][按鈕]` |
| M2（master） | 記分橋 | `W 0x42 [0x10]`、`Sr`、`R 0x42` 讀 4 byte；成功後 `W 0x43 [0x00][4 byte]` |
| 0x42（slave） | 遊戲引擎 | 寫 0x00 = 按鈕；讀 0x10–0x13 = 分數高、分數低、狀態、等級；讀 0x1F = `0xA5` |
| 0x43（slave） | 記分板 | 0x00–0x03 = 分數高、分數低、狀態、等級（M2 寫進來）；讀 0x1F = `0x5C` |

狀態 byte：bit 7 遊戲結束、bit 6 警戒、bit 5 箱子滿、bit 3..0 最高等級。等級 byte：高 4 bit 是游標上的等級，低 4 bit 是 NEXT 的等級。

**仲裁**：M1 和 M2 在同一個 frame_tick 出發，同一拍送出 START。第 1 個 byte（`0x42 + W`）完全一樣，第 2 個 byte M1 送 `0x00`、M2 送 `0x10`，到 bit 4 才不同：M2 放開 SDA 想送 1，卻讀到 M1 拉成的 0，就知道自己輸了，立刻放開匯流排，等 M1 送 STOP 後再重來。贏的 M1 完全不受影響，送出去的波形沒被破壞，這就是 I2C 仲裁「不破壞資料」的特性。畫面上的 `ARB LOST` 每個 frame 加 1；撥 SW2 錯開後就不再增加。

## 5. 畫面

![preload](docs/screen_preload.png)

- **中間**：箱子、紅色警戒虛線、游標和往下的導引線。
- **左邊**：10 個等級的顏色和分數；已經合成到的等級會亮起來。
- **右邊**：
  - `NEXT` 和 `SCORE`：從記分板 0x43 來的，數字有在動，就證明資料走過 I2C。
  - I2C 統計：M1 成功次數、M2 成功次數、仲裁輸幾次、NACK 幾次，都是 hex。
  - 匯流排模式和開關說明。
- **下面**：I2C 波形帶。每個 frame 擷取一筆交易（frame_tick 後的第一個 START）。1 個像素 0.62 µs，1 個 bit 約 16 個像素。
  - 底色：灰 = START / STOP、藍 = 位址、紫 = R/W、綠 = ACK、紅 = NACK、橘 = 資料。
  - byte 標籤：位址顯示成 `42W`，資料顯示成 hex；沒收到 ACK 時後面加 `N`。
  - 粉紅直線：有 master 在這裡輸掉仲裁。

## 6. 建置、燒錄、模擬

```powershell
vivado -mode batch -source tools/create_project.tcl
```

```powershell
vivado -mode batch -source tools/build.tcl
```

```powershell
vivado -mode batch -source tools/program.tcl
```

或直接雙擊 `一鍵燒錄\Fruit_Merge_I2C.bat`。偵測不到 FPGA 時，先把 SW8 全部撥 ON 再重新上電。

模擬（Vivado xsim，結果在 `sim_out/`）：

```powershell
python tools/sim.py i2c
```

```powershell
python tools/sim.py phys
```

```powershell
python tools/sim.py presets
```

| 指令 | 內容 |
|---|---|
| `i2c` | `i2c_tb`：2 master + 2 slave。測寫入讀回、5 byte 寫入、NACK、同一拍開始的仲裁（同一 slave、不同 slave）、錯開 3 拍開始的時脈同步，印 `i2c_tb PASS` |
| `phys` | `fm_phys_tb`：落地停住、同級合成、14 顆堆疊不互相陷進去、清空，印 `fm_phys_tb PASS` |
| `frame <preset>` | `fm_frame_tb`：擷取一整張畫面存成 PNG。preset 有 `empty`、`preload`、`drops`（真的經 I2C 按按鈕放水果）、`stagger`、`nojumper`、`loop` |
