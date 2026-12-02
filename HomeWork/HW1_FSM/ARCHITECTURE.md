# HW1_FSM 架構

作業一的 FSM 版：功能和 [HW1](../HW1/ARCHITECTURE.md) 相同（counter1 0→9 上數、counter2 253→17 下數，輪流計數），但把「輪到誰」寫成正式的狀態機 `state_type = (S0, S1)`，並遵守課程規定「1 個 process 只更動 1 個訊號」。

---

## 1. 方塊圖

![hw1 方塊圖](docs/block.svg)

- 三個 process 各管一個訊號：`fsm` 只寫 `state`、`counter1` 只寫 `cnt1`、`counter2` 只寫 `cnt2`。這樣每個訊號只有一個驅動來源，看 process 名稱就知道誰會改它。
- 控制往下走（`state` 決定誰可以數），資料往上回（`cnt1` / `cnt2` 告訴 FSM 什麼時候換手），形成一個閉迴路。
- 輸出 `cnt1_o` / `cnt2_o` 只是把內部計數值接出去，方便 testbench 觀察。

## 2. FSM

![hw1 FSM 狀態圖](docs/fsm.svg)

| 狀態 | 意義 | 離開條件 | 下一狀態 |
|---|---|---|---|
| `S0` | counter1 上數，counter2 停在 253 | `cnt1 = "1001"`（9） | `S1` |
| `S1` | counter2 下數，counter1 停在 0 | `cnt2 = "00010001"`（17） | `S0` |

- `RST = '0'`（低態有效、非同步）時：`state = S0`、`cnt1 = 0`、`cnt2 = 253`。
- 為什麼 FSM 不用送「清除」訊號給計數器：計數器自己在數到底的那個邊緣歸位（9→0、17→253），而 FSM 也在同一個邊緣換狀態，兩邊剛好對齊，不會多停或少停一拍。
- 輸出只由狀態決定（Moore 型）：`S0` 時 counter1 致能、`S1` 時 counter2 致能。換手時序與 HW1 第 3 節的時序圖相同，一輪 247 拍。

---

## 檔案對照

| 檔案 | 內容 |
|---|---|
| `hw1.vhd` | FSM + 兩個計數器（3 個 process） |
| `hw1_tb.vhd` | testbench |
| `FSM.clip` | 原有的 FSM 圖剪貼檔（二進位格式） |
| `docs/*.svg` | 本文件的圖 |
