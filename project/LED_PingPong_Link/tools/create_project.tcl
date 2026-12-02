# 用法 (在專案根目錄): vivado -mode batch -source tools/create_project.tcl
# 會重建 LED_PingPong_Link.xpr, 原始碼留在根目錄不搬動 (和 LED_PingPong 相同的配置)
# 選 EGO-XZ7 的 board part 只是為了和其他專案一致; 腳位全在 XDC, 產生的 bit 在 ZedBoard 上一樣能用

set root [file normalize [file join [file dirname [info script]] ..]]

create_project LED_PingPong_Link $root -part xc7z020clg484-1 -force
set_property board_part e-elements:ego-xz7:part0:1.1 [current_project]
set_property target_language VHDL [current_project]

add_files -norecurse [list $root/pingpong16.vhd $root/onewire_link.vhd $root/link_top.vhd]
add_files -fileset constrs_1 -norecurse [list $root/link_pingpong.xdc]
set_property top link_top [current_fileset]

add_files -fileset sim_1 -norecurse [list $root/link_pingpong_tb.vhd]
set_property top link_pingpong_tb [get_filesets sim_1]

update_compile_order -fileset sources_1
