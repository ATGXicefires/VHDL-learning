# 雙板合成水果對戰（Fruit_Duel_I2C）

**EGO-XZ7** 和 **ZedBoard** 各接一台 HDMI 螢幕，各玩一局合成水果。合成出大顆的，就經 **I2C** 把垃圾水果丟進對方的箱子；先爆掉的人輸。

兩塊板子之間只有一條 I2C 匯流排：**SCL、SDA、GND 三條線**。兩塊都是 master，也都是 slave，所以跨板的 ACK / NACK、仲裁、斷線重連都是真的。

![對戰畫面](docs/screen_play.png)

---

## 1. 接線

| | EGO-XZ7 | | ZedBoard | FPGA 腳 |
|---|---|---|---|---|
| **GND** | JA2（Pi-CON）第 **20** 腳 | ── 杜邦線 ── | Pmod **JA** 第 **5** 腳 | |
| **SCL** | JA2 第 **19** 腳 | ── **1 kΩ** ── | Pmod JA 第 **1** 腳 | Y11 |
| **SDA** | JA2 第 **21** 腳 | ── **1 kΩ** ── | Pmod JA 第 **3** 腳 | Y10 |

- **順序：兩塊都先燒錄 → 接 GND → 接 SCL、SDA。拆的時候反過來，GND 最後拔。** 兩塊板接在不同電腦上，地電位可能不同，先接 GND 才能拉平。
- 不要碰 EGO JA2 的 1、17（3.3 V）、2、4（5 V），以及 ZedBoard JA 的 6、12（3.3 V）。
- 不要再外接 4.7 kΩ 上拉電阻。它會和串聯的 1 kΩ 分壓，讓低電位離門檻太近；內建上拉在 100 kHz 已經夠用。
- **ZedBoard JA3 = Y10 是查網路資料來的，還沒在板子上實測。** 第一次接線前先斷電，對照板上標示或原理圖確認。Y11（JA1）在 [LED_PingPong_Link](../LED_PingPong_Link/README.md) 已經用過。

### 為什麼不會燒板

- 兩條線都是 **open-drain**：FPGA 只會拉到 0 或放開，從不主動輸出 1。不管開關怎麼撥，最壞只是兩邊一起拉低，不會對推。
- 中間串的 **1 kΩ**：就算誤接到 3.3 V 或 5 V，電流也只有幾 mA。
- 兩塊用的都是 bank 13，固定 3.3 V。

## 2. 燒錄

兩塊燒**同一個** `duel_top.bit`，各自在自己的電腦上燒：

- EGO-XZ7：SW8 全部撥 ON 再上電，雙擊 [`一鍵燒錄/Fruit_Duel_I2C.bat`](../../一鍵燒錄/Fruit_Duel_I2C.bat)。
- ZedBoard：把 `duel_top.bit` 複製過去，開 Vivado（或 Vivado Lab）→ Open Hardware Manager → Auto Connect → Program Device。

只用到 FPGA（PL），不需要 PS 程式。燒錄存在 SRAM，斷電就消失。

### 第一次上板的順序

這個設計**還沒在實體板子上跑過**，建議一關一關來：

1. **EGO 單獨**：撥 SW3（單機練習），按 U 開始，確認畫面和操作。
2. **ZedBoard 單獨**：同樣做一次。這套 HDMI 輸出只在 EGO-XZ7 上驗證過，ZedBoard 是第一次；撥 SW4 看 LD6（ADV7511 設定完成）、LD7（偵測到螢幕）。
3. 兩塊接線，SW0 一塊撥下、一塊撥上，SW3 都撥下。螢幕右邊出現綠色 `LINK OK`。

## 3. 操作

| 開關 | 功能 |
|---|---|
| SW7 | 撥上 = 運作，撥下 = 重置 |
| SW0 | 撥下 = **P1**（slave 0x42），撥上 = **P2**（slave 0x43）。兩塊要撥成不同 |
| SW1 | 波形只顯示自己輸掉仲裁的那幾筆 |
| SW2 | 碰撞模式：故意和對方同時起跑（只撥一塊，見第 5 節） |
| SW3 | 單機練習，不需要對手 |
| SW4 | LED 改顯示狀態 |
| SW5 | 凍結波形 |

| 按鈕 | 功能 |
|---|---|
| BTNL / BTNR | 移動 |
| BTNC | 放下 |
| BTNU | 準備 / 再來一局 |

| LED | SW4 撥下 | SW4 撥上 |
|---|---|---|
| LD7..LD0 | 排隊的垃圾有幾顆就亮幾顆 | LD7 偵測到螢幕、LD6 ADV7511 設定完成、LD5 剛輸掉仲裁、LD4 對方有 ACK、LD3 收得到對方、LD2 SDA 電位、LD1 SCL 電位、LD0 時脈鎖定 |

## 4. 規則

- 兩邊都按 U 準備好，就一起開局。
- 同等級的水果相碰會合成高一級，計分同 [Fruit_Merge_I2C](../Fruit_Merge_I2C/README.md)。
- **攻擊**：合成出 L4 以上就送垃圾給對方。

  | 合成出 | L4 | L5 | L6 | L7 | L8 | L9 | 兩顆 L9 相消 |
  |---|---|---|---|---|---|---|---|
  | 送幾顆 | 1 | 1 | 2 | 2 | 3 | 4 | 6 |

- 收到的垃圾先排隊（畫面左邊紅色 `INCOMING`），約每 1/3 秒從隨機位置掉一顆 L0 ～ L2。
- **輸**：有水果超過紅色虛線連續 2 秒，或箱子塞滿 24 顆連續 2 秒。同時爆掉算平手。
- **斷線**：兩邊都暫停，顯示 `LINK LOST`。接回後從原處繼續，斷線瞬間送出的攻擊會補上。
- 對方在對戰中重置，這一局就取消。

## 5. 怎麼看 I2C

螢幕下方是真的從線上擷取的波形，每個 frame 一筆。`43W` 是 P1 寫給 P2，`42W` 是 P2 寫給 P1。

- **ACK / NACK**：拔掉 SDA 或 SCL，波形上的位址後面出現 `N`，`NACK` 開始增加。
- **仲裁**：兩塊板各走各的 frame，平常幾乎不會剛好同時起跑。把**其中一塊**的 SW2 撥上（建議撥 P1 那塊），它會算準時間和對方搶同一條線，某幾個 frame 就會撞在一起。
  - 兩邊的位址 byte 只差最後一個位址 bit：寫往 0x42 的送 0、寫往 0x43 的送 1，所以**輸的永遠是 P1**，它會自動重送，遊戲不受影響。
  - 在 **P1 的螢幕**上看 `ARB LOST` 增加；P1 的 SW1 也撥上，波形就停在有仲裁的那幾筆，粉紅線是放棄的瞬間。
  - SW2 撥在 P2 也會撞、`ARB LOST` 一樣增加，但 P1 撞的是自己的第 2 筆，而波形每個 frame 只抓第 1 筆，所以看不到粉紅線。

![仲裁](docs/screen_collide.png)

## 6. 連不上時

看螢幕右邊的紅字，再撥 SW4 看 LED：

| 現象 | 可能原因 |
|---|---|
| 兩塊都是 `RIVAL NOT HEARD`，LD1、LD2 都亮 | 線沒接到對的腳，或 SW0 撥成一樣（看 `YOU ARE P1 / P2`） |
| `RIVAL DOES NOT ACK` | 收得到對方，但對方不回：對方沒接好 SDA，或 GND 沒接 |
| LD1 或 LD2 一直不亮 | 那條線被拉在低電位：碰到 GND 或接錯腳 |
| 時好時壞、NACK 一直增加 | 線太長或接觸不良；先縮短到 20 cm 左右 |
| 顯示 `NO RIVAL` | 還沒連上；只想練習就撥 SW3 |

HDMI 沒畫面時看 LD6、LD7；有畫面但有雜點，把 `duel_top` 的 `CLK_INVERT` 改成 `true` 重新產生。

## 7. 檔案

| 檔案 | 內容 |
|---|---|
| `duel_top.vhd` | 頂層：時脈、I2C 腳位、HDMI、LED |
| `duel_core.vhd` | 65 MHz 核心，把下面的模組接起來 |
| `duel_link.vhd` | 板間 I2C：交易排程、收方暫存器、連線判斷、碰撞模式 |
| `duel_i2c_master.vhd` | I2C master，和 `Fruit_Merge_I2C` 的 `i2c_master` 邏輯相同，處理了兩塊板時脈不同時的起跑問題（見 [ARCHITECTURE.md](ARCHITECTURE.md) 第 3 節） |
| `duel_game.vhd` | 規則：操作、計分、對戰狀態、垃圾 |
| `duel_draw.vhd` | 畫面 |
| `duel_pkg.vhd` | I2C 位址、狀態、攻擊表 |
| `duel.xdc` | 腳位（兩塊板共用） |
| `duel_top.bit` | 產生好的 bitstream |
| `duel_link_tb.vhd`、`duel_tb.vhd`、`duel_frame_tb.vhd` | testbench |

其餘（物理、I2C slave、波形擷取、字型、HDMI、65 MHz 時脈）直接引用 `../Fruit_Merge_I2C`、`../VGA_Screen`、`../Pong_HDMI`，三個資料夾要放在一起才能建置。

## 8. 模擬、建置

都在專案根目錄執行：

```
python tools/sim.py link
python tools/sim.py sweep
python tools/sim.py duel
python tools/sim.py presets
vivado -mode batch -source tools/create_project.tcl
vivado -mode batch -source tools/build.tcl
```

| 指令 | 檢查什麼 |
|---|---|
| `link` | 兩塊時脈不同的板子互相讀寫、碰撞模式、剪斷 SCL / SDA 再接回、SW0 撥成一樣、重置 |
| `sweep` | 起跑時間差從 0 到 79 拍逐拍掃過，每一種都不能有交易失敗 |
| `duel` | 開局、攻擊顆數完全相符（含斷線和累計繞回）、勝 / 負 / 平手、對方重置、單機模式 |
| `presets` | 9 種畫面截圖，存到 `sim_out/*.png`，需要幾分鐘 |

`build.tcl` 時序沒過就不會更新 `duel_top.bit`。
