# VHDL-learning

FPGA / VHDL 課程的作業與專案。

目標板：E-Elements EGO-XZ7（Zynq-7000 `xc7z020clg484-1`，PL 系統時脈 100 MHz），開發工具 Vivado。

## HomeWork

| 資料夾 | 內容 | 架構 |
|---|---|---|
| [HW1](HomeWork/HW1) | 作業一：兩個計數器交替計數（counter1 0→9 上數，counter2 253→17 下數），含 testbench 與模組化版本（`modular/`） | [架構圖](HomeWork/HW1/ARCHITECTURE.md) |
| [HW1_FSM](HomeWork/HW1_FSM) | 作業一 FSM 版：由 FSM 控制兩個計數器輪流計數 | [架構圖](HomeWork/HW1_FSM/ARCHITECTURE.md) |

## project

| 資料夾 | 內容 | 架構 |
|---|---|---|
| [Breathing_LED](project/Breathing_LED) | HW2 呼吸燈（PWM），可用開關調呼吸頻率與明暗解析度 | [架構圖](project/Breathing_LED/ARCHITECTURE.md) |
| [VGA_Screen](project/VGA_Screen) | HW3 VGA 掃描：色塊、灰階、2D/3D 圖形、圖片 ROM、彈跳 CD、空氣曲棍球，另有 HDMI（ADV7511）版本 | [架構圖](project/VGA_Screen/ARCHITECTURE.md) |
| [LED_PingPong](project/LED_PingPong) | 用板上 8 顆 LED 做的雙人來回擊球小遊戲 | [架構圖](project/LED_PingPong/ARCHITECTURE.md) |
| [LED_PingPong_Link](project/LED_PingPong_Link) | LED_PingPong 的雙板版：EGO-XZ7 和 ZedBoard 用一條訊號線 + GND 連成 16 格球道，兩塊燒同一個 bitstream | [架構圖](project/LED_PingPong_Link/ARCHITECTURE.md) |
| [Pong_HDMI](project/Pong_HDMI) | 螢幕乒乓：經板上 HDMI 輸出 1024x768，2D 側視球桌與 3D 球桌兩種玩法 | [架構圖](project/Pong_HDMI/ARCHITECTURE.md) |
| [Fruit_Merge_I2C](project/Fruit_Merge_I2C) | LAB 8 I2C：自寫的 I2C master / slave，單板 2 master + 2 slave（含仲裁）驅動合成水果小遊戲，螢幕下方畫出 I2C 波形 | [架構圖](project/Fruit_Merge_I2C/ARCHITECTURE.md) |
| [Fruit_Duel_I2C](project/Fruit_Duel_I2C) | 雙板 I2C 對戰：EGO-XZ7 和 ZedBoard 各玩一局合成水果，經 SCL / SDA 互丟垃圾水果；兩塊都是 master 也都是 slave，燒同一個 bitstream | [架構圖](project/Fruit_Duel_I2C/ARCHITECTURE.md) |
| [Pin_Finder](project/Pin_Finder) | 實測排針腳位對應 PL package pin 的工具 bitstream（板子沒有公開電路圖） | [架構圖](project/Pin_Finder/ARCHITECTURE.md) |

每個專案資料夾內都有 Vivado 專案檔（`.xpr`）、VHDL 原始碼、約束檔（`.xdc`）與 testbench；Vivado 產生的 build 目錄不放進庫裡，開專案後重新 synth / impl 即可。

每個作業與專案資料夾都有一份 `ARCHITECTURE.md`，用 SVG 畫出模組階層、資料路徑與 FSM 狀態圖（圖檔在各自的 `docs/`）。

## 一鍵燒錄

[一鍵燒錄](一鍵燒錄) 資料夾裡每個專案各有一個 `.bat`，雙擊就透過 JTAG 燒錄該專案的 bitstream（其他 `.bit` 拖到 `program_bit.bat` 上）。
