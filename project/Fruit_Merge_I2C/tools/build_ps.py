"""Build the Zynq PS program (ps_app) for Fruit_Merge_I2C.

Usage (from the project root, after tools/build.tcl has written fm_top.xsa):
    python tools/build_ps.py

Bare metal, no Vitis: this machine's Vitis 2026.1 cannot create a Zynq-7000 platform (its Zynq
support files are missing and the install folder needs admin rights), so ps_app/main.c talks to the
PS's hardware I2C / UART registers directly and is compiled here with Arm's arm-none-eabi-gcc.

Outputs (next to the source, used by tools/program.tcl):
    ps_app/ps_app.elf      the program, runs from OCM (0x0000_0000), no DDR needed
    ps_app/ps7_init.tcl    PS setup (clocks, MIO, UART) taken straight out of fm_top.xsa (it is a zip)

Compiler search: ARM_GCC_BIN, then D:/arm-gnu-toolchain-*/bin (Arm GNU Toolchain, arm-none-eabi,
mingw-w64-x86_64 zip from developer.arm.com), then AMD's copy under D:/Vivado/<ver>/gnu/aarch32.
"""

import glob
import os
import subprocess
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "ps_app")
XSA = os.path.join(ROOT, "fm_top.xsa")

CANDIDATES = [os.environ.get("ARM_GCC_BIN", "")] + \
    sorted(glob.glob("D:/arm-gnu-toolchain-*/bin"), reverse=True) + \
    sorted(glob.glob("D:/Vivado/*/gnu/aarch32/nt/gcc-arm-none-eabi/bin"), reverse=True)

# Cortex-A9, ARM mode, no FPU use (soft float): no VFP setup needed at start-up.
# -mno-unaligned-access: with the MMU off every access is strongly ordered and must be aligned.
CFLAGS = ["-mcpu=cortex-a9", "-marm", "-mfloat-abi=soft", "-mno-unaligned-access",
          "-O2", "-g", "-std=c11", "-ffreestanding", "-fno-builtin", "-Wall", "-Wextra", "-Werror"]


def find_gcc():
    for d in CANDIDATES:
        gcc = os.path.join(d, "arm-none-eabi-gcc.exe")
        if d and os.path.isfile(gcc):
            return gcc
    sys.exit("arm-none-eabi-gcc not found: unzip Arm's arm-gnu-toolchain-<ver>-mingw-w64-x86_64-"
             "arm-none-eabi.zip to D:/arm-gnu-toolchain-<ver>, or set ARM_GCC_BIN")


def run(cmd):
    result = subprocess.run(cmd, cwd=APP, capture_output=True, text=True)
    if result.returncode != 0:
        print(result.stdout + result.stderr)
        sys.exit(f"failed: {' '.join(cmd)}")
    return result.stdout


def main():
    if not os.path.isfile(XSA):
        sys.exit(f"{XSA} not found: run tools/build.tcl first")
    gcc = find_gcc()
    print("compiler:", gcc)

    run([gcc, *CFLAGS, "-nostdlib", "-nostartfiles", "-T", "lscript.ld",
         "startup.S", "main.c", "-lgcc", "-o", "ps_app.elf", "-Wl,--gc-sections"])
    size = os.path.join(os.path.dirname(gcc), "arm-none-eabi-size.exe")
    print(run([size, "ps_app.elf"]).strip())

    with zipfile.ZipFile(XSA) as z:
        with open(os.path.join(APP, "ps7_init.tcl"), "wb") as f:
            f.write(z.read("ps7_init.tcl"))
    print("ps_app/ps_app.elf and ps_app/ps7_init.tcl are ready")


main()
