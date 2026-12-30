# 一鍵燒錄

雙擊對應的 `.bat` 就會透過 JTAG 把該專案的 bitstream 燒進 EGO-XZ7，不用開 Vivado GUI。

| 檔案 | 燒錄的 bitstream |
|---|---|
| `Breathing_LED.bat` | `project/Breathing_LED/.../breathing_led.bit` |
| `LED_PingPong.bat` | `project/LED_PingPong/.../led_pingpong.bit` |
| `LED_PingPong_Link.bat` | `project/LED_PingPong_Link/link_top.bit`（兩塊板子都燒這個，各自在自己的電腦上燒） |
| `Pin_Finder.bat` | `project/Pin_Finder/pin_finder.bit` |
| `Pong_HDMI.bat` | `project/Pong_HDMI/.../pong_top.bit` |
| `Fruit_Merge_I2C.bat` | `project/Fruit_Merge_I2C/.../fm_top.bit` + PS 程式 `ps_app/ps_app.elf`（LAB 8 I2C；用 xsdb 一起燒並執行，燒完開終端機 115200 8N1） |
| `Fruit_Duel_I2C.bat` | `project/Fruit_Duel_I2C/duel_top.bit`（兩塊板子都燒這個，各自在自己的電腦上燒） |
| `VGA_Screen.bat` | `project/VGA_Screen/.../vga_top.bit` |
| `HDMI_Screen.bat` | `project/VGA_Screen/hdmi/.../hdmi_top.bit` |

其他 `.bit` 檔：直接拖到 `program_bit.bat` 上。

## 注意

- bitstream 在 `*.runs/impl_1/` 裡，不進 git；新 clone 下來要先在 Vivado 跑完 Generate Bitstream（或各專案的 `tools/build.tcl`）。
- 偵測不到 FPGA（`xc7z020 not found`）：SW8 全部撥 ON，再重新上電。
- Vivado 預設找 `D:\Vivado\<版本>\Vivado\bin`；裝在別處就設環境變數 `VIVADO_BIN` 指到含 `vivado.bat` 的資料夾。
- 新增專案：複製一個 `.bat`，把裡面的 `.bit` 路徑改掉即可。
