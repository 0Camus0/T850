#!/usr/bin/env python3
r"""Backyard 8 capture + water-level regression gate.

Runs the nine captures (screen space, water/splat, spheres at frames 24/90/300) and the
two 1800-frame water-level checks, then compares against
scripts/validation/backyard8_references.json. Every run passes
`--backyard8-quality full`, so a Steam Deck uses the unmodified base profile the
references were captured with.

`--deck-lake-levels` is a separate mode that checks only the settled lake height of the
three tuned Steam Deck levels (`quality`, `balanced`, `fast`). It forces the Deck levels
on any host, passes each level by name, measures the dump with that level's real particle
spacing, and uses the target -0.044 m +/- 0.015 m. It does not read or change
backyard8_references.json.

Example:
  cd T850
  LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu SDL_VIDEO_DRIVER=x11 \
    python3 scripts/validation/backyard8_regression.py

Deck lake-height mode (e.g. on macOS with Metal):
  python3 scripts/validation/backyard8_regression.py --api metal --shader-flow metal \
    --day-scene bin/macOS/Release/DayScene --deck-lake-levels

Windows:
  python scripts\validation\backyard8_regression.py --api d3d12 ^
    --day-scene bin\x64\Release\DayScene.exe

On macOS DayScene runs through scripts/macos/run-safe.sh (crash helper, GPU lock,
time limit); the crash helper is built with BuildCrashStack.sh when missing and
the script falls back to a direct run with a warning if that is unavailable.
"""
import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJECT = HERE.parents[1]          # T850
REPO = PROJECT.parent
DEFAULT_EXE = PROJECT / "bin" / "SteamDeck" / "Release" / "DayScene"
DEFAULT_ASSETS = PROJECT / "Assets" / "Scenes" / "Backyard8Fluid.json"
DEFAULT_REFS = HERE / "backyard8_references.json"
PREFIX = "dumps_"
CHANNELS = 3
DECK_LAKE_LEVELS = ("quality", "balanced", "fast")
DECK_LAKE_TARGET = -0.044
DECK_LAKE_TOLERANCE = 0.015
DEFAULT_DECK_SPACING = {"quality": 0.13, "balanced": 0.145, "fast": 0.16}
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
from macos_run_safe import macos_run_safe


def read_ppm(path):
    data = path.read_bytes()
    tokens = []
    i = 0
    # Read and discard the magic (P6/P3).
    while i < len(data) and data[i:i + 1].isspace():
        i += 1
    j = i
    while j < len(data) and not data[j:j + 1].isspace():
        j += 1
    magic = data[i:j]
    if magic not in (b"P6", b"P3"):
        raise ValueError(f"{path}: unsupported PPM magic {magic!r}")
    i = j
    while len(tokens) < 3:
        while i < len(data) and data[i:i + 1].isspace():
            i += 1
        if data[i:i + 1] == b"#":
            while i < len(data) and data[i:i + 1] not in (b"\n", b"\r"):
                i += 1
            continue
        j = i
        while j < len(data) and not data[j:j + 1].isspace():
            j += 1
        tokens.append(data[i:j])
        i = j
    width, height, maxval = int(tokens[0]), int(tokens[1]), int(tokens[2])
    if maxval > 255:
        raise ValueError(f"{path}: only 8-bit PPM is supported")
    # A binary PPM has exactly one whitespace separator after maxval. Do not skip all
    # whitespace here: the first pixel can legitimately be 9/10/13/32.
    if data[i:i + 2] == b"\r\n":
        i += 2
    elif i < len(data):
        i += 1
    payload = data[i:]
    channels = len(payload) // (width * height)
    if channels not in (3, 4):
        raise ValueError(f"{path}: {width}x{height} payload has {len(payload)} bytes")
    return width, height, channels, payload


def stats(path):
    width, height, channels, payload = read_ppm(path)
    n = 0
    sx = sy = sz = 0
    minx, maxx = width, -1
    miny, maxy = height, -1
    step = channels
    for i in range(0, width * height * channels, step):
        r, g, b = payload[i], payload[i + 1], payload[i + 2]
        if r == 0 and g == 0 and b == 0:
            continue
        n += 1
        sx += r
        sy += g
        sz += b
        x = (i // channels) % width
        y = (i // channels) // width
        if x < minx: minx = x
        if x > maxx: maxx = x
        if y < miny: miny = y
        if y > maxy: maxy = y
    if n == 0:
        return 0, [0, 0, 0, 0], [0.0, 0.0, 0.0]
    return n, [minx, maxx, miny, maxy], [sx / n, sy / n, sz / n]


def environment():
    env = os.environ.copy()
    if sys.platform.startswith("linux") and "SDL_VIDEO_DRIVER" not in env:
        env["SDL_VIDEO_DRIVER"] = "x11"
    return env


def load_assets(assets):
    try:
        return json.loads(Path(assets).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def base_spacing(assets):
    """The unmodified solver spacing from the scene JSON (default 0.13 m)."""
    solver = load_assets(assets).get("solver", {})
    try:
        radius = float(solver.get("particleRadius", 0.0))
    except (TypeError, ValueError):
        radius = 0.0
    return radius if radius > 0.0 else 0.13


def deck_spacing(assets, level):
    """The particle spacing a Deck level actually simulates with."""
    deck = load_assets(assets).get("deck", {}).get(level, {})
    try:
        radius = float(deck.get("particleRadius", 0.0))
    except (TypeError, ValueError):
        radius = 0.0
    if radius > 0.0:
        return radius
    return DEFAULT_DECK_SPACING.get(level, base_spacing(assets))


def find_dump(cwd, api, frame):
    dirs = [d for d in Path(cwd).glob(f"{PREFIX}{api}_f{frame}_*") if d.is_dir()]
    dirs.sort(key=lambda p: p.stat().st_mtime)
    return dirs[-1] if dirs else None


def run_capture(exe, assets, api, mode, frame, timeout, shader_flow=None):
    cwd = exe.parent
    for old in cwd.glob(f"{PREFIX}{api}_f{frame}_*"):
        if old.is_dir():
            shutil.rmtree(old, ignore_errors=True)
    args = ["--unattended", "--api", api, "--scene", "8",
            "--backyard-no-hud", "--backyard-start", "water",
            "--backyard8-quality", "full",
            "--width", "960", "--height", "540",
            "--regressionFixedDt", "0.0166667", "--postProcessMode", "compute",
            "--dump-frame", str(frame), "--logLevel", "error"]
    if shader_flow:
        args += ["--shaderFlow", shader_flow]
    if mode == "spheres":
        cfg = json.loads(assets.read_text(encoding="utf-8"))
        cfg["particles"]["renderMode"] = 0
        cfg["particles"]["style"] = 3
        cfg_path = Path(cwd) / f"backyard8_spheres_f{frame}.json"
        cfg_path.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
        args += ["--fluid-config", str(cfg_path)]
    else:
        args += ["--fluid-render", mode]
    prefix, outer_timeout = macos_run_safe(exe, timeout)
    result = subprocess.run(prefix + args, cwd=str(cwd), env=environment(),
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=outer_timeout)
    if result.returncode != 0:
        return None, f"exit {result.returncode}: {result.stdout[-500:]}"
    dump = find_dump(cwd, api, frame)
    if dump is None:
        return None, f"no {PREFIX}{api}_f{frame}_* directory"
    ppm = dump / "RT_Dump_FluidParticles.ppm"
    if not ppm.exists():
        return None, f"{dump.name}: no RT_Dump_FluidParticles.ppm"
    try:
        result_stats = stats(ppm)
    finally:
        shutil.rmtree(dump, ignore_errors=True)
    return result_stats, None


def compare(mode, frame, actual, reference, tolerances):
    pixels, bbox, mean = actual
    rpixels = reference["pixels"]
    rbbox = reference["bbox"]
    rmean = reference["mean"]
    tol = tolerances[str(frame)]
    dpx = abs(pixels - rpixels) / rpixels * 100.0
    dbox = max(abs(bbox[i] - rbbox[i]) for i in range(4))
    dmean = max(abs(mean[i] - rmean[i]) for i in range(3))
    ok = (dpx <= tol["pixel_percent"] and dbox <= tol["bbox_px"]
          and dmean <= tol["mean_levels"])
    detail = (f"{mode:12s} f{frame:<3d} px={pixels:6d} ({dpx:6.3f}%) "
              f"bbox={bbox} (dbox={dbox}) mean=({mean[0]:5.1f},{mean[1]:5.1f},"
              f"{mean[2]:5.1f}) (dmean={dmean:4.2f})")
    return ok, detail


def run_level(exe, api, start, timeout, shader_flow=None, quality="full",
              force_deck=False, spacing=0.13):
    with tempfile.TemporaryDirectory(prefix=f"b8level_{start}_") as tmp:
        env = environment()
        env["T850_PBF_DUMP"] = "1800"
        env["T850_PBF_DUMP_DIR"] = tmp
        if force_deck:
            env["T850_BACKYARD8_FORCE_DECK"] = "1"
        args = ["--unattended", "--api", api, "--scene", "8",
                "--backyard-no-hud", "--width", "640", "--height", "360",
                "--regressionFixedDt", "0.0166667", "--postProcessMode", "compute",
                "--dump-frame", "1800", "--logLevel", "error"]
        if quality:
            args += ["--backyard8-quality", quality]
        if shader_flow:
            args += ["--shaderFlow", shader_flow]
        if start == "water":
            args += ["--backyard-start", "water"]
        elif start == "lake":
            args += ["--backyard-start", "lake"]
        prefix, outer_timeout = macos_run_safe(exe, timeout)
        result = subprocess.run(prefix + args, cwd=str(exe.parent), env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=outer_timeout)
        if result.returncode != 0:
            return None, f"exit {result.returncode}: {result.stdout[-500:]}"
        csv_path = Path(tmp) / "pbf_f1800.csv"
        if not csv_path.exists():
            return None, f"missing {csv_path}"
        import pbf_water_level
        return pbf_water_level.measure(str(csv_path), spacing=spacing), None


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--day-scene", default=str(DEFAULT_EXE),
                        help="path to DayScene(.exe)")
    parser.add_argument("--api", default="vulkan")
    parser.add_argument("--assets", default=str(DEFAULT_ASSETS))
    parser.add_argument("--references", default=str(DEFAULT_REFS))
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--skip-captures", action="store_true")
    parser.add_argument("--skip-level", action="store_true")
    parser.add_argument("--shader-flow", default=None,
                        help="pass --shaderFlow <auto|metal|spirv> to DayScene")
    parser.add_argument("--deck-lake-levels", action="store_true",
                        help="check only the lake height of the tuned Deck levels "
                             "(quality/balanced/fast) with T850_BACKYARD8_FORCE_DECK=1, "
                             "using each level's particle spacing and target "
                             f"{DECK_LAKE_TARGET:+.3f} +/- {DECK_LAKE_TOLERANCE:.3f} m")
    args = parser.parse_args()

    exe = Path(args.day_scene).resolve()
    assets = Path(args.assets).resolve()
    if not exe.exists():
        print(f"ERROR: DayScene not found: {exe}")
        return 2
    refs = None
    if not args.deck_lake_levels:
        refs = json.loads(Path(args.references).read_text(encoding="utf-8"))
    sys.path.insert(0, str(HERE))
    failures = []

    if args.deck_lake_levels:
        print(f"Deck lake levels: api={args.api}, target {DECK_LAKE_TARGET:+.3f} "
              f"+/- {DECK_LAKE_TOLERANCE:.3f} m")
        for level_name in DECK_LAKE_LEVELS:
            spacing = deck_spacing(assets, level_name)
            level, error = run_level(exe, args.api, "lake", args.timeout, args.shader_flow,
                                     quality=level_name, force_deck=True, spacing=spacing)
            if error:
                print(f"FAIL deck lake {level_name}: {error}")
                failures.append(f"deck lake {level_name}")
                continue
            ok = abs(level - DECK_LAKE_TARGET) <= DECK_LAKE_TOLERANCE
            print(("PASS " if ok else "FAIL ")
                  + f"deck lake {level_name:8s}: {level:+.4f} m  (spacing {spacing:.3f}, "
                    f"target {DECK_LAKE_TARGET:+.3f} +/- {DECK_LAKE_TOLERANCE:.3f})")
            if not ok:
                failures.append(f"deck lake {level_name}")
    else:
        if not args.skip_captures:
            print(f"Captures: api={args.api}, {refs['capture']['width']}x"
                  f"{refs['capture']['height']}, start={refs['capture']['start']}")
            for mode in ("screen-space", "splat", "spheres"):
                for frame in refs["capture"]["frames"]:
                    actual, error = run_capture(exe, assets, args.api, mode, frame,
                                                args.timeout, args.shader_flow)
                    if error:
                        print(f"FAIL {mode} f{frame}: {error}")
                        failures.append(f"{mode} f{frame}")
                        continue
                    ok, detail = compare(mode, frame, actual,
                                         refs["references"][mode][str(frame)],
                                         refs["tolerances"])
                    print(("PASS " if ok else "FAIL ") + detail)
                    if not ok:
                        failures.append(f"{mode} f{frame}")

        if not args.skip_level:
            # Per start: the lake settles at the resting level; the sphere drop throws water over
            # the real rim (the coping top, 0.08 m above the water line), so it settles lower.
            spacing = base_spacing(assets)
            for start in ("lake", "water"):
                target = refs["water_level"][start]["target_m"]
                tolerance = refs["water_level"][start]["tolerance_m"]
                level, error = run_level(exe, args.api, start, args.timeout, args.shader_flow,
                                         quality="full", spacing=spacing)
                if error:
                    print(f"FAIL level {start}: {error}")
                    failures.append(f"level {start}")
                    continue
                ok = abs(level - target) <= tolerance
                print(("PASS " if ok else "FAIL ")
                      + f"level {start:5s}: {level:+.4f} m  (target {target:+.3f} +/- {tolerance:.3f})")
                if not ok:
                    failures.append(f"level {start}")

    if failures:
        print(f"RESULT: {len(failures)} failure(s): {', '.join(failures)}")
        return 1
    print("RESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
