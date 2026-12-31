#!/usr/bin/env python3
"""Per-stage Metal argument-buffer limit check (B1, DESIGN-targets.md §7.4).

Pure Python 3, standard library only, no network. Runnable from any cwd:
the source root is derived from this file's location (``<root>/scripts/
validation/`` -> ``<root>``) and can be overridden with ``--root``.

Targets and limits mirror ``ProfileTargetDesc`` / ``GetProfileTargets()``
in ``Framework/src/utils/RuntimeProfile.cpp`` (DESIGN-targets.md §2.2).
Keep the table below in sync with that C++ table when a target changes:

    macos: 36 B/px, 7 colour attachments, 16 samplers/stage,
           31 textures/stage, 31 buffers/stage
    ios:   32 B/px, 7 colour attachments, 16 samplers/stage,
           31 textures/stage, 31 buffers/stage

In B1 both targets have empty ``targetShaders`` (top-level shared
``Assets/Shaders/<stem>.metal`` files are used); from B2 the stems
``FS_Mesh``/``FS_Quad`` resolve to ``Assets/Shaders/targets/<target>/
<stem>.metal`` (missing target file is a failure) -- see ``TARGET_SHADERS``
below.

Variant source: with ``--batch`` the TSV rows are the variant list and
translated ``.meta`` files next to it are checked too; without ``--batch``
the tracked ``Assets/Shaders/shader_permutations.json`` is used so a clean
checkout (no ignored ``build/metal-port/``) works. Every declared
``Assets/Shaders/**/*.metal`` file is also scanned (target subdirs
included) so shaders absent from the manifest are covered.

``T850Args`` member kinds are parsed per stage from the resolved, include
expanded ``.metal`` source: ``sampler`` members, ``texture*`` members and
buffer/UBO members (``constant ...*``, ``device ...*`` / ``const device
...*`` pointers). Quoted ``#include "include/..."`` directives are expanded
relative to ``Assets/Shaders`` recursively, include-once, with cycle
detection; a missing include file is reported and skipped (B1 has no
includes yet), a cycle is a failure.

GBuffer layouts are embedded constants (DESIGN §2.2/§8): default/macos
36 B/px, ios 32 B/px, 7 attachments each, validated against the targets.

Exit code is non-zero on any failure; failures name shader and number, e.g.
``FAIL target=ios shader=FS_Mesh.hlsl variant=row 3 defines=... stage=FS
samplers=24 limit=16``.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

# Keep in sync with RuntimeProfile.cpp GetProfileTargets() (§2.2).
TARGETS = {
    "macos": {
        "maxColorAttachments": 7,
        "maxColorBytesPerPixel": 36,
        "maxSamplersPerStage": 16,
        "maxTexturesPerStage": 31,
        "maxBuffersPerStage": 31,
    },
    "ios": {
        "maxColorAttachments": 7,
        "maxColorBytesPerPixel": 32,
        "maxSamplersPerStage": 16,
        "maxTexturesPerStage": 31,
        "maxBuffersPerStage": 31,
    },
}

# Stems with target-specific files. Empty in B1; {"FS_Mesh", "FS_Quad"}
# from B2 (DESIGN §2.2 / §5.1). Keep in sync with RuntimeProfile.cpp.
TARGET_SHADERS = {
    "macos": set(),
    "ios": set(),
}

# GBuffer layouts (DESIGN §2.2 default fallback, §8 ios override).
GBUFFER_LAYOUTS = {
    # target -> (layout name, colour formats in order)
    "macos": ("gbuffer", ["RGBA8", "RGBA16F", "RGBA8", "RGBA8",
                          "RGBA16F", "RGBA8", "RGBA8"]),
    "ios": ("gbuffer", ["RGBA8", "RGBA16F", "RGBA8", "RGBA8",
                        "RGBA8", "RGBA8", "RGBA8"]),
}

# Bytes per pixel per colour format (DESIGN §2.4 byte table).
FORMAT_BYTES = {
    "RGBA8": 4, "RGB8": 4, "RGBA16F": 8, "RGBA32F": 16,
    "R8": 1, "F16": 2, "F32": 4,
    "RG11B10": 8, "RGB9E5": 8, "RGB10A2": 8,
}

MAX_INCLUDE_DEPTH = 16

_INCLUDE_RE = re.compile(r'^\s*#\s*include\s+"([^"]+)"')
_T850ARGS_RE = re.compile(r"struct\s+T850Args\s*\{(.*?)\n\};", re.S)
_MEMBER_RE = re.compile(
    r"^(?P<type>.*?)\s*\*?\s*(?P<name>\w+)\s*\[\[id\((?P<id>\d+)\)\]\]\s*;?\s*$"
)


def resolve_root(raw: str | None) -> Path:
    """Resolve the T850 source root (the dir holding ``Assets/Shaders``)."""
    candidates = []
    if raw:
        base = Path(raw).expanduser()
        candidates.append(base)
        candidates.append(base / "T850")
    # This file lives at <source-root>/scripts/validation/.
    candidates.append(Path(__file__).resolve().parents[2])
    candidates.append(Path.cwd())
    for cand in candidates:
        if (cand / "Assets" / "Shaders").is_dir():
            return cand
    return candidates[0] if candidates else Path(".")


def stem_of(filename: str) -> str:
    return filename.rsplit(".", 1)[0] if "." in filename else filename


def stage_of(filename: str) -> str:
    stem = stem_of(filename)
    if stem.startswith("VS_") or stem == "VS":
        return "VS"
    if stem.startswith("CS_") or stem == "CS":
        return "CS"
    if stem.startswith("FS_") or stem == "FS":
        return "FS"
    return "FS" if stem.startswith("FS") else "VS" if stem.startswith("VS") else "CS"


def resolve_metal_path(shaders_root: Path, target: str, hlsl_filename: str) -> Path:
    """Target file when the stem is in targetShaders, else top-level."""
    stem = stem_of(hlsl_filename)
    if stem in TARGET_SHADERS.get(target, set()):
        return shaders_root / "targets" / target / f"{stem}.metal"
    return shaders_root / f"{stem}.metal"


def expand_includes(text: str, shaders_root: Path, stack: list[Path],
                    seen: set[Path], warnings: list[str], failures: list[str]) -> str:
    """Expand quoted ``#include`` directives relative to ``shaders_root``.

    Include-once (``seen`` is shared across the whole expansion), cycle
    detection via ``stack``. Missing include files are reported and
    skipped; cycles and ``..``/absolute paths are failures.
    """
    out: list[str] = []
    for line in text.splitlines():
        m = _INCLUDE_RE.match(line)
        if not m:
            out.append(line)
            continue
        inc = m.group(1)
        if inc.startswith("/") or ".." in Path(inc).parts:
            failures.append(f"FAIL include={inc} (absolute or '..' path not allowed)")
            continue
        path = (shaders_root / inc).resolve()
        if path in stack:
            failures.append(f"FAIL include cycle detected at {inc}")
            continue
        if path in seen:
            continue
        if not path.is_file():
            warnings.append(f"INFO include={inc} missing; skipped")
            continue
        if len(stack) >= MAX_INCLUDE_DEPTH:
            failures.append(f"FAIL include depth > {MAX_INCLUDE_DEPTH} at {inc}")
            continue
        seen.add(path)
        stack.append(path)
        try:
            expanded = expand_includes(
                path.read_text(errors="replace"), shaders_root, stack, seen,
                warnings, failures)
        finally:
            stack.pop()
        out.append(expanded)
    return "\n".join(out)


def classify_member(type_text: str) -> str:
    """Return 'sampler', 'texture' or 'buffer' for a T850Args member type."""
    t = type_text.strip()
    if t.startswith("sampler"):
        return "sampler"
    if t.startswith("texture"):
        return "texture"
    if "constant" in t or "device" in t or "threadgroup" in t or t.endswith("*"):
        return "buffer"
    return "buffer"


def parse_t850args(expanded: str) -> tuple[dict[str, int], list[str]]:
    """Parse ``struct T850Args``; returns kind counts and unparsed lines."""
    counts = {"sampler": 0, "texture": 0, "buffer": 0}
    unparsed: list[str] = []
    m = _T850ARGS_RE.search(expanded)
    if not m:
        return counts, []
    for raw in m.group(1).splitlines():
        line = re.sub(r"//.*$", "", raw).strip()
        if not line or line.startswith("#"):
            continue
        mm = _MEMBER_RE.match(line)
        if not mm:
            unparsed.append(line)
            continue
        counts[classify_member(mm.group("type"))] += 1
    return counts, unparsed


def check_counts(label: str, shader: str, stage: str, counts: dict[str, int],
                 target: str, failures: list[str]) -> None:
    limits = TARGETS[target]
    checks = (("sampler", "samplers", "maxSamplersPerStage"),
              ("texture", "textures", "maxTexturesPerStage"),
              ("buffer", "buffers", "maxBuffersPerStage"))
    for kind, plural, limit_key in checks:
        limit = limits[limit_key]
        if counts[kind] > limit:
            failures.append(
                f"FAIL target={target} shader={shader} {label} stage={stage} "
                f"{plural}={counts[kind]} limit={limit}")


def check_metal_file(path: Path, label: str, shader: str, target: str,
                     shaders_root: Path, verbose: bool,
                     failures: list[str], warnings: list[str],
                     maxima: dict) -> None:
    """Check one resolved .metal file for one target (deduped by caller)."""
    if not path.is_file():
        failures.append(
            f"FAIL target={target} shader={shader} {label} "
            f"stage={stage_of(shader)} metal file missing: {path}")
        return
    seen: set[Path] = set()
    expanded = expand_includes(path.read_text(errors="replace"), shaders_root,
                               [path.resolve()], seen, warnings, failures)
    counts, unparsed = parse_t850args(expanded)
    for line in unparsed:
        warnings.append(f"INFO shader={path.name} unparsed T850Args member: {line}")
    check_counts(label, shader, stage_of(path.name), counts, target, failures)
    for kind in ("sampler", "texture", "buffer"):
        prev = maxima[target][kind]
        if counts[kind] > prev[0]:
            maxima[target][kind] = (counts[kind], path.name)
    if verbose:
        print(f"OK target={target} shader={path.name} stage={stage_of(path.name)} "
              f"samplers={counts['sampler']} textures={counts['texture']} "
              f"buffers={counts['buffer']}")


def check_gbuffer(target: str, failures: list[str]) -> None:
    name, formats = GBUFFER_LAYOUTS[target]
    limits = TARGETS[target]
    total = 0
    for fmt in formats:
        if fmt not in FORMAT_BYTES:
            failures.append(f"FAIL target={target} gbuffer format={fmt} unknown")
            continue
        total += FORMAT_BYTES[fmt]
    if len(formats) > limits["maxColorAttachments"]:
        failures.append(
            f"FAIL target={target} shader=gbuffer layout={name} "
            f"attachments={len(formats)} limit={limits['maxColorAttachments']}")
    if total > limits["maxColorBytesPerPixel"]:
        failures.append(
            f"FAIL target={target} shader=gbuffer layout={name} "
            f"bytesPerPixel={total} limit={limits['maxColorBytesPerPixel']}")
    print(f"PASS target={target} gbuffer layout={name} attachments={len(formats)} "
          f"bytesPerPixel={total} "
          f"limits attachments<={limits['maxColorAttachments']} "
          f"bytesPerPixel<={limits['maxColorBytesPerPixel']}")


def manifest_variants(shaders_root: Path) -> tuple[list[dict], list[dict]]:
    """(graphics, compute) variant dicts from shader_permutations.json."""
    data = json.loads((shaders_root / "shader_permutations.json").read_text())
    graphics, compute = [], []
    for key, entry in sorted(data.get("permutations", {}).items()):
        graphics.append({
            "label": f"variant=manifest key={key} "
                     f"defines={','.join(entry.get('defines', [])) or '-'}",
            "vs": entry.get("vertexShader", ""),
            "fs": entry.get("fragmentShader", ""),
            "defines": entry.get("defines", []),
        })
    for key, entry in sorted(data.get("compute_permutations", {}).items()):
        compute.append({
            "label": f"variant=manifest key={key} "
                     f"defines={','.join(entry.get('defines', [])) or '-'}",
            "cs": entry.get("computeShader", ""),
            "defines": entry.get("defines", []),
        })
    return graphics, compute


def batch_variants(batch_path: Path) -> tuple[list[dict], list[dict]]:
    """(graphics, compute) variant dicts from a reference-msl batch.tsv."""
    graphics, compute = [], []
    for lineno, line in enumerate(batch_path.read_text(errors="replace").splitlines(), 1):
        parts = line.split("\t")
        if len(parts) < 4 or not parts[0]:
            continue
        defines = parts[4:]
        label = f"variant=row {lineno} defines={','.join(defines) or '-'}"
        if parts[0] == "G" and len(parts) >= 4:
            graphics.append({"label": label, "vs": parts[1], "fs": parts[2],
                             "defines": defines, "row": lineno})
        elif parts[0] == "C" and len(parts) >= 4:
            compute.append({"label": label, "cs": parts[1],
                            "defines": defines, "row": lineno})
    return graphics, compute


def index_meta_files(batch_path: Path) -> dict[str, Path]:
    """Map meta lookup keys (perm key / CS stem) to .meta files.

    Layouts seen: ``perms/<key>.meta``, ``base/<stem>.meta`` and
    ``compute/<stem>.<perm>.meta``. First sorted hit wins for a stem.
    """
    parent = batch_path.parent
    index: dict[str, Path] = {}
    for meta in sorted(parent.rglob("*.meta")):
        index.setdefault(meta.stem, meta)
    return index


def parse_meta(meta_path: Path, label: str, shader: str, target: str,
               failures: list[str], maxima: dict) -> None:
    """Check sampler/texture/buffer counts in a translated .meta file."""
    section = None
    counts = {"sampler": 0, "texture": 0, "buffer": 0}
    header_args: int | None = None

    def flush() -> None:
        if section is None:
            return
        check_counts(label + " source=meta", shader, section, counts, target, failures)
        for kind in ("sampler", "texture", "buffer"):
            prev = maxima[target][kind]
            if counts[kind] > prev[0]:
                maxima[target][kind] = (counts[kind], f"{meta_path.name}:{section}")

    for line in meta_path.read_text(errors="replace").splitlines():
        head = re.match(r"\[(\w+)\]\s+entry=\S+\s+setBufferIndex=\d+\s+args=(\d+)", line)
        if head:
            flush()
            section, header_args = head.group(1), int(head.group(2))
            counts = {"sampler": 0, "texture": 0, "buffer": 0}
            continue
        member = re.match(r"\s+id=\d+\s+(\w+)\s+name=\S+", line)
        if member and section is not None:
            kind = member.group(1)
            if kind == "Sampler":
                counts["sampler"] += 1
            elif kind == "Texture":
                counts["texture"] += 1
            elif kind in ("UBO", "RWBuffer", "ROBuffer"):
                counts["buffer"] += 1
    flush()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=None,
                    help="T850 source root (default: derived from this file)")
    ap.add_argument("--batch", default=None,
                    help="reference-msl batch.tsv (default: shader_permutations.json)")
    ap.add_argument("--target", choices=["macos", "ios", "all"], default="all")
    ap.add_argument("--verbose", action="store_true",
                    help="print OK lines for every checked .metal file")
    args = ap.parse_args(argv)

    root = resolve_root(args.root)
    shaders_root = root / "Assets" / "Shaders"
    if not shaders_root.is_dir():
        print(f"FAIL shaders root not found: {shaders_root}")
        return 1
    targets = ["macos", "ios"] if args.target == "all" else [args.target]
    failures: list[str] = []
    warnings: list[str] = []
    maxima = {t: {"sampler": (0, ""), "texture": (0, ""), "buffer": (0, "")}
              for t in targets}

    for target in targets:
        check_gbuffer(target, failures)

    if args.batch:
        batch_path = Path(args.batch)
        if not batch_path.is_file():
            print(f"FAIL batch file not found: {batch_path}")
            return 1
        graphics, compute = batch_variants(batch_path)
        meta_index = index_meta_files(batch_path)
        print(f"INFO variant source: batch {batch_path} "
              f"({len(graphics)} graphics rows, {len(compute)} compute rows)")
    else:
        graphics, compute = manifest_variants(shaders_root)
        meta_index = {}
        print(f"INFO variant source: {shaders_root / 'shader_permutations.json'} "
              f"({len(graphics)} graphics, {len(compute)} compute entries)")

    # Unique (target, resolved path) checks; first variant label wins.
    checked: set[tuple[str, str]] = set()

    def check_unique(target: str, path: Path, label: str, shader: str) -> None:
        key = (target, str(path))
        if key in checked:
            return
        checked.add(key)
        check_metal_file(path, label, shader, target, shaders_root,
                         args.verbose, failures, warnings, maxima)

    # Graphics variants (VS + FS stages), then compute variants.
    for variant in graphics:
        for hlsl in (variant["vs"], variant["fs"]):
            if not hlsl:
                continue
            for target in targets:
                check_unique(target, resolve_metal_path(shaders_root, target, hlsl),
                             variant["label"], hlsl)
    for variant in compute:
        hlsl = variant.get("cs", "")
        if not hlsl:
            continue
        for target in targets:
            check_unique(target, resolve_metal_path(shaders_root, target, hlsl),
                         variant["label"], hlsl)

    # Translated .meta counts (batch mode only). Every .meta under the batch
    # parent is checked once per target against its stage headers; the two
    # CS_PbfParticles rows have no .meta and are skipped gracefully.
    if args.batch:
        meta_checked = 0
        for meta_path in sorted(meta_index.values()):
            meta_checked += 1
            for target in targets:
                parse_meta(meta_path, "variant=batch", meta_path.name, target,
                           failures, maxima)
        print(f"INFO meta files checked={meta_checked} "
              f"(missing CS_PbfParticles metas skipped)")

    # Scan every declared .metal file (including targets/** if present).
    metal_files = sorted(shaders_root.rglob("*.metal"))
    for metal in metal_files:
        rel = metal.relative_to(shaders_root)
        parts = rel.parts
        if len(parts) >= 3 and parts[0] == "targets":
            # Target-specific file: check only against its own target.
            if parts[1] in targets:
                check_unique(parts[1], metal, "variant=scan", metal.name)
            continue
        for target in targets:
            check_unique(target, resolve_metal_path(shaders_root, target, metal.name),
                         "variant=scan", metal.name)

    for warning in warnings:
        print(warning)
    for failure in failures:
        print(failure)
    for target in targets:
        mx = maxima[target]
        print(f"INFO target={target} max samplers={mx['sampler'][0]} ({mx['sampler'][1]}) "
              f"max textures={mx['texture'][0]} ({mx['texture'][1]}) "
              f"max buffers={mx['buffer'][0]} ({mx['buffer'][1]}) "
              f"files_checked={len([c for c in checked if c[0] == target])}")
    if failures:
        print(f"SUMMARY: FAIL ({len(failures)} failures)")
        return 1
    print(f"SUMMARY: PASS (targets={','.join(targets)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
