# 用法 (在專案根目錄): vivado -mode batch -source tools/create_project.tcl
# 建立 Fruit_Duel_I2C.xpr (top = duel_top)
# 時序、HDMI、物理、I2C slave 直接引用隔壁專案已上板驗證的檔案, 不複製一份, 修正才不會分岔
#   例外是 I2C master: 用這裡的 duel_i2c_master.vhd, 說明見它的檔頭

set root [file normalize [file join [file dirname [info script]] ..]]
set vga  [file normalize $root/../VGA_Screen]
set pong [file normalize $root/../Pong_HDMI]
set fm   [file normalize $root/../Fruit_Merge_I2C]

create_project Fruit_Duel_I2C $root -part xc7z020clg484-1 -force
set_property target_language VHDL [current_project]

add_files -norecurse [list \
    $vga/vga_pkg.vhd \
    $vga/delay_line.vhd \
    $vga/vga_timing.vhd \
    $vga/hdmi/adv7511_pkg.vhd \
    $vga/hdmi/adv7511_cfg.vhd \
    $vga/hdmi/hdmi_422.vhd \
    $pong/clk65.vhd \
    $fm/fm_pkg.vhd \
    $fm/i2c_filter.vhd \
    $fm/i2c_slave.vhd \
    $fm/i2c_sniffer.vhd \
    $fm/fm_bcd.vhd \
    $fm/fm_phys.vhd \
    $fm/fm_spans.vhd \
    $root/duel_pkg.vhd \
    $root/duel_i2c_master.vhd \
    $root/duel_link.vhd \
    $root/duel_game.vhd \
    $root/duel_draw.vhd \
    $root/duel_core.vhd \
    $root/duel_top.vhd]
add_files -fileset constrs_1 -norecurse [list $root/duel.xdc $vga/hdmi/hdmi_adv7511.xdc]
set_property top duel_top [current_fileset]

add_files -fileset sim_1 -norecurse [list $root/duel_link_tb.vhd $root/duel_tb.vhd $root/duel_frame_tb.vhd]
set_property top duel_link_tb [get_filesets sim_1]

update_compile_order -fileset sources_1
