@echo off
rem Two-board fruit duel over I2C (EGO-XZ7 + ZedBoard): both boards use this same bitstream
call "%~dp0program_bit.bat" "%~dp0..\project\Fruit_Duel_I2C\duel_top.bit"
