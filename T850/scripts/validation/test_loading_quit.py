#!/usr/bin/env python3
"""Deterministic quit-during-load test (hidden DayScene --loadingQuitAt N).

For each scene:
  1. count loading progress calls with --loadingQuitAt 0 (counts, logs the total,
     then raises the normal quit path after loading);
  2. run a deterministic sample of those progress indices with --loadingQuitAt N,
     checking exit code 0, the LoadingCancelled path, "Driver destroyed", no VMA
     leak report / assertion and no Vulkan validation error.

Every run goes through scripts/macos/run-safe.sh with the GPU lock (T850_LOCKED is
removed from the environment) from the executable output directory.
"""
import argparse
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

SOURCE_ROOT = Path(__file__).resolve().parents[2]  # T850/
DEFAULT_EXE_DIR = SOURCE_ROOT / "bin" / "macOS" / "Debug"
DEFAULT_RUN_SAFE = SOURCE_ROOT / "scripts" / "macos" / "run-safe.sh"

LEAK_PATTERNS = [
    r"\[Vulkan\]\[VMA\]",
    r"UNFREED ALLOCATION",
    r"UNFREED VIRTUAL ALLOCATION",
    r"Some allocations were not freed",
    r"Assertion failed",
    r"VUID-",
]
QUIT_RE = re.compile(r"\[LoadingProgress\] progress events=(\d+) \(quitAt=0\)")
REQUEST_RE = re.compile(r"\[LoadingProgress\] requesting quit at progress event (\d+)")
MOLTENVK_INFO_RE = re.compile(r"\[mvk-info\][^\n]*\n?")


def clean_log(text):
    # MoltenVK writes [mvk-info] lines to stderr and can interleave them inside a stdout log
    # line, splitting phrases such as "Loading cancelled" / "Shutdown complete". Remove those
    # inserted segments before checking normal log messages.
    return MOLTENVK_INFO_RE.sub("", text)


def run_one(exe_dir, exe, run_safe, api, scene, quit_at, seconds, log_path,
            extra_args=None):
    env = os.environ.copy()
    env.pop("T850_LOCKED", None)  # let run-safe.sh take /private/tmp/t850-gpu.lock
    args = [
        str(run_safe), str(seconds), str(exe),
        "--unattended", "--api", api, "--scene", str(scene),
        *(extra_args or []),
        "--loadingQuitAt", str(quit_at),
    ]
    try:
        with open(log_path, "w", encoding="utf-8", errors="replace") as log:
            proc = subprocess.run(args, cwd=exe_dir, env=env, stdout=log,
                                  stderr=subprocess.STDOUT,
                                  timeout=seconds + 30)
        return proc.returncode
    except subprocess.TimeoutExpired:
        return 124


def load_log(path):
    return path.read_text(encoding="utf-8", errors="replace")


def leak_reports(text):
    return [pattern for pattern in LEAK_PATTERNS if re.search(pattern, text)]


def sample_indices(total, count):
    if total <= 0:
        return []
    if count <= 0:
        return []
    if count == 1:
        return [total]
    indices = sorted({max(1, min(total, round(1 + i * (total - 1) / (count - 1))))
                      for i in range(count)})
    return indices


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe-dir", type=Path, default=DEFAULT_EXE_DIR)
    parser.add_argument("--exe", default="DayScene")
    parser.add_argument("--api", default="vulkan")
    parser.add_argument("--scenes", default="0 1 2 3 4 5 6 7 8",
                        help="space-separated scene ids (default: all 9)")
    parser.add_argument("--samples", type=int, default=5,
                        help="progress indices to sample per scene (default 5)")
    parser.add_argument("--seconds", type=int, default=180,
                        help="run-safe time limit per run (default 180)")
    parser.add_argument("--log-dir", type=Path, default=None)
    parser.add_argument("--run-safe", type=Path, default=DEFAULT_RUN_SAFE)
    parser.add_argument("--scene-arg", action="append", default=[], metavar="SCENE=ARGS",
                        help="extra command-line arguments for one scene, repeatable "
                             "(for example 2=--sceneFile Scenes/Q3/q3dm6_mod_3.t8scene)")
    parser.add_argument("--extra-quits", default="", metavar='"SCENE=N,N ..."',
                        help="additional progress indices to include per scene "
                             "(for example \"0:193,228 1:289\")")
    args = parser.parse_args()

    scene_args = {}
    for item in args.scene_arg:
        scene, sep, extra = item.partition("=")
        if not sep or not scene.strip():
            parser.error(f"--scene-arg expects SCENE=ARGS, got '{item}'")
        scene_args[scene.strip()] = shlex.split(extra)
    extra_quits = {}
    for item in args.extra_quits.split():
        scene, sep, values = item.partition(":")
        if not sep or not scene:
            parser.error(f"--extra-quits expects SCENE=N,N, got '{item}'")
        for value in values.split(","):
            if not value:
                continue
            try:
                extra_quits.setdefault(scene, set()).add(int(value))
            except ValueError:
                parser.error(f"--extra-quits has a non-integer index '{value}'")

    exe_dir = args.exe_dir.resolve()
    exe = exe_dir / args.exe
    log_dir = args.log_dir or (SOURCE_ROOT / "build" / "diag" / "loading_quit")
    log_dir.mkdir(parents=True, exist_ok=True)
    if not exe.exists():
        print(f"FAIL: executable not found: {exe}", file=sys.stderr)
        return 1
    if not args.run_safe.exists():
        print(f"FAIL: run-safe.sh not found: {args.run_safe}", file=sys.stderr)
        return 1

    failures = []
    total_runs = 0
    for scene in args.scenes.split():
        tag = f"s{scene}"
        extra_args = scene_args.get(scene, [])
        count_log = log_dir / f"{tag}-{args.api}-count.log"
        rc = run_one(exe_dir, exe, args.run_safe, args.api, scene, 0,
                     args.seconds, count_log, extra_args)
        total_runs += 1
        text = clean_log(load_log(count_log))
        match = QUIT_RE.search(text)
        if rc != 0 or not match:
            failures.append(f"scene {scene} count: rc={rc} events={match.group(1) if match else 'missing'}")
            print(f"[FAIL] scene {scene} count rc={rc} events={match.group(1) if match else 'missing'}  ({count_log})")
            continue
        total = int(match.group(1))
        leaks = leak_reports(text)
        if "Driver destroyed" not in text:
            failures.append(f"scene {scene} count: Driver destroyed missing")
        if leaks:
            failures.append(f"scene {scene} count: leak/error markers {leaks}")
        extra_indices = extra_quits.get(scene, set())
        invalid_indices = sorted(n for n in extra_indices if n < 1 or n > total)
        if invalid_indices:
            failures.append(f"scene {scene}: extra quit indices out of range {invalid_indices} (total={total})")
            print(f"  [FAIL] extra quit indices out of range {invalid_indices} (total={total})")
        indices = sorted(set(sample_indices(total, args.samples)) |
                         {n for n in extra_indices if 1 <= n <= total})
        print(f"[scene {scene}] progress events={total}, sampling {indices}")
        for n in indices:
            sample_log = log_dir / f"{tag}-{args.api}-quit-{n}.log"
            rc = run_one(exe_dir, exe, args.run_safe, args.api, scene, n,
                         args.seconds, sample_log, extra_args)
            total_runs += 1
            sample_text = clean_log(load_log(sample_log))
            reasons = []
            if rc != 0:
                reasons.append(f"rc={rc}")
            if not REQUEST_RE.search(sample_text):
                reasons.append("request log missing")
            if "Loading cancelled by quit request" not in sample_text:
                reasons.append("Loading cancelled missing")
            if "Driver destroyed" not in sample_text:
                reasons.append("Driver destroyed missing")
            if "ImGuiSystem] Shutdown complete" not in sample_text:
                reasons.append("ImGui shutdown missing")
            sample_leaks = leak_reports(sample_text)
            if sample_leaks:
                reasons.append(f"leak markers {sample_leaks}")
            if reasons:
                failures.append(f"scene {scene} n={n}: " + ", ".join(reasons))
                print(f"  [FAIL] n={n}: " + ", ".join(reasons) + f"  ({sample_log})")
            else:
                print(f"  [PASS] n={n}  ({sample_log})")

    print(f"Loading quit test: {total_runs} run(s), {len(failures)} failure(s)")
    if failures:
        for failure in failures:
            print("  " + failure)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
