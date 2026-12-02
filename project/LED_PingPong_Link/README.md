# 雙板 LED 來回擊球（LED_PingPong_Link）

[LED_PingPong](../LED_PingPong/README.md) 的雙板版本：**EGO-XZ7** 和 **ZedBoard** 的 LED 接成一條 16 格的球道，球從一塊板子跑到另一塊，每塊板子各一位玩家，兩塊同時顯示比分。

板子之間只接**兩條線：一條雙向訊號線（中間串 1 kΩ）＋ 一條 GND**。

---

## 1. 兩塊燒同一個檔案

EGO-XZ7 的時脈、開關、按鈕、LED 腳位和 ZedBoard 完全相同，而且 EGO 的 JA2 第 19 腳和 ZedBoard 的 Pmod JA 第 1 腳都是 FPGA 的 `Y11`（都在 3.3 V 的 bank 13）。所以兩塊板子燒的是**同一個 `link_top.bit`**，用 SW0 決定這塊是主機還是從機。

另一台電腦（接 ZedBoard 的那台）只需要這一個 `link_top.bit`，不用原始碼，也不用重新合成，只要裝有 Vivado 或 Vivado Lab（Hardware Manager）就能燒。

## 2. 接線

| | EGO-XZ7 | | ZedBoard |
|---|---|---|---|
| **GND** | JA2（Pi-CON）第 **20** 腳 | ── 杜邦線 ── | Pmod **JA** 第 **5** 腳 |
| **訊號** | JA2（Pi-CON）第 **19** 腳 | ── **1 kΩ** ── | Pmod **JA** 第 **1** 腳 |

- EGO 的 JA2 是樹莓派排法：19、20 是同一排相鄰的兩支（第 10 排），19 的正上方（17）是 **3.3 V**，1、2、4 是 **3.3 V / 5 V**，不要碰到。
- ZedBoard 的 Pmod JA：上排 1～4 是訊號、**5 = GND、6 = 3.3 V**；下排 7～10 訊號、11 = GND、12 = 3.3 V。第 1 腳看板子上的「1」標記。不要碰到 6、12。
- **順序：先燒錄、再接 GND、最後接訊號線；拆的時候反過來（先拔訊號、最後拔 GND）。**
  兩塊板子接在不同電腦上，兩台電腦的地電位可能不一樣（筆電用兩孔充電器時更明顯），先接 GND 讓兩邊的地拉平，訊號線才不會先吃到這個電位差。

## 3. 燒錄

兩塊各自在自己的電腦上燒：

- 這台（EGO-XZ7）：SW8 全部撥 ON 再上電，然後雙擊 [`一鍵燒錄/LED_PingPong_Link.bat`](../../一鍵燒錄/LED_PingPong_Link.bat)，或在專案根目錄執行 `vivado -mode batch -source tools/program.tcl`。
- 另一台（ZedBoard）：開 Vivado → Open Hardware Manager → Open Target → Auto Connect → Program Device，選 `link_top.bit`。

燒錄是走 JTAG，存在 FPGA 的 SRAM，斷電就消失，不會寫進 flash。

## 4. 操作

| 開關 / 按鈕 | 功能 |
|---|---|
| SW7 | 撥上 = 運作，撥下 = 重置 |
| SW0 | 撥上 = **主機**，撥下 = **從機**。兩塊一定要撥成不同（建議 EGO 主機、ZedBoard 從機，反過來也可以） |
| BTND | 本板玩家：擊球、發球、贏了之後開新局 |

主機板上跑整個遊戲（球的位置、比分、速度都只存在主機），從機板只是遠端的「1 顆按鍵 + 8 顆 LED」，所以兩塊顯示的比分不可能對不起來。

## 5. 玩法

兩塊板子的 LD7 相接，每位玩家守**自己板子的 LD0**：

```
主機玩家 → LD0 LD1 … LD7 ║ LD7 … LD1 LD0 ← 從機玩家
           ──── 主機 ────   ──── 從機 ────
```

規則和原版 LED_PingPong 一樣：

1. **發球**：球停在發球方的 LD0 閃爍，發球方按 BTND 發球，另一方按了沒有反應。開機由主機先發，之後由得分方發球，開新局時由上一局的贏家先發。
2. **擊球**：球走到自己的 LD0 時按 BTND 打回去。每打回一次球速加快 1/16（原版 1/8：格數加倍後初速只有原版一半，用原版的比例 4 球就到最快）。初速一格 0.125 秒，最快一格 1/12 秒；球走完 16 格的時間和原版走完 8 格一樣。
3. **失分**：
   - **太早按**：球朝自己飛來、但還沒到自己的 LD0 就按（球還在對方板子上時按也算）。
   - **漏接**：球已經到 LD0，但在下一格時間到之前沒按。

   球飛離自己時按鍵沒有作用。
4. **比分**：每得一分兩塊板子都顯示比分約 1 秒，**每塊都從自己的角度看**：下半 4 顆（從 LD0 往上）是自己的分數，上半 4 顆（從 LD7 往下）是對手的分數。
5. **結束**：先得 4 分的人獲勝，兩塊板子上贏家那半邊都會閃爍。贏家按 BTND 清除比分並開新局。

## 6. LED

| 圖樣 | 意義 |
|---|---|
| LD4+LD3 和 LD6+LD1 交替閃 | **還沒連上**（另一塊沒燒、沒上電、SW0 撥成一樣，或線沒接好） |
| 一顆在閃 | 等待發球 |
| 一顆在跑 | 比賽中 |
| 從兩端長出來的條 | 比分 |

比賽中斷線（約 50 ms 收不到對方），兩塊都會變成等待圖樣，遊戲凍結；線接回去會從原來的地方繼續。

## 7. 為什麼不會燒板

- 訊號線是 **open-drain**：FPGA 只會把線**拉到 0** 或**放開（高阻抗）**，從來不會主動輸出 1；高電位是兩端 FPGA 內部的上拉電阻（XDC 的 `PULLUP true`）。所以兩塊板子不管怎麼設定（兩塊都是主機、兩塊都是從機、同時在送），最壞也只是兩邊一起拉低，不會有一邊推高、一邊拉低的短路。
- 中間串的 **1 kΩ**：就算不小心接到 3.3 V 或 5 V 腳，電流也只有幾 mA。
- 輸出設成 `DRIVE 4`、`SLEW SLOW`：50 kbit/s 用不到強驅動。
- 兩塊都在 3.3 V 的 bank（EGO bank 13、ZedBoard bank 13），電壓一樣。

## 8. 連線協定

`onewire_link.vhd`，50 kbit/s 半雙工主從：

- 一框 18 位元，先送 bit 0，和 UART 一樣：起始位 `0`、8 位資料、8 位「資料 xor 送方 KEY」、停止位 `1`。
- 主機每 1 ms 送一框（從機要顯示的 8 顆 LED）；從機收到有效框後隔 2 位元回一框（自己的 BTND）。
- 主機和從機的 KEY 不同（`11111111` / `01011010`），兩塊都設成主機時收到對方的框也對不上，不會誤以為連上。
- 收端：2 級 FF 同步、在每個位元中間取樣；自己在送的時候不收（open-drain 會讀回自己的波形）。
- 50 個框（50 ms）都沒收到有效框才算斷線：偶爾一框被雜訊打壞不會讓遊戲停一下。
- 上拉只有約 10～40 kΩ，上升邊約 1 µs，一位元 20 µs，餘裕很大。

## 9. 檔案

| 檔案 | 內容 |
|---|---|
| `link_top.vhd` | 頂層：SW0 選主從、open-drain 線、LED 選本地遊戲或收到的圖樣、等待圖樣 |
| `pingpong16.vhd` | 16 格遊戲本體，由 `LED_PingPong/led_pingpong.vhd` 改寫，加上斷線凍結 |
| `onewire_link.vhd` | 單線主從協定 |
| `link_pingpong.xdc` | 腳位約束（兩塊板子共用） |
| `link_pingpong_tb.vhd` | 兩個 `link_top` 接同一條線的自我檢查 testbench（另有兩個都設主機的一組，確認不會誤連） |
| `link_top.bit` | 產生好的 bitstream，兩塊板子都燒這個 |
| `tools/sim.py` | 批次執行 xsim，通過時印出 `link_pingpong_tb PASS` |
| `tools/create_project.tcl` | 重建 `LED_PingPong_Link.xpr` |
| `tools/build.tcl` | 合成、實作、產生 bitstream 並複製成根目錄的 `link_top.bit`，報告輸出到 `sim_out/` |
| `tools/program.tcl` | JTAG 燒錄 `link_top.bit` |

## 10. 模擬、建置

以下指令都在專案根目錄執行。

```
python tools/sim.py
vivado -mode batch -source tools/create_project.tcl
vivado -mode batch -source tools/build.tcl
```

testbench 用 resolved `std_logic` 加 `'H'` 模擬兩端的上拉，會檢查：連線建立、球跨板、擊回 / 漏接 / 太早按的計分、兩塊比分互為上下顛倒、斷線時凍結且接回後繼續、打完一局開新局、線上從未出現強 `'1'`，以及兩塊都設主機時不會誤連。
