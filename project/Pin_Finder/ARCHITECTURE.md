# Pin_Finder 架構

EGO-XZ7 沒有公開電路圖，這個 bitstream 用實測查出排針上的腳接到哪支 PL package pin：把 178 支還沒用到的 PL 腳全部設成「輸入 + 內部上拉」，用 1 kΩ 電阻把一支排針拉到 GND，哪支 probe 從靜止值變掉，就把它的編號顯示在 LD7..LD0。操作步驟見 [README.md](README.md)。

---

## 1. 探測方式

![探測示意圖](docs/probe_setup.svg)

- 所有 probe 腳都只當輸入：不知道排針外面接了什麼（HDMI 晶片、振盪器、PS 腳…），設成輸出可能和別的晶片對打。
- 1 kΩ 是保護用：誤碰 5 V 或 PS 的輸出腳時電流只有幾 mA；碰到 PL 腳時，內部上拉（數十 kΩ 等級）對 1 kΩ 分壓，腳位電壓遠低於輸入門檻，一定讀成 `'0'`。
- LED 只給出編號，編號對應的 package pin / bank 查 `pin_map.txt`；bank 電壓再用三用電表確認。

## 2. 資料路徑

![pin_finder 資料路徑](docs/datapath.svg)

- **同步**：排針和開關都是非同步輸入，先過 `sync_a` → `sync_b` 兩級 FF 得到 `p_b`；`sync_c` 再多延遲一拍得到 `p_c`，只用來比較前後兩拍判斷「會自己跳」。
- **base_reg**：校正期間把 `p_b` 存成每支腳的靜止值。之後只要 `p_b xor base` 有 1，就代表那支腳被碰了。
- **noisy_reg**：校正期間沒人碰卻自己在跳的腳（接到振盪器或別的晶片輸出）累積成遮罩永久遮掉，不然它會一直蓋掉 LED 上的結果。刻意不在每次校正時清除，讓跳得慢的腳可以經過多次校正慢慢抓到。
- **diff_reg**：`(p_b xor base) and not noisy` 先打一拍再編碼，讓跨 4 個 bank 拉過來的長線和後面的 OR 樹分在兩個時脈週期，100 MHz 才收得住時序。
- **hit_reg**：`encode()` 用 OR 疊起每支有變化的腳的 `idx + 1`（0 保留給「還沒碰到」）。不用優先編碼器是因為 178 支腳的優先鏈太長；代價是同時碰兩支腳會得到兩者 OR 起來的錯誤值。沒有新變化時 `hit` 保持，所以放開後 LED 不會滅。

## 3. 工作模式

![pin_finder 工作模式](docs/mode_fsm.svg)

程式裡沒有 `state` 訊號，模式完全由一個組合訊號決定：

```
cal = (rst_s = '0') or (warm_cnt(20) = '0')
```

| 模式 | 進入條件 | 做什麼 |
|---|---|---|
| 暖機校正 | 燒錄 / 上電（所有暫存器初值 0） | `warm_cnt` 數 2^20 拍（約 10 ms），期間 `cal = 1`：存靜止值、清 `hit`；同步鏈填滿（`settled`）後才開始累積 `noisy`，避免初值 0 和上拉的 1 被誤判成跳動 |
| 偵測 | 暖機完成且 SW7 在上 | `cal = 0`，`base` / `noisy` 凍結，有變化就更新 `hit` |
| 手動校正 | SW7 撥下 | 同暖機校正；`noisy` 繼續累積不清除 |

暖機只發生一次（`warm_cnt` 數滿最高位元就停），所以燒完不用撥 SW7 就能直接開始碰腳。

---

## 檔案對照

| 檔案 | 內容 |
|---|---|
| `pin_finder.vhd` | 頂層與全部邏輯（generic `N` = probe 腳數） |
| `build.tcl` | 從 Vivado 查出可用腳位，產生 `pin_finder.xdc`、`pin_map.txt`，再跑完 synth / impl / bitstream |
| `pin_finder.xdc` | 由 `build.tcl` 產生的約束（CLK、SW7、LED、178 支 probe 的 PULLUP） |
| `pin_map.txt` | LED 值 → package pin / bank / 腳位功能對照表 |
| `pin_finder.bit` | 可直接燒錄的 bitstream |
| `clockInfo.txt` | Vivado 輸出的時脈資訊 |
| `docs/*.svg` | 本文件的圖 |
