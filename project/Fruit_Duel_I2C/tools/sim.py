"""Batch xsim runner for Fruit_Duel_I2C.

Usage (from the project root):
    python tools/sim.py link                        self-checking duel_link_tb (two boards, one I2C bus)
    python tools/sim.py sweep                       duel_link_tb PART=1: B starts 0..79 clocks after A's STOP
    python tools/sim.py duel                        self-checking duel_tb (link + game rules on both boards)
    python tools/sim.py frame <name> [GENERIC=value ...]
    python tools/sim.py presets [name ...]

Each run works in its own folder sim_out/<name>/, so several can run at the same time.
A frame preset simulates several full video frames and takes a few minutes.
`frame` saves one full 1024x768 frame of duel_core as sim_out/<name>.png.
The I2C, physics and video modules are reused from the sibling projects.
"""

import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

VIVADO_BIN = Path(os.environ.get("VIVADO_BIN", "D:/Vivado/2026.1/Vivado/bin"))
ROOT = Path(__file__).resolve().parent.parent
VGA = ROOT.parent / "VGA_Screen"
FM = ROOT.parent / "Fruit_Merge_I2C"

# Compile order matters: packages before the entities that use them
SOURCES = [
    VGA / "vga_pkg.vhd",
    VGA / "delay_line.vhd",
    VGA / "vga_timing.vhd",
    FM / "fm_pkg.vhd",
    FM / "i2c_filter.vhd",
    FM / "i2c_slave.vhd",
    FM / "i2c_sniffer.vhd",
    FM / "fm_bcd.vhd",
    FM / "fm_phys.vhd",
    FM / "fm_spans.vhd",
    ROOT / "duel_pkg.vhd",
    ROOT / "duel_i2c_master.vhd",
    ROOT / "duel_link.vhd",
    ROOT / "duel_game.vhd",
    ROOT / "duel_draw.vhd",
    ROOT / "duel_core.vhd",
    ROOT / "duel_link_tb.vhd",
    ROOT / "duel_tb.vhd",
    ROOT / "duel_frame_tb.vhd",
]

# Frame presets: generics of duel_frame_tb (see its header)
PRESETS = {
    # 剛開機, 沒接對手
    "nolink": dict(PEER="false", SKIP=1),
    # 對手在線上、已按準備, 自己還沒按
    "ready": dict(PEER_ST=1, SKIP=2),
    # 對戰中, 垃圾還在排隊
    "play": dict(PRELOAD="true", PEER_ST=2, ATTACK_N=12, TICKS=30, SKIP=4),
    # 對手輸了
    "win": dict(PRELOAD="true", PEER_ST=2, PEER_END=3, TICKS=30, SKIP=4),
    # 輸 / 平手的版面; OVER_T=0 = 一連上線就判輸, 真的塞到滿要跑幾十個 frame (輸的規則由 duel_tb 檢查)
    "lose": dict(PRELOAD="true", PEER_ST=2, ATTACK_N=12, TICKS=30, OVER_T=0, SKIP=4),
    "draw": dict(PRELOAD="true", PEER_ST=2, PEER_END=3, TICKS=30, OVER_T=0, SKIP=4),
    # 打到一半拔線
    "lostlink": dict(PRELOAD="true", PEER_ST=2, CUT="true", TICKS=20, SKIP=8),
    # 單機練習 (SW3)
    "solo": dict(PRELOAD="true", PEER="false", SW=8, TICKS=30, SKIP=2),
    # 碰撞模式 + 只抓有仲裁的 (SW1 + SW2): 波形帶要看得到仲裁紅線
    "collide": dict(PRELOAD="true", PEER_ST=2, SW=6, TICKS=20, SKIP=8),
}


def tool(name):
    return str(VIVADO_BIN / f"{name}.bat")


def run(cmd, out):
    # xsim only reports VHDL assertion errors in its log, not via the exit code
    result = subprocess.run(cmd, cwd=out, capture_output=True, text=True, errors="replace")
    log = result.stdout + result.stderr
    if result.returncode != 0 or "ERROR:" in log:
        print(log)
        sys.exit(f"command failed: {cmd if isinstance(cmd, str) else ' '.join(cmd)}")
    return log


def compile_sources(out):
    out.mkdir(parents=True, exist_ok=True)
    # Relative paths: xvhdl.bat breaks on the spaces in the absolute project path
    run([tool("xvhdl"), *[os.path.relpath(s, out) for s in SOURCES if s.exists()]], out)


def elaborate_and_run(top, generics, out):
    compile_sources(out)
    # xelab.bat splits unquoted KEY=VALUE at '=', so the command line is built by hand
    cmd = f'"{tool("xelab")}" -debug off {top} -s {top}_snap'
    for key, value in generics.items():
        cmd += f' -generic_top "{key}={value}"'
    run(cmd, out)
    return run([tool("xsim"), f"{top}_snap", "-R"], out)


def run_selfcheck(name, top, generics):
    log = elaborate_and_run(top, generics, ROOT / "sim_out" / name)
    for line in log.splitlines():
        if "Note:" in line or "Error:" in line or "Failure:" in line or "FAIL" in line:
            print(line.strip())
    if f"{top} PASS" not in log or "Error:" in log:
        sys.exit(f"{top} did not pass")


def run_frame(name, generics):
    from PIL import Image

    out = ROOT / "sim_out" / name
    log = elaborate_and_run("duel_frame_tb", generics, out)
    status = [line for line in log.splitlines() if "frame captured" in line]
    tokens = (out / "frame.ppm").read_text().split()
    width, height, maxval = int(tokens[1]), int(tokens[2]), int(tokens[3])
    pixels = bytes(int(v) * (255 // maxval) for v in tokens[4:4 + width * height * 3])
    png = ROOT / "sim_out" / f"{name}.png"
    Image.frombytes("RGB", (width, height), pixels).save(png)
    print(f"{png.name}: {status[0].strip() if status else ''}")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    command = sys.argv[1]
    args = dict(arg.split("=", 1) for arg in sys.argv[2:] if "=" in arg)
    if command == "link":
        run_selfcheck("link", "duel_link_tb", args)
    elif command == "sweep":
        run_selfcheck("sweep", "duel_link_tb", {"PART": 1, **args})
    elif command == "duel":
        run_selfcheck("duel", "duel_tb", args)
    elif command == "frame":
        generics = dict(PRESETS.get(sys.argv[2], {}))
        generics.update(args)
        run_frame(sys.argv[2], generics)
    elif command == "presets":
        # xsim is single-threaded and each preset has its own folder, so they run side by side
        with ThreadPoolExecutor(max_workers=max(1, (os.cpu_count() or 2) // 2)) as pool:
            jobs = [pool.submit(run_frame, n, PRESETS[n]) for n in sys.argv[2:] or list(PRESETS)]
            for job in jobs:
                job.result()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
