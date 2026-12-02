@echo off
rem Usage: program_bit.bat <file.bit>   (or drag a .bit file onto this file)
rem The per-project .bat files call this with their bitstream path.
setlocal
if "%~1"=="" (
    echo Drag a .bit file onto this file, or double-click one of the project .bat files.
    pause
    exit /b 1
)

rem Vivado location: VIVADO_BIN env var wins, otherwise the newest D:\Vivado\<ver>
if not defined VIVADO_BIN (
    for /d %%V in ("D:\Vivado\*") do if exist "%%V\Vivado\bin\vivado.bat" set "VIVADO_BIN=%%V\Vivado\bin"
)
if not exist "%VIVADO_BIN%\vivado.bat" (
    echo Vivado not found. Set VIVADO_BIN to the folder that holds vivado.bat.
    pause
    exit /b 1
)

echo Programming %~nx1 ...
rem Run from TEMP so vivado's .jou/.log/.Xil never land in the repo
pushd "%TEMP%"
call "%VIVADO_BIN%\vivado.bat" -mode batch -nojournal -nolog -notrace -source "%~dp0program.tcl" -tclargs "%~f1"
set "RC=%ERRORLEVEL%"
popd

echo.
if "%RC%"=="0" (echo ===== OK =====) else (echo ===== FAILED ^(exit %RC%^) =====)
if not defined NOPAUSE pause
exit /b %RC%
