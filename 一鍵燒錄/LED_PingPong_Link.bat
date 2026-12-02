@echo off
rem Two-board LED ping-pong (EGO-XZ7 + ZedBoard): both boards use this same bitstream
call "%~dp0program_bit.bat" "%~dp0..\project\LED_PingPong_Link\link_top.bit"
