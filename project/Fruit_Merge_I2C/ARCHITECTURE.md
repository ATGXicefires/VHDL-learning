# Fruit_Merge_I2C 架構

LAB 8 的 I2C 實驗。匯流排上有自己寫的 4 個 master、3 個 slave，同一塊板子上用 JA2 的腳位加杜邦線連成一條真正的 open-drain 匯流排；遊戲（合成水果）、記分板、螢幕上的波形都是這條匯流排的使用者。

為了證明這真的是標準 I2C，匯流排上還接了 **Zynq PS 的兩個硬體 I2C 控制器**（Xilinx 做在晶片裡的 Cadence IP，不是自己寫的）當第三方裁判，見第 2.1 節。PS 也能經 AXI APB Bridge 寫自己寫的 APB 暫存器，讓 master M4 把值送到 LED slave 0x44，見第 2.2 節。

`fm_top` 只負責時脈、腳位和 HDMI 輸出。HDMI 部分直接沿用 Pong_HDMI / VGA_Screen 上板驗證過的模組，ADV7511 的設定走的是另一條 I2C，和 LAB 8 的匯流排無關。其餘全部在 `fm_core`，整個設計只有一個 65 MHz 像素時脈域。操作、接線、規則見 [README.md](README.md)。

---

## 1. 頂層階層

![fm_top 階層](docs/hierarchy.svg)

- **只有一個時脈域**：`clk65`（從 Pong_HDMI 引用）把 100 MHz 變成 65 MHz，I2C、遊戲、物理、繪圖、HDMI 全部用它。I2C 的 SCL 是用這個時脈「數」出來的訊號，不是另一個時脈。
- **`core_rst = RST and locked`**：MMCM 鎖定前讓整個核心保持重置。
- **I2C 腳位只會推 `'0'` 或 `'Z'`**：`fm_top` 把 `m_scl_o` 之類的「1 = 拉低」轉成 `'0' / 'Z'`，再把腳位讀回來給核心，讀到的是匯流排實際的電位，包含別人的拉低和上拉的上升時間。
- **按鈕不直接進遊戲**：`fm_core` 同步之後只交給 M1，M1 經 I2C 寫進遊戲 slave。所以拔掉杜邦線，遊戲就收不到按鈕；這就是「按鈕資料真的走過 I2C」的證明。
- **`vid_en` 之前影像腳高阻抗**：和 Pong_HDMI 相同。

## 2. 匯流排拓撲

![I2C 匯流排](docs/i2c_bus.svg)

- **兩側各一組腳位**：master 側用 JA2-19 / 21，slave 側用 JA2-23 / 24。用 2 條杜邦線接起來才是一條匯流排，所以真的有「線」可以量、可以拔。
- **同一側先在晶片裡 wired-AND**：兩個 master 的「拉低」OR 起來後才推腳位；兩個 slave 的 SDA 也是。FPGA 的一支腳不能有兩個三態驅動，所以在腳位前先合併。邏輯上和多個開汲極輸出接在同一條線上一模一樣。
- **所有人讀的都是腳位**：master 送 1（放開）時，讀回來的是匯流排上真正的值，所以能發現別人在拉低（仲裁）、別人還拉著 SCL（時脈同步）。
- **SW3 內部迴路**：把另一側的拉低也併進來（`s_sda_in = s_sda_i and not (loop and m_sda_low)` 等）。有接線時打開也不會衝突，因為全部都是 wired-AND。
- **slave 不推 SCL**：暫存器都是現成的值，不需要 clock stretching，slave 側的 SCL 只當輸入。master 還是支援 stretching（`hold`），也是時脈同步需要的。

### 2.1 第三方裁判：Zynq PS 的硬體 I2C

![PS 當裁判](docs/ps_referee.svg)

自己寫的 master 只和自己寫的 slave 講話時，從外面看無法判定線上跑的是不是 I2C，任何自創協定都能做出一樣的效果。所以另外找一個**照 I2C 規格做、但不是自己寫的**對象：同一顆 XC7Z020 的 PS 裡有兩個硬體 I2C 控制器。

- **I2C0 當 master，驗證自己的 slave**：每秒讀 0x42 的 ID（`A5`）和分數、0x43 的 ID（`5C`），印到終端機。電腦鍵盤的按鍵寫進 0x42 的 `0x01`（遠端指令），水果真的會動。
- **I2C1 當 slave 0x50，驗證自己的 master**：新增的 M3 每個 frame 把 M2 讀到的 4 byte 寫給它，再讀回 1 byte。回的值是在終端機上打的，FPGA 事先不可能知道。撥 SW5，LED 就顯示這個值。這個值的低 4 bit 也是物理引擎的重力（`fm_core` 算出 `gravity` 接到 `fm_phys` 的 `gravity` port，`0` 代表預設 `GRAV`），所以自己的 master 讀到的外部資料會直接改變遊戲。
- **接線**：兩個控制器走 EMIO 進 PL，在 `fm_top` 依 `_T` / `_O` 併成同一組 open-drain 腳位 JA2-26 / 28，再用杜邦線接到 19 / 21。PS 不經過 SW3 的內部迴路，一定要靠實體的線；拔掉線，終端機會立刻報 NACK。
- **block design**：`processing_system7`（I2C0 / I2C1 走 EMIO，UART1 給終端機）加上第 2.2 節的 AXI APB Bridge；不用 FCLK，PL 仍然只用自己的時脈。`fm_top` 直接實例化 `ps_bd`，不用 wrapper：wrapper 會替每個 I2C 自動放 IOBUF，兩個控制器就沒辦法併到同一組腳位。
- **M3 的寫和讀分成兩筆交易**（中間有 STOP）：PS 那邊靠 STOP（COMP 中斷）分辨一筆寫入結束。M3 在 frame 的 1/4 處才出發，平常不和 M1 / M2 撞，但和 PS 自己的 master 仍然可能真的仲裁。
- **0x50 的 NACK 不算遊戲錯誤**：PS 程式沒在跑、PS 的線沒接時，只有 `m3_nack` 亮，螢幕顯示 `PS SLAVE 50 NO ACK`；遊戲和 `NACK` 計數照常。
- **遠端指令另開 0x01**：M1 每個 frame 都會把 0x00 蓋成實體按鈕，PS 寫進 0x00 的值撐不到下一個 tick。0x01 寫一次就當作「按住 `RHOLD` 個 tick」，和實體按鈕 OR 起來；鍵盤按住不放時會一直重送，游標就連續移動。
- **PS 程式（`ps_app/main.c`，bare metal）**：
  - 不用 Vitis 的 BSP：這套 Vitis 缺 Zynq-7000 支援檔，建不出 platform。改成自己的 `startup.S`（切 SVC mode、設堆疊、清 `.bss`）和 `lscript.ld`（整個程式放在 OCM，不用 DDR），用 Arm 的 `arm-none-eabi-gcc` 直接編（`tools/build_ps.py`）。MMU、cache、FPU 都不開，所以要加 `-mno-unaligned-access` 和 soft float。
  - 暫存器的用法照 Zynq TRM 和 Xilinx `XIicPs` 驅動的流程：寫位址暫存器就開始送；repeated START 靠 `HOLD`；讀之前設 `TRANS_SIZE`，硬體自己在最後一個 byte 回 NACK。
  - I2C0 = master：仲裁輸了（ISR 的 `ARB_LOST`）就清掉 HOLD 和 FIFO，等匯流排空閒再重試。
  - I2C1 = slave：不用中斷，主迴圈和 I2C0 的每個等待迴圈都呼叫 `slave_service()`。被讀時控制器會拉住 SCL 等資料，幾 µs 內就補上。讀寫方向看 SR 的 `RXRW`，流程同 Linux `i2c-cadence` 的 slave 模式。
  - CR 的 `NEA` 一定要設成 1（7 bit 位址），不然 slave 會等 10 bit 位址，永遠不理 0x50。
  - 模擬時用 `ps_slave_model.vhd` 代替 I2C1（連被讀時拉住 SCL 都學），`fm_bus_tb` 再用一個 `i2c_master` 代替 I2C0。

### 2.2 PS 寫暫存器：APB → M4 → LED slave 0x44

![APB 路徑](docs/apb_path.svg)

- **為什麼是 APB**：APB 是 ARM AMBA 給低速周邊暫存器的匯流排（PS 自己的 I2C、UART 也掛在 APB 上）。沒有 pipeline、沒有 burst，一筆固定 2 拍，slave 端只要「`PSEL and PENABLE and PWRITE` 時依 `PADDR` 存 `PWDATA`」。比 AXI4-Lite 的 5 個通道簡單很多。
- **block design**：`M_AXI_GP0`（AXI3）→ SmartConnect（轉 AXI4-Lite）→ AXI APB Bridge（1 個 APB slave）→ 對外的 `apb_*` 腳。`fm_top` 直接把它接到 `apb_regs`，位址 `0x43C0_0000`、4 KB。
- **時脈 / 重置**：GP0 的 `ACLK` 由 PL 給，接 65 MHz `pix_clk`。所以 bridge、`apb_regs`、`fm_core` 都在同一個時脈域，`wr` / `reg0` / `reg1` 直接進 `fm_masters`，不用跨時脈。重置只接 MMCM 的 `locked`，不接 SW7：SW7 撥下時 bridge 照樣回應，PS 的 CPU 不會卡在等 AXI 回應的 store 上。
- **`apb_regs`**：REG0、REG1 可讀寫，STAT（M4 忙、上次 NACK、成功次數）、ID（`0x41504231`）唯讀。`PREADY` 一直是 1，`PSLVERR` 一直是 0。只看 `PADDR(3 downto 2)`，bridge 已經用高位元選好 slave。寫入的下一拍才送出 `wr`，這時 REG0 / REG1 已是新值。
- **M4（`fm_masters`）**：`wr` 設 `pend4`，M4 空閒時就 `go`，送 `W 0x44 [00][REG0][REG1]`，兩邊的暫存器保持一樣。M4 送到一半 PS 又寫，`pend4` 留著，送完再送一次最新的值。M4 不跟 frame 走，PS 寫的時間是任意的；和 M1 / M2 撞到就靠仲裁（0x44 的位址比 0x42 大，所以 M4 輸），輸了直接再 `go`。
- **`fm_led_slave`（0x44）**：用同一個 `i2c_slave`，2 個暫存器。暫存器 1 的 bit 0 = 1 時，LED 跟著 frame 計數的第 5 位閃（約 1 Hz）。SW5 + SW4 撥上時 LED 顯示它。
- **PS 程式**：寫 REG0 / REG1（一個 C 的 store 就是一筆 AXI 寫），輪詢 STAT 的 bit 0 等 M4 送完，再用 I2C0 讀回 0x44 的兩個暫存器比對。`fm_bus_tb` 用一個 procedure 直接送 APB 傳輸，測同一條路。

## 3. i2c_master

![i2c_master 狀態機](docs/master_fsm.svg)

- **介面是「一次交易」**：`go` 一拍，帶 `addr`、`wlen`（0..5 個寫入 byte）、`wdata`、`rlen`（0..4 個讀取 byte）。寫入的第 1 個 byte 照慣例是暫存器位址。有寫又有讀時，中間用 repeated START，不放開匯流排，別的 master 插不進來。
- **bit 時段 = 4 個 1/4 週期**：`qph` 0 = SCL 低、換 SDA；1、2 = SCL 高；3 = SCL 低。SDA 在 qph 1 結束時取樣，正好在高電位的中間。
  - START = SCL 高時 SDA 1 → 0，STOP = SCL 高時 SDA 0 → 1。
  - 從空閒開始的 START 不先把 SCL 拉低，免得別的 master 看到一個奇怪的 SCL 脈衝。
- **輸出先經暫存器**：`scl_r` / `sda_r`。組合邏輯的突波如果直接出去，slave 會把它當成 SCL 邊緣。
- **`QUARTER = 163`**：65 MHz / (4 × 163) ≈ 99.7 kHz。加上每個 bit 等 SCL 真的變高的時間（濾波器 + 同步約 11 拍），實際約 98 kHz。

### 多 master 的三件事

1. **匯流排空閒才開始**：master 自己監看 START / STOP（`bus_busy`）。看到 STOP 後還要再空 1/4 bit（`free_cnt`）才送 START，這也是規格的 bus free time。
   - 決定送 START 到 SDA 真的拉低，中間還有 2 個 1/4 bit。這段時間也繼續看匯流排，別人先走就退回 WAIT。M4 由 PS 隨時叫出發，和 M1 / M2 差幾拍都有可能；少了這條，晚到的一方會在對方送位址時把 SDA 拉低，弄壞那個 byte。`i2c_tb` 第 7 項把時間差逐拍掃過，驗證這條規則。
   - `bus_busy` 有逾時 `TOUT`（約 1 ms 沒有 SCL 邊緣就當作空閒），交易做到一半被拔線也不會永遠卡住。
2. **時脈同步**（SCL 是 wired-AND）：
   - `hold`：qph 1 放開 SCL 後，SCL 還是低就不數。可能是別的 master 還沒放，也可能是 slave 在拉長。
   - `early`：qph 2 看到 SCL 被別人拉低，就跟著提早進 qph 3。
   - 結果兩個 master 的 SCL 自動對齊成「最晚放開的開始、最早拉低的結束」。`i2c_tb` 第 6 項故意讓兩個 master 錯開 3 拍開始，驗證這個機制。
3. **仲裁**：TX 狀態送 1（放開 SDA），卻在取樣點讀到 0，表示別人在送 0，自己輸了（`lost`）。
   - 輸了就立刻放開 SCL、SDA，進 LOST 等對方 STOP，再回報 `done` + `lost`，使用者重新 `go` 一次就好。
   - 位址或資料比較小的一方會贏，而且贏的一方送出去的波形完全沒被破壞，它根本不知道有人和它競爭。

## 4. 仲裁實例：每個 frame 都撞一次

![仲裁](docs/arbitration.svg)

- `fm_masters` 讓 M1、M2 都在 `frame_tick` 那一拍 `go`。兩個 master 同時等到匯流排空閒，同一拍送出 START。
- 第 1 個 byte 都是 `0x42 + W`，完全一樣，slave 回 ACK。第 2 個 byte M1 送 `0x00`（按鈕暫存器）、M2 送 `0x10`（分數暫存器），前 3 bit 一樣，第 4 bit M2 送 1、M1 送 0，M2 輸。
- M2 等 M1 的 STOP 後重來：`W 0x42 [0x10]`、`Sr`、`R 0x42` 讀 4 byte。成功後再 `W 0x43 [0x00][4 byte]` 寫進記分板。
- `i2c_sniffer` 在 `frame_tick` 後擷取第一筆交易，剛好就是這筆有仲裁的。螢幕上看到的是 M1 的完整波形，加上 M2 放棄的那一點（粉紅線）。
- SW2 讓 M2 晚半個 frame 出發，兩邊就不會再撞，`ARB LOST` 停止增加，當對照組。

## 5. i2c_slave、遊戲與記分板

- **`i2c_slave` 只看 SCL 邊緣**：SCL、SDA 先經 `i2c_filter`（2 級 FF 同步 + 連續 8 拍相同才換），濾掉慢速上升邊緣穿過門檻時的抖動。
  - 收的時候在 SCL 上升取樣；送的時候在 SCL 下降之後才換 SDA。
  - START 隨時都能重新開始（repeated START）。逾時 `TOUT` 沒有 SCL 邊緣就放開 SDA 回空閒，避免 master 被拔線時 slave 永遠拉著 SDA。
- **暫存器介面**：寫入的第 1 個 byte 設位址指標 `ptr`，之後每寫一個（輸出 `wr_en` 一拍）、每讀一個都加 1。讀的資料由使用者依 `rd_reg` 用組合邏輯給 `rd_data`，在進入送資料狀態的那個 SCL 下降載入。
- **`fm_game`（0x42）**：
  - 寫 0x00 = 按鈕。只在 `tick`（每 frame）看一次，機械彈跳比一個 frame 短，自然被濾掉。
  - `BTN_TOUT` 個 frame 沒收到按鈕就當作全部放開，拔線那一刻剛好按著左，游標也不會一直跑。
  - 規則：游標移動與夾邊、冷卻、隨機下一顆、加分、最高等級、警戒計時、結束 / 重開。
- **`fm_scoreboard`（0x43）**：4 個暫存器。螢幕右邊的 SCORE、NEXT、BEST LEVEL 和 LED 只看這裡，不直接接遊戲引擎。數字有動，就證明資料走完了 0x42 → M2 → 0x43。

## 6. 物理引擎 fm_phys

![fm_phys 一個 step](docs/phys_step.svg)

- **一個 CLK 只處理 1 顆或 1 對**：24 顆共用一組加法器、乘法器（4 個 DSP）、開根號和除法器。step 在 `frame_tick` 後開始，實測最長約 6k CLK，一個 frame 有約 1M CLK，非常寬裕。
- **Verlet 積分**：不另外存速度，`v = pos − old`。
  - 碰撞處理只要把兩顆推開（改位置），速度自然跟著變，不用算碰撞後的速度。
  - 推開時 `old` 也跟著移一半，推開量只有一半變成速度：堆疊比較穩，不會一直抖。
- **阻尼往 0 截**：大小減 1/16 再減 1。只減 1/16 的話，`|v| < 16`（不到 1 像素 / frame）的小速度永遠不會停，算術右移還會讓正負方向不對稱。
- **配對**：先比 `|dx|`、`|dy|` 和 `R` 快速排除，大部分的對 4 拍就結束。真的重疊才開根號（13 拍）、除法（12 拍）。
  - 同等級就合成：中點、等級 + 1、速度歸零；兩顆 L9 一起消失。
  - 不同等級就沿連心線各退 `ov / 2`。
- **陣列讀出先暫存**：`ci_*` / `cj_*` 每拍從陣列讀出 `ii`、`jj` 那顆，下一拍才計算。24 選 1 的多工器很寬，拆成兩拍 65 MHz 才收得住時序。
- **快照**：`frame_tick` 時物理一定已經做完，這時把位置抄到 `sx / sy / slv / son`。繪圖整個 frame 都看到同一份，畫面不會撕裂。

## 7. 畫面

- **`fm_spans`：每條線先算好圓的範圍**。每個像素都判斷 26 個圓的話，要 52 個乘法器算 `(x−cx)² + (y−cy)²`。改成水平遮沒時（每條線 320 拍，只用約 30 拍）一個 CLK 處理一個圓：
  - `dy` = 下一條線到圓心的距離，查半寬表 `HW(lv, |dy|)`（`fm_pkg` 在 elaboration 時用整數開根號產生），得到 `[cx − w, cx + w]`。
  - 順便算外框（左右 2 像素、上下端整行）和左上方的反光區。
  - 寫在「下一行」那一份，`x = 1343` 時整份換成目前這一份。
- **`fm_draw`：4 級管線**。
  - 第 1 拍：26 個區間比較、字元、波形記憶體讀取。
  - 第 2 拍：選出 index 最小的圓、字型那一列、波形線條。
  - 第 3 拍：顏色、字的那一點。
  - 第 4 拍：依優先順序疊起來（GAME OVER > 文字 > 水果 > 等級表 > 導引線 / 警戒線 > 箱子 > 波形 > 背景）。
  - `hs / vs / de` 用 `delay_line` 延遲同樣 4 拍。
- **文字**：兩層字元格，8×8（小字）和 16×16（大字，5×7 字型放大 2 倍）。格子是 2 的次方，行列直接取 `x`、`y` 的高位元，不用除法。
  - 字串寫在 `l1_text` / `l2_text` 兩個函式裡。
  - 小寫字母代表變數，對應 `dyn` 的第幾個 nibble，例如 `abcde` 是分數的 5 位 BCD（`fm_bcd` 每 frame 用 double dabble 轉一次）。
- **`i2c_sniffer`：波形可視化**。
  - 每個取樣存 6 bit：`lost`、`tag`（3 bit）、`SDA`、`SCL`。取樣間隔 `QUARTER / 4`，1 個 bit 約 16 像素。
  - `tag` 是即時解碼出來的：數 SCL 邊緣，分出 START / STOP、位址、R/W、ACK、NACK、資料。
  - 每收完一個 byte，記下起點、值、有沒有 ACK，畫成 hex 標籤。
  - 雙緩衝：擷取寫在背後那一份，確定要顯示才整份切換，畫面不會看到寫到一半的波形。SW1 時沒有仲裁的擷取直接丟掉。

## 8. 模組 / 檔案對照

| 模組 | 檔案 | 角色 |
|---|---|---|
| `fm_top` | `fm_top.vhd` | 頂層：MMCM、JA2 I2C 腳位、PS（`ps_bd`）的 EMIO I2C、APB、HDMI、LED 頁 |
| `ps_bd` | `tools/create_project.tcl` 產生 | block design：Zynq PS + SmartConnect + AXI APB Bridge |
| `apb_regs` | `apb_regs.vhd` | APB slave：PS 寫的 REG0 / REG1、STAT、ID |
| PS 程式 | `ps_app/main.c` | I2C0 master、I2C1 slave 0x50、APB 寫暫存器、終端機 |
| `fm_core` | `fm_core.vhd` | 65 MHz 核心：匯流排接線（含內部迴路）、遊戲節拍、各模組 |
| `i2c_filter` | `i2c_filter.vhd` | I2C 輸入同步 + 濾波 |
| `i2c_master` | `i2c_master.vhd` | 通用 master：多 master 時脈同步、仲裁、repeated START |
| `i2c_slave` | `i2c_slave.vhd` | 通用 slave：暫存器介面、位址自動遞增、逾時放開 |
| `i2c_sniffer` | `i2c_sniffer.vhd` | 被動監聽、解碼、波形記憶體（雙緩衝） |
| `fm_masters` | `fm_masters.vhd` | M1 控制器、M2 記分橋、M3 PS 橋、M4 APB 橋、重試與統計 |
| `fm_game` | `fm_game.vhd` | slave 0x42：遊戲規則、遠端指令 |
| `fm_scoreboard` | `fm_scoreboard.vhd` | slave 0x43：記分板 |
| `fm_led_slave` | `fm_led_slave.vhd` | slave 0x44：LED 板（2 個暫存器） |
| `fm_phys` | `fm_phys.vhd` | 物理引擎 |
| `fm_bcd` | `fm_bcd.vhd` | 分數轉十進位 |
| `fm_spans` | `fm_spans.vhd` | 每條掃描線的圓區間 |
| `fm_draw` | `fm_draw.vhd` | 像素管線、文字、波形 |
| `fm_pkg` | `fm_pkg.vhd` | 尺寸、半徑 / 顏色 / 分數表、半寬表、字型、I2C 位址 |
| `clk65` | `../Pong_HDMI/clk65.vhd` | 65 MHz MMCM |
| `vga_timing`、`vga_pkg`、`delay_line` | `../VGA_Screen/` | 掃描時序、共用型別、延遲線 |
| `hdmi_422`、`adv7511_cfg`、`adv7511_pkg` | `../VGA_Screen/hdmi/` | HDMI 輸出 |
| testbench | `i2c_tb.vhd`、`fm_bus_tb.vhd`、`fm_phys_tb.vhd`、`fm_frame_tb.vhd` | 見 README 第 7 節 |
| PS I2C1 的替身 | `ps_slave_model.vhd` | 只用在模擬 |
