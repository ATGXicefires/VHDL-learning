# 用法 (在專案根目錄): vivado -mode batch -source tools/build.tcl
# 跑 synth -> impl -> bitstream, 報告輸出到 sim_out/
# 產生的 bitstream 另外複製一份到專案根目錄的 link_top.bit: 這個檔要帶去另一台電腦燒 ZedBoard,
# 而 *.runs/ 不進 git

set root [file normalize [file join [file dirname [info script]] ..]]
set rpt $root/sim_out

open_project $root/LED_PingPong_Link.xpr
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

file copy -force $root/LED_PingPong_Link.runs/impl_1/link_top.bit $root/link_top.bit
