## LAB 8 合成水果 I2C fm_top - E-Elements EGO-XZ7 (xc7z020clg484-1)
## 開關/按鈕/LED 腳位和 ../Pong_HDMI/pong.xdc 相同 (取自 EGO-XZ7/1.1/part0_pins.xml)
## HDMI 腳位直接引用 ../VGA_Screen/hdmi/hdmi_adv7511.xdc (已上板驗證)
## 注意: 開關與按鈕所在 bank 為 LVCMOS25, LED、時脈、JA2 為 LVCMOS33

## 100 MHz 系統時脈
set_property -dict {PACKAGE_PIN Y9  IOSTANDARD LVCMOS33} [get_ports CLK]
create_clock -period 10.000 -name sys_clk [get_ports CLK]

## SW7 = RST (撥上 = 運作, 撥下 = 重置)
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS25} [get_ports RST]

## SW0 波形凍結, SW1 只抓仲裁, SW2 M2 錯開, SW3 內部迴路, SW4 LED 狀態頁, SW5 LED 顯示 PS 回的值 (H18 取自 ../VGA_Screen/vga_screen.xdc)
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

## LAB 8 的 I2C 匯流排: JA2 (Pi-CON, 樹莓派 40 pin 排法, bank 13, 3.3 V); 腳位對照見 ../Pin_Finder/pin_map.txt
##   master 側: JA2-19 = SCL (Y11), JA2-21 = SDA (Y10)
##   slave 側:  JA2-23 = SCL (AB6), JA2-24 = SDA (AB4)
##   用杜邦線接 19-23、21-24; 地線在 JA2-20 / 25; 千萬不要碰 JA2-1、17 (3.3 V) 和 2、4 (5 V)
## open-drain: 程式只輸出 '0' / 'Z', 高電位靠 PULLUP (約 10 ~ 40 kOhm, 100 kHz 夠用;
##   想讓上升邊緣更陡可以再外接 4.7 kOhm 到 3.3 V)
## DRIVE 4 + SLOW: 100 kHz 用不到強驅動, 電流和邊緣越小, 接錯時越安全、雜訊也越少
set_property -dict {PACKAGE_PIN Y11 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports i2c_mscl]
set_property -dict {PACKAGE_PIN Y10 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports i2c_msda]
set_property -dict {PACKAGE_PIN AB6 IOSTANDARD LVCMOS33 PULLUP true} [get_ports i2c_sscl]
set_property -dict {PACKAGE_PIN AB4 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports i2c_ssda]

## Zynq PS 的硬體 I2C (I2C0 master + I2C1 slave, EMIO, 在 fm_top 併成同一組腳位): JA2-26 = SCL (AB7), JA2-28 = SDA (W6)
##   用杜邦線接 26-19、28-21 才接上 LAB 8 的匯流排; 地線用 JA2-30
set_property -dict {PACKAGE_PIN AB7 IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports ps_scl]
set_property -dict {PACKAGE_PIN W6  IOSTANDARD LVCMOS33 PULLUP true DRIVE 4 SLEW SLOW} [get_ports ps_sda]

## 開關/按鈕/I2C 都是非同步輸入, 在程式裡用 2 級 FF 同步 (I2C 再加濾波), 不需要做時序分析; LED 只是給人看的
set_false_path -from [get_ports {RST sw[*] btn_* i2c_* ps_scl ps_sda}]
set_false_path -to [get_ports {led[*] i2c_mscl i2c_msda i2c_ssda ps_scl ps_sda}]
