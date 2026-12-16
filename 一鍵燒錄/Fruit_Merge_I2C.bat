@echo off
rem LAB 8: I2C fruit-merge game + Zynq PS hardware I2C as the referee
rem Programs fm_top.bit AND runs ps_app.elf on the PS (xsdb), see project\Fruit_Merge_I2C\tools\program.tcl
rem Then open a serial terminal on the board's USB-UART at 115200 8N1
setlocal
if not defined VIVADO_BIN (
    for /d %%V in ("D:\Vivado\*") do if exist "%%V\Vivado\bin\xsdb.bat" set "VIVADO_BIN=%%V\Vivado\bin"
)
if not exist "%VIVADO_BIN%\xsdb.bat" (
    echo xsdb not found. Set VIVADO_BIN to the folder that holds xsdb.bat.
    pause
    exit /b 1
)

echo Programming fm_top.bit + ps_app.elf ...
rem Run from TEMP so xsdb's log files never land in the repo
pushd "%TEMP%"
call "%VIVADO_BIN%\xsdb.bat" "%~dp0..\project\Fruit_Merge_I2C\tools\program.tcl"
set "RC=%ERRORLEVEL%"
popd

echo.
if "%RC%"=="0" (echo ===== OK =====) else (echo ===== FAILED ^(exit %RC%^) =====)
if not defined NOPAUSE pause
exit /b %RC%
