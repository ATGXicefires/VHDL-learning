"""Batch xsim runner for Fruit_Merge_I2C.

Usage (from the project root):
    python tools/sim.py compile
    python tools/sim.py i2c                         self-checking i2c_tb (2 masters + 2 slaves)
    python tools/sim.py phys                        self-checking fm_phys_tb (gravity, walls, merge)
    python tools/sim.py bus                         self-checking fm_bus_tb (M1..M4, 0x44, APB + stand-ins for the PS I2C)
    python tools/sim.py frame <name> [GENERIC=value ...]
    python tools/sim.py presets [name ...]

Outputs go to sim_out/:
  `frame`  captures one full 1024x768 frame of fm_core into <name>.png.
The video timing modules are reused from ../VGA_Screen (verified on the board);
this script compiles them from there.
"""

import os
import subprocess
import sys
from pathlib import Path

VIVADO_BIN = Path(os.environ.get("VIVADO_BIN", "D:/Vivado/2026.1/Vivado/bin"))
ROOT = Path(__file__).resolve().parent.parent
VGA = ROOT.parent / "VGA_Screen"
OUT = ROOT / "sim_out" / os.environ.get("SIM_OUT", "")

# Compile order matters: packages before the entities that use them
SOURCES = [
    VGA / "vga_pkg.vhd",
    VGA / "delay_line.vhd",
    VGA / "vga_timing.vhd",
    ROOT / "i2c_filter.vhd",
    ROOT / "i2c_master.vhd",
    ROOT / "i2c_slave.vhd",
    ROOT / "i2c_tb.vhd",
]
OPTIONAL = [
    ROOT / "fm_pkg.vhd",
    ROOT / "fm_bcd.vhd",
    ROOT / "fm_phys.vhd",
    ROOT / "fm_game.vhd",
    ROOT / "fm_scoreboard.vhd",
    ROOT / "fm_masters.vhd",
    ROOT / "fm_led_slave.vhd",
    ROOT / "apb_regs.vhd",
    ROOT / "i2c_sniffer.vhd",
    ROOT / "fm_spans.vhd",
    ROOT / "fm_draw.vhd",
    ROOT / "fm_core.vhd",
    ROOT / "ps_slave_model.vhd",
    ROOT / "fm_bus_tb.vhd",
    ROOT / "fm_phys_tb.vhd",
    ROOT / "fm_frame_tb.vhd",
]

# Frame presets: generics of fm_frame_tb (see its header)
PRESETS = {
    # 剛開機: 空箱子, 兩個 master 每個 frame 撞一次 (波形帶看得到仲裁紅線)
    "empty": dict(SKIP=1),
    # 箱子一開始就有 16 顆, 每個 frame 走 24 步讓它們堆好
    "preload": dict(PRELOAD="true", TICKS=24, SKIP=3),
    # 真的經 I2C 按按鈕: 左右移動再按 C 放下, 共 DROPS 顆
    "drops": dict(DROPS=5, MOVE=1, TICKS=8, SKIP=2),
    # SW2: M2 錯開半個 frame, 波形帶不會再有仲裁
    "stagger": dict(PRELOAD="true", TICKS=24, SKIP=3, SW=4),
    # 沒接跳線: 兩個 master 都收不到 ACK
    "nojumper": dict(JUMPER="false", SKIP=2),
    # PS 那組杜邦線沒接 (或 PS 程式沒在跑): M3 收不到 ACK, 遊戲照常
    "nops": dict(PS="false", SKIP=2),
    # 沒接跳線但開 SW3 內部迴路: 照常運作
    "loop": dict(JUMPER="false", SW=8, SKIP=2),
}


def tool(name):
    return str(VIVADO_BIN / f"{name}.bat")


def run(cmd):
    # xsim only reports VHDL assertion errors in its log, not via the exit code
    result = subprocess.run(cmd, cwd=OUT, capture_output=True, text=True)
    log = result.stdout + result.stderr
    if result.returncode != 0 or "ERROR:" in log:
        print(log)
        sys.exit(f"command failed: {cmd if isinstance(cmd, str) else ' '.join(cmd)}")
    return log


def compile_sources():
    OUT.mkdir(parents=True, exist_ok=True)
    sources = SOURCES + [s for s in OPTIONAL if s.exists()]
    # Relative paths: xvhdl.bat breaks on the spaces in the absolute project path
    run([tool("xvhdl"), *[os.path.relpath(s, OUT) for s in sources]])


def elaborate_and_run(top, generics):
    # xelab.bat splits unquoted KEY=VALUE at '=', so the command line is built by hand
    cmd = f'"{tool("xelab")}" -debug off {top} -s {top}_snap'
    for key, value in generics.items():
        cmd += f' -generic_top "{key}={value}"'
    run(cmd)
    return run([tool("xsim"), f"{top}_snap", "-R"])


def run_selfcheck(top, generics=None):
    log = elaborate_and_run(top, generics or {})
    for line in log.splitlines():
        if "Note:" in line or "Error:" in line or "Failure:" in line or "FAIL" in line:
            print(line.strip())
    if f"{top} PASS" not in log or "Error:" in log:
        print(log)
        sys.exit(f"{top} did not pass")


def ppm_to_png(ppm_path, png_path):
    from PIL import Image

    tokens = ppm_path.read_text().split()
    width, height, maxval = int(tokens[1]), int(tokens[2]), int(tokens[3])
    scale = 255 // maxval
    pixels = bytes(int(v) * scale for v in tokens[4:4 + width * height * 3])
    Image.frombytes("RGB", (width, height), pixels).save(png_path)


def run_frame(name, generics):
    log = elaborate_and_run("fm_frame_tb", generics)
    status = [line for line in log.splitlines() if "frame captured" in line]
    png = OUT / f"{name}.png"
    ppm_to_png(OUT / "frame.ppm", png)
    print(f"{png.name}: {status[0].strip() if status else ''}")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    command = sys.argv[1]
    compile_sources()
    args = dict(arg.split("=", 1) for arg in sys.argv[2:] if "=" in arg)
    if command == "compile":
        print("compiled")
    elif command == "i2c":
        run_selfcheck("i2c_tb", args)
    elif command == "phys":
        run_selfcheck("fm_phys_tb", args)
    elif command == "bus":
        run_selfcheck("fm_bus_tb", args)
    elif command == "frame":
        generics = dict(PRESETS.get(sys.argv[2], {}))
        generics.update(arg.split("=", 1) for arg in sys.argv[3:])
        run_frame(sys.argv[2], generics)
    elif command == "presets":
        for name in sys.argv[2:] or list(PRESETS):
            run_frame(name, PRESETS[name])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
