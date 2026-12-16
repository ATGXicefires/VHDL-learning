# 用法 (在專案根目錄): vivado -mode batch -source tools/create_project.tcl
# 建立 Fruit_Merge_I2C.xpr (top = fm_top)
# 另外建一個 block design ps_bd, 裡面只有 Zynq PS (processing_system7):
#   PS 的兩個硬體 I2C 控制器 I2C0 (當 master)、I2C1 (當 slave 0x50) 走 EMIO 進 PL, 在 fm_top 接到 JA2-26 / 28;
#   UART1 (板上 USB-UART, MIO 48/49) 給 ps_app 印結果; 不用 AXI、不用 FCLK, PL 仍然只用自己的 100 MHz
#   fm_top 直接實例化 ps_bd (不用 wrapper): wrapper 會替 I2C 自動放 IOBUF, 兩個控制器就沒辦法併到同一組腳位
# 時序、HDMI、延遲線、65 MHz MMCM 直接引用 ../VGA_Screen、../Pong_HDMI 已上板驗證的檔案, 不複製一份, 修正才不會分岔

set root [file normalize [file join [file dirname [info script]] ..]]
set vga  [file normalize $root/../VGA_Screen]
set pong [file normalize $root/../Pong_HDMI]

create_project Fruit_Merge_I2C $root -part xc7z020clg484-1 -force
set_property board_part e-elements:ego-xz7:part0:1.1 [current_project]
set_property target_language VHDL [current_project]

add_files -norecurse [list \
    $vga/vga_pkg.vhd \
    $vga/delay_line.vhd \
    $vga/vga_timing.vhd \
    $vga/hdmi/adv7511_pkg.vhd \
    $vga/hdmi/adv7511_cfg.vhd \
    $vga/hdmi/hdmi_422.vhd \
    $pong/clk65.vhd \
    $root/fm_pkg.vhd \
    $root/i2c_filter.vhd \
    $root/i2c_master.vhd \
    $root/i2c_slave.vhd \
    $root/i2c_sniffer.vhd \
    $root/fm_bcd.vhd \
    $root/fm_phys.vhd \
    $root/fm_game.vhd \
    $root/fm_scoreboard.vhd \
    $root/fm_masters.vhd \
    $root/fm_spans.vhd \
    $root/fm_draw.vhd \
    $root/fm_core.vhd \
    $root/fm_top.vhd]
add_files -fileset constrs_1 -norecurse [list $root/fm.xdc $vga/hdmi/hdmi_adv7511.xdc]

# ---------------------------------------------------------------- Zynq PS
create_bd_design ps_bd
set ps7_vlnv [get_ipdefs -filter {NAME == processing_system7}]
set ps [create_bd_cell -type ip -vlnv $ps7_vlnv ps7]
# 板子的 preset (DDR、MIO、時脈、UART1 ...) 照 EGO-XZ7 board file
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} $ps
set_property -dict [list \
    CONFIG.PCW_I2C0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_I2C0_I2C0_IO {EMIO} \
    CONFIG.PCW_I2C1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_I2C1_I2C1_IO {EMIO} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_USE_M_AXI_GP0 {0} \
    CONFIG.PCW_EN_CLK0_PORT {0} \
    CONFIG.PCW_EN_RST0_PORT {0}] $ps
make_bd_intf_pins_external [get_bd_intf_pins ps7/IIC_0]
make_bd_intf_pins_external [get_bd_intf_pins ps7/IIC_1]
set_property name ps_i2c0 [get_bd_intf_ports IIC_0_0]
set_property name ps_i2c1 [get_bd_intf_ports IIC_1_0]
validate_bd_design
save_bd_design
set bd_file [get_files ps_bd.bd]
generate_target all $bd_file
# ps_bd 不是 top, 綜合時當作 fm_top 底下的一個元件
set_property synth_checkpoint_mode None $bd_file
close_bd_design ps_bd

set_property top fm_top [current_fileset]

add_files -fileset sim_1 -norecurse [list $root/i2c_tb.vhd $root/ps_slave_model.vhd $root/fm_bus_tb.vhd \
    $root/fm_phys_tb.vhd $root/fm_frame_tb.vhd]
set_property top i2c_tb [get_filesets sim_1]

update_compile_order -fileset sources_1
