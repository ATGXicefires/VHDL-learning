## 雙板合成水果對戰 duel_top - EGO-XZ7 與 ZedBoard 共用 (xc7z020clg484-1)
## 開關/按鈕/LED/時脈腳位兩塊板相同 (和 ../Fruit_Merge_I2C/fm.xdc、../LED_PingPong_Link/link_pingpong.xdc 一致)
## HDMI 腳位直接引用 ../VGA_Screen/hdmi/hdmi_adv7511.xdc
## 開關與按鈕所在 bank 為 LVCMOS25 (ZedBoard 是 VADJ, J18 跳線就算不在 2.5 V, 這幾支只當輸入, 不會燒)

## 100 MHz 系統時脈
set_property -dict {PACKAGE_PIN Y9  IOSTANDARD LVCMOS33} [get_ports CLK]
create_clock -period 10.000 -name sys_clk [get_ports CLK]

## SW7 = RST (撥上 = 運作, 撥下 = 重置)
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS25} [get_ports RST]

## SW0 玩家 2, SW1 波形只抓仲裁, SW2 碰撞模式, SW3 單機練習, SW4 LED 狀態頁, SW5 波形凍結
set_property -dict {PACKAGE_PIN F22 IOSTANDARD LVCMOS25} [get_ports {sw[0]}]
set_property -dict {PACKAGE_PIN G22 IOSTANDARD LVCMOS25} [get_ports {sw[1]}]
set_property -dict {PACKAGE_PIN H22 IOSTANDARD LVCMOS25} [get_ports {sw[2]}]
set_property -dict {PACKAGE_PIN F21 IOSTANDARD LVCMOS25} [get_ports {sw[3]}]
set_property -dict {PACKAGE_PIN H19 IOSTANDARD LVCMOS25} [get_ports {sw[4]}]
set_property -dict {PACKAGE_PIN H18 IOSTANDARD LVCMOS25} [get_ports {sw[5]}]

## 按鈕 (按下 = 1)
set_property -dict {PACKAGE_PIN P16 IOSTANDARD LVCMOS25} [get_ports btn_c]
set_property -dict {PACKAGE_PIN T18 IOSTANDARD LVCMOS25} [get_ports btn_u]
set_property -dict {PACKAGE_PIN R16 IOSTANDARD LVCMOS25} [get_ports btn_d]
set_property -dict {PACKAGE_PIN N15 IOSTANDARD LVCMOS25} [get_ports btn_l]
set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS25} [get_ports btn_r]

## LD7..LD0
set_property -dict {PACKAGE_PIN T22 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN T21 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN U22 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN U21 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN V22 IOSTANDARD LVCMOS33} [get_ports {led[4]}]
set_property -dict {PACKAGE_PIN W22 IOSTANDARD LVCMOS33} [get_ports {led[5]}]
set_property -dict {PACKAGE_PIN U19 IOSTANDARD LVCMOS33} [get_ports {led[6]}]
set_property -dict {PACKAGE_PIN U14 IOSTANDARD LVCMOS33} [get_ports {led[7]}]

## 板間 I2C (bank 13, 兩塊都固定 3.3 V)
##   SCL = Y11 = EGO JA2-19 = ZedBoard JA1,  SDA = Y10 = EGO JA2-21 = ZedBoard JA3,  GND = EGO JA2-20 = ZedBoard JA5
##   每條訊號線中間串 1 kOhm, 先接 GND; 不要碰 EGO JA2-1、17 (3.3 V)、2、4 (5 V) 和 ZedBoard JA6、12 (3.3 V)
## open-drain: 程式只輸出 '0' / 'Z', 高電位靠兩塊板各自的 PULLUP (約 10 ~ 40 kOhm, 100 kHz 夠用)
##   不要再外接 4.7 kOhm 上拉: 和串聯的 1 kOhm 分壓後, 對方拉低時這邊只降到約 0.6 V, 離 0.8 V 的門檻太近
## DRIVE 4 + SLOW: 100 kHz 用不到強驅動, 電流和邊緣越小, 接錯時越安全、雜訊也越少
set_property -dict {PACKAGE_PIN Y11 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports link_scl]
set_property -dict {PACKAGE_PIN Y10 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports link_sda]

## 開關/按鈕/I2C 都是非同步輸入, 在程式裡用 2 級 FF 同步 (I2C 再加濾波), 不需要做時序分析; LED 只是給人看的
set_false_path -from [get_ports {RST sw[*] btn_* link_scl link_sda}]
set_false_path -to [get_ports {led[*] link_scl link_sda}]
