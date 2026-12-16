# 用法 (在專案根目錄): xsdb tools/program.tcl
#   (xsdb 在 Vivado 的 bin 底下, 例如 D:/Vivado/2026.1/Vivado/bin/xsdb.bat)
# 透過 JTAG: 重置整顆晶片 -> 燒 fm_top.bit -> 設定 PS (ps7_init) -> 下載 ps_app.elf 並執行
#   PL 和 PS 一定要一起燒: 只燒 bit 時 PS 沒有程式, 匯流排上就少了 PS 這兩個控制器 (畫面會顯示 PS SLAVE 50 NO ACK)
# 偵測不到 FPGA 時先確認 SW8 全 ON 並重新上電
# 終端機: 板上 USB-UART, 115200 8N1

set root [file normalize [file join [file dirname [info script]] ..]]
set bit  $root/Fruit_Merge_I2C.runs/impl_1/fm_top.bit
set elf  $root/ps_app/ps_app.elf
set init $root/ps_app/ps7_init.tcl

foreach f [list $bit $elf $init] {
    if {![file exists $f]} {
        # 訊息用英文: 主控台會把中文印成亂碼
        error "not found: $f (run tools/build.tcl, then python tools/build_ps.py)"
    }
}

connect
# 板上的 USB-JTAG 可能開出不只一個通道, 找得到 APU 的才是接到 Zynq 的那個
if {[catch {targets -set -nocase -filter {name =~ "APU*"}}]} {
    error "Zynq not found: check the USB cable, set SW8 all ON and power-cycle"
}
rst -system
after 1000

targets -set -nocase -filter {name =~ "xc7z020*"}
fpga -file $bit

targets -set -nocase -filter {name =~ "*Cortex-A9*#0"}
source $init
ps7_init
ps7_post_config
dow $elf
con
puts "PROGRAMMED: fm_top.bit + ps_app.elf (open a terminal at 115200 8N1)"
