# 用法 (在專案根目錄): vivado -mode batch -source tools/build.tcl
# 合成、實作、產生 bitstream, 複製成根目錄的 duel_top.bit (兩塊板都燒它); 先用 tools/create_project.tcl 建立專案
# 報告輸出到 sim_out/

set root [file normalize [file join [file dirname [info script]] ..]]
set rpt  $root/sim_out

open_project $root/Fruit_Duel_I2C.xpr
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "synth_1 failed"
}

launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "impl_1 failed"
}

file mkdir $rpt
open_run impl_1
report_timing_summary -max_paths 5 -file $rpt/timing.rpt
report_utilization -file $rpt/utilization.rpt
report_io -file $rpt/io.rpt
report_drc -file $rpt/drc.rpt

# 時序沒過就不更新 duel_top.bit, 免得把有問題的檔案拿去另一台電腦燒
set wns [get_property SLACK [get_timing_paths -setup]]
set whs [get_property SLACK [get_timing_paths -hold]]
puts "WNS = $wns, WHS = $whs"
if {$wns < 0 || $whs < 0} {
    error "timing not met"
}
file copy -force $root/Fruit_Duel_I2C.runs/impl_1/duel_top.bit $root/duel_top.bit
