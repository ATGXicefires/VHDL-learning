# LED_PingPong_Link 架構

EGO-XZ7 與 ZedBoard 用**一條訊號線 + GND** 連起來，兩塊各 8 顆 LED 接成 16 格球道。兩塊板子的時脈、開關、按鈕、LED 腳位相同，連線腳也剛好都是 `Y11`，所以燒**同一個 `link_top.bit`**，只靠 SW0 分主從。遊戲只在主機上跑（`pingpong16`），從機只是遠端的「1 顆按鍵 + 8 顆 LED」，這樣比分只有一份，兩塊不可能顯示得對不起來；兩塊之間的資料由 `onewire_link` 用 open-drain 半雙工協定搬運。

## 雙板系統

![雙板系統圖](docs/system.svg)

- 線只接 EGO JA2-19 ↔ ZedBoard Pmod JA1（中間串 1 kΩ）和 JA2-20 ↔ JA5 的 GND：兩塊板子在不同電腦上，線越少、越不可能接錯燒板。
- 線是 open-drain，只會拉低或放開、高電位靠兩端 `PULLUP`，所以兩塊不管怎麼設定（都設主機、同時在送）也不會一邊推高一邊拉低。
- 主機每 1 ms 把從機該亮的 8 顆 LED（`led_s`）送過去，從機收到後回傳自己的 BTND；球道是主機 LD0 = `ball(0)` 到從機 LD0 = `ball(15)`，兩塊在 LD7 相接。
- 兩塊撥成同一個角色時，KEY 不同讓校驗永遠對不上，`link_ok` 保持 0，兩塊都顯示等待圖樣，而不是誤以為連上。

## link_top 階層

![link_top 階層](docs/hierarchy.svg)

- `run = link_ok and master`：從機板上的 `pingpong16` 也存在（同一個 bit 檔），但 `run = 0` 讓它停在開機狀態，不會亂動。
- 主機送 `led_s`、從機送 `"0000000" & btn_sync`，都經同一個 `tx_data` 埠；從機的按鍵在主機端變成 `rx_data(0)` 接到 `btn_s`。
- `btn_d` 直接接 `btn_m`，因為 `pingpong16` 內部自己做 2 級 FF 同步與 10 ms 取樣；`link_top` 另外同步一份 `btn_sync` 是給從機送出用。
- `led_out` 三選一：斷線時顯示 LD4+LD3 ↔ LD6+LD1——球只有一顆、比分條一定貼著 LD7 / LD0 長，遊戲中不會出現這兩種圖樣，一看就知道是沒連上。
- 三態只寫 `'0'` / `'Z'`，`line_in` 寫成比較而不是直接讀 `link`：模擬時上拉是 `'H'`，直接拿去比 `'1'` 會不成立。

## pingpong16 狀態機

![pingpong16 FSM](docs/fsm.svg)

- 得分方發下一球，所以遊戲結束時 `server` 正好是贏家，發球和開新局都只看同一個 `press_srv`。
- 只有球朝自己飛來時按鍵才有作用：`early` 是球還沒到自己 LD0 就按，`miss` 是到了 LD0 卻等到下一個 `step_tick` 都沒按；球飛走時亂按不算犯規。
- 擊中時 `step_cnt` 歸 0，打回去後對方才有完整一格的時間；每次加速 1/16（格數是原版兩倍、初速只有一半，用原版 1/8 的比例 4 球就到最快），下限 CLK/12。
- `game_end = bar_s(0) or bar_m(3)`：分數條長到另一端就結束，獲勝分數由半邊 4 顆 LED 決定。
- 斷線時 `run = 0` 讓所有狀態原地凍結（按鍵不算、`step_cnt` / `show_cnt` 停住），接回後從原處繼續，比分不會在對方看不到時顯示完。

## onewire_link 封包與收發

![onewire 封包與收發](docs/onewire.svg)

- 一框 18 位元、bit 0 先送，和 UART 一樣：起始位 `0`、`tx_data`、`tx_data xor 送方 KEY`、停止位 `1`；KEY 主從不同（`11111111` / `01011010`），收端用 `peer_key` 驗，兩塊都設主機時就對不上。
- 一位元 2000 CLK（20 µs）：內部上拉只有約 10～40 kΩ、上升邊約 1 µs，位元時間取大才有餘裕。
- TX / RX 都沒有另外的狀態型別：`tx_left` / `rx_left` 為 0 就是閒置，非 0 就是忙；收端第一次等半個位元，之後每位元取在中間，起始位中間已回高就當雜訊放棄。
- 自己在送的時候不收（`tx_idle = 1` 且 `low_r = 0` 才能 `rx_start`），因為 open-drain 會讀回自己送出的波形；`line_low` 也用暫存器輸出，避免組合邏輯毛刺被對方當成起始位。
- 從機收到有效框後等 2 位元才回，讓主機的停止位走完、接收端回到閒置；50 框（50 ms）都沒有有效框才算斷線，偶爾一框被雜訊打壞不會讓遊戲停一下，斷線時 `rx_r` 清 0，從機按鍵不會卡在「按著」。

## 模組 / 檔案對照

| 模組 / 檔案 | 角色 | 圖 |
|---|---|---|
| `link_top.vhd`（`link_top`） | 頂層：SW0 / BTND 同步、`run` 與 `tx_data` 選擇、open-drain 三態、等待圖樣、LED 三選一 | [system](docs/system.svg)、[hierarchy](docs/hierarchy.svg) |
| `pingpong16.vhd`（`game: pingpong16`） | 16 格遊戲本體：SERVE / PLAY / SCORE / OVER、擊球判定、加速、比分條；`run = 0` 時凍結 | [fsm](docs/fsm.svg) |
| `onewire_link.vhd`（`comm: onewire_link`） | 單線主從協定：18 位元框、XOR KEY 校驗、位元中間取樣、50 ms 斷線判定 | [onewire](docs/onewire.svg) |
| `link_pingpong.xdc` | 兩塊共用的腳位：CLK `Y9`、SW7 `M15`、SW0 `F22`、BTND `R16`、LED、`link` = `Y11`（`PULLUP`、`DRIVE 4`、`SLEW SLOW`） | [system](docs/system.svg) |
| `link_pingpong_tb.vhd` | 兩個 `link_top` 接同一條 `'H'` 上拉線的自我檢查 testbench，另含兩塊都設主機的不誤連測試 | — |
| `tools/*.py` / `tools/*.tcl` | 模擬（`sim.py`）、建專案、建置、JTAG 燒錄 | — |
