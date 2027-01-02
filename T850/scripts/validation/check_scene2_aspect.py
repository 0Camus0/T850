#!/usr/bin/env python3
"""Check scene 2 started directly at 1280x720 keeps the real aspect ratio.

Runs DayScene with --scene 2 (no --sceneFile), dumps a frame to a temporary
dump directory and verifies snapshot.json cam.aspect_ratio == 1280/720.

Example (from T850/):
  python3 scripts/validation/check_scene2_aspect.py --api metal
Windows:
  python scripts\\validation\\check_scene2_aspect.py --api d3d12 ^
    --day-scene bin\\x64\\Release\\DayScene.exe

On macOS DayScene runs through scripts/macos/run-safe.sh (crash helper, GPU lock,
time limit); the crash helper is built with BuildCrashStack.sh when missing and
the script falls back to a direct run with a warning if that is unavailable.
"""
import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJECT = HERE.parents[1]  # T850 source root
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
from macos_run_safe import macos_run_safe


def default_exe():
    if sys.platform == "win32":
        return PROJECT / "bin" / "x64" / "Release" / "DayScene.exe"
    if sys.platform == "darwin":
        return PROJECT / "bin" / "macOS" / "Release" / "DayScene"
    return PROJECT / "bin" / "SteamDeck" / "Release" / "DayScene"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--day-scene", default=str(default_exe()),
                        help="path to DayScene(.exe)")
    parser.add_argument("--api", default=None,
                        help="optional --api value passed to DayScene")
    parser.add_argument("--shader-flow", default=None,
                        help="optional --shaderFlow value passed to DayScene")
    parser.add_argument("--offscreen", action="store_true",
                        help="pass --offscreen (macOS uses a hidden window at the requested size)")
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--frame", type=int, default=2)
    parser.add_argument("--timeout", type=int, default=120)
    args = parser.parse_args()

    exe = Path(args.day_scene).resolve()
    if not exe.is_file():
        print(f"FAIL DayScene not found: {exe}")
        return 1
    cwd = exe.parent
    before = {p.name for p in cwd.glob("dumps_*") if p.is_dir()}
    day_args = ["--unattended", "--scene", "2",
                "--width", str(args.width), "--height", str(args.height),
                "--dump-frame", str(args.frame), "--logLevel", "error"]
    if args.api:
        day_args += ["--api", args.api]
    if args.shader_flow:
        day_args += ["--shaderFlow", args.shader_flow]
    if args.offscreen:
        day_args += ["--offscreen"]
    prefix, outer_timeout = macos_run_safe(exe, args.timeout)
    cmd = prefix + day_args
    try:
        result = subprocess.run(cmd, cwd=str(cwd), stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True,
                                timeout=outer_timeout)
    except subprocess.TimeoutExpired:
        print(f"FAIL DayScene timed out after {args.timeout}s: {' '.join(cmd)}")
        return 1
    new_dirs = [p for p in cwd.glob("dumps_*")
                if p.is_dir() and p.name not in before]
    new_dirs.sort(key=lambda p: p.stat().st_mtime)
    dump = next((d for d in reversed(new_dirs)
                 if (d / "snapshot.json").is_file()), None)
    if dump is None:
        tail = "\n".join(result.stdout.splitlines()[-15:])
        print(f"FAIL rc={result.returncode}: no new dump with snapshot.json; output:\n{tail}")
        for d in new_dirs:
            shutil.rmtree(d, ignore_errors=True)
        return 1
    try:
        snapshot = json.loads((dump / "snapshot.json").read_text(encoding="utf-8"))
        aspect = float(snapshot["cam"]["aspect_ratio"])
        expected = float(args.width) / float(args.height)
        ok = result.returncode == 0 and abs(aspect - expected) <= 1e-4
        print(f"{'PASS' if ok else 'FAIL'} scene 2 default {args.width}x{args.height}: "
              f"cam.aspect_ratio={aspect:.7f} expected={expected:.7f} rc={result.returncode}")
        return 0 if ok else 1
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"FAIL cannot read cam.aspect_ratio from {dump/'snapshot.json'}: {error}")
        return 1
    finally:
        shutil.rmtree(dump, ignore_errors=True)
        for d in new_dirs:
            if d != dump and d.exists():
                shutil.rmtree(d, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
