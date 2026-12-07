# 用法 (在專案根目錄): vivado -mode batch -source tools/create_project.tcl
# 建立 Fruit_Merge_I2C.xpr (top = fm_top)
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
set_property top fm_top [current_fileset]

add_files -fileset sim_1 -norecurse [list $root/i2c_tb.vhd $root/fm_phys_tb.vhd $root/fm_frame_tb.vhd]
set_property top i2c_tb [get_filesets sim_1]

update_compile_order -fileset sources_1
