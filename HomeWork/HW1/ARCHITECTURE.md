# HW1 架構

作業一：兩個計數器交替計數。counter1 從 0 上數到 9，數完換 counter2 從 253 下數到 17，再換回 counter1，一直輪流。沒在數的那個停在起始值（counter1 = 0、counter2 = 253）。

這個資料夾有四種寫法，硬體行為幾乎一樣，差別在「輪到誰」這件事放在哪裡：

| 檔案 | entity | 「輪到誰」的表示方式 |
|---|---|---|
| `counter12_hw.vhd` | `counter12` | 在課堂 counter12 上加一個 `turn` 旗標，3 個 process（兩個計數器 + switch） |
| `counter_alt.vhd` | `counter_alt` | 同樣用 `turn`，但三個暫存器寫在同一個 process |
| `modular/counter_alt_modular.vhd` | `counter_alt` (Structural) | `turn` 包進 `alt_ctrl`，計數器做成可重用的 `up_counter` / `down_counter` |
| `counter12_noflag.vhd` | `counter12` | 不加任何訊號，直接用對方的數值判斷 |

---

## 1. 共通架構：turn 旗標 + 兩個計數器

![counter_alt 方塊圖](docs/counter_alt_block.svg)

- `turn` 是唯一的控制狀態：`'0'` 只讓 counter1 前進，`'1'` 只讓 counter2 前進，所以兩個計數器永遠不會同時動。
- 換手條件直接看「目前輪到的那個計數器是不是數到底」：counter1 = 9 或 counter2 = 17。
- `counter_alt.vhd` 把三個暫存器寫在同一個 process，是為了不讓兩個 process 驅動同一個訊號；`counter12_hw.vhd` 則是每個 process 只寫自己的訊號，合成出來的硬體相同。

## 2. turn 狀態圖

![turn 兩態狀態機](docs/turn_fsm.svg)

`turn` 其實就是一個兩態的狀態機，只是沒有用 `type ... is (...)` 宣告。把它畫出來後可以直接對照 [HW1_FSM](../HW1_FSM/ARCHITECTURE.md) 的 S0 / S1，兩張圖一模一樣，FSM 版只是把隱含的狀態寫成正式的狀態型別。

## 3. 換手時序

![換手時序圖](docs/timing.svg)

- 數到 9 的那一拍，時脈邊緣同時做兩件事：counter1 歸 0、`turn` 變 1。因為 counter2 是看「邊緣前」的 `turn`，所以它在下一拍才開始從 253 往下數 —— 這正好符合題目給的時序（`9 0 0` 對 `253 253 252`）。
- 一輪 = counter1 10 拍（0~9）+ counter2 237 拍（253~17）= 247 拍。

## 4. 模組化版本（modular/）

![modular 階層圖](docs/modular_hierarchy.svg)

- `up_counter` / `down_counter` 只知道自己的範圍（generic），用 `en` 決定能不能數，數到底時送出一拍 `done`；它們不知道另一個計數器存在。
- `alt_ctrl` 只負責「收到目前那個的 `done` 就換手」，`en1 = not turn`、`en2 = turn`。
- 好處：改計數範圍只動頂層的 `generic map`，改換手規則只動 `alt_ctrl`，兩件事互不影響。
- `done` 是組合輸出（`en = '1' and count = MAX`），和單檔版「看 count = 9 換手」是同一個時間點，所以時序與第 3 節相同。

## 5. 不加旗標的版本（counter12_noflag）

![noflag 方塊圖](docs/noflag_block.svg)

- 「輪到誰」藏在數值裡：counter2 停在 253 代表它在休息，所以 counter1 可以數；counter1 停在 0 而 counter2 不是 253，代表正在 counter2 的回合。
- counter1 數到 9 那拍 counter2 就同時踏出第一步（253→252），比第 3 節的時序早一拍，一輪是 246 拍。
- 省下一個正反器，但判斷式綁死在 253 / 9 / 0 這些常數，改範圍要兩邊一起改，也較難一眼看懂，所以之後的版本都改用明確的 `turn` / `state`。

---

## 檔案對照

| 檔案 | 內容 |
|---|---|
| `作業一說明.txt` | 題目給的時序 |
| `counter12_hw.vhd` | 課堂 counter12 改成交替計數（`-- [改]` / `-- [新增]` 標出改動） |
| `counter_alt.vhd` | 單一 process 版本 |
| `counter_alt_tb.vhd` | `counter_alt` 的 testbench |
| `counter12_noflag.vhd` | 不加旗標的版本 |
| `modular/counter_alt_modular.vhd` | 模組化版本（4 個 entity 在同一檔） |
| `modular/counter_alt_tb.vhd` | 模組化版本的 testbench |
| `docs/*.svg` | 本文件的圖 |
