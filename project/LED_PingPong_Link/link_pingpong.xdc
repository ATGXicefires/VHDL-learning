## 雙板 LED 來回擊球 link_top - EGO-XZ7 與 ZedBoard 共用 (xc7z020clg484-1)
## 時脈 / 開關 / 按鈕 / LED 腳位取自 EGO-XZ7/1.1/part0_pins.xml, 和 ZedBoard 完全相同
## 開關與按鈕所在 bank 為 LVCMOS25 (ZedBoard 是 VADJ, J18 跳線就算不在 2.5 V,
## 這幾支只當輸入, 不會燒), LED、時脈、連線為 LVCMOS33

## 100 MHz 系統時脈
set_property -dict {PACKAGE_PIN Y9  IOSTANDARD LVCMOS33} [get_ports CLK]
create_clock -period 10.000 -name sys_clk [get_ports CLK]

## SW7 = RST (撥上 = 運作, 撥下 = 重置)
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS25} [get_ports RST]

## SW0 = 主從 (撥上 = 主機, 撥下 = 從機); 兩塊要撥成不同
set_property -dict {PACKAGE_PIN F22 IOSTANDARD LVCMOS25} [get_ports role]

## SW1 = 偵錯模式 (撥上 = LED 顯示連線狀態)
set_property -dict {PACKAGE_PIN G22 IOSTANDARD LVCMOS25} [get_ports dbg_sw]

## BTND = 本板玩家 (擊球 / 發球 / 開新局)
set_property -dict {PACKAGE_PIN R16 IOSTANDARD LVCMOS25} [get_ports btn_d]

## LD7 (最上) .. LD0 (最下)
set_property -dict {PACKAGE_PIN T22 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN T21 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN U22 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN U21 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN V22 IOSTANDARD LVCMOS33} [get_ports {led[4]}]
set_property -dict {PACKAGE_PIN W22 IOSTANDARD LVCMOS33} [get_ports {led[5]}]
set_property -dict {PACKAGE_PIN U19 IOSTANDARD LVCMOS33} [get_ports {led[6]}]
set_property -dict {PACKAGE_PIN U14 IOSTANDARD LVCMOS33} [get_ports {led[7]}]

## 板間訊號線: EGO-XZ7 JA2 (Pi-CON) 第 19 腳 = ZedBoard Pmod JA 第 1 腳 = Y11 (bank 13, 3.3 V)
## open-drain: 程式只輸出 '0' / 'Z', 高電位靠兩端的 PULLUP
## DRIVE 4 + SLOW: 50 kbit/s 用不到強驅動, 電流和邊緣越小, 接錯時越安全、雜訊也越少
set_property -dict {PACKAGE_PIN Y11 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports link]

## 開關/按鈕/連線都是非同步輸入, 在程式裡用 2 級 FF 同步, 不需要做時序分析
set_false_path -from [get_ports {RST role dbg_sw btn_d link}]
set_false_path -to [get_ports {led[*] link}]
