#!/usr/bin/env python3
"""Per-stage Metal argument-buffer limit check.

Pure Python 3, standard library only, no network. Runnable from any cwd:
the source root is derived from this file's location (``<root>/scripts/
validation/`` -> ``<root>``) and can be overridden with ``--root``.

Target limits, GBuffer layouts and target-specific shader stems are read
from ``Framework/src/utils/RuntimeProfile.cpp`` at run time -- this script
keeps no independent copy of them, so editing a limit, a GBuffer format
or a ``targetShaders`` set there changes the check. If the file cannot be
parsed (missing file, missing ``AppleTargetLimits`` / target row /
``gbuffer`` layout, a non-literal limit, ...), the check fails clearly
instead of falling back to a remembered table. ``--runtime-profile``
points at an alternative copy of that file (used to prove the drift
behaviour against a temporarily edited copy).

Resolution: a stem listed in a target's ``targetShaders`` resolves to
``Assets/Shaders/targets/<target>/<stem>.metal``; every other stem
resolves to the shared top-level ``Assets/Shaders/<stem>.metal``. A
missing target file is a failure -- there is no silent fallback to a
shared or other-target file. Every declared
``Assets/Shaders/**/*.metal`` file is also scanned (target subdirs
included), and target files are checked only against their own target.

Variant source: with ``--batch`` the TSV rows are the variant list and
translated ``.meta`` files next to it are checked too; without ``--batch``
the tracked ``Assets/Shaders/shader_permutations.json`` is used so a clean
checkout (no ignored ``build/metal-port/``) works.

``T850Args`` member kinds are parsed per stage from the resolved, include
expanded ``.metal`` source: ``sampler`` members, ``texture*`` members and
buffer/UBO members (``constant ...*``, ``device ...*`` / ``const device
...*`` pointers). Quoted ``#include "include/..."`` directives are expanded
relative to ``Assets/Shaders`` recursively, include-once, with cycle
detection; a missing include file, an absolute / ``..`` path, a cycle and
excessive nesting are failures.

GBuffer layouts come from the parsed ``RuntimeProfile.cpp`` (a target's
own ``gbuffer`` layout, or the default layout when the target has none).
Their colour-format byte totals are validated against the parsed
``maxColorAttachments`` / ``maxColorBytesPerPixel`` limits.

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

# Bytes per pixel per colour format.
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

_LIMIT_KEYS = ("maxColorAttachments", "maxColorBytesPerPixel",
               "maxSamplersPerStage", "maxTexturesPerStage",
               "maxBuffersPerStage")


class RuntimeProfileParseError(ValueError):
    """Raised when RuntimeProfile.cpp cannot be parsed into the values used."""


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


# ── RuntimeProfile.cpp parsing ────────────────────────────────────────────

def _strip_cpp_comments(text: str) -> str:
    """Remove // and /* */ comments, preserving string literals."""
    out: list[str] = []
    i, n = 0, len(text)
    in_str = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
        elif c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i = min(i + 2, n)
            out.append(" ")
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _split_top_level(text: str) -> list[str]:
    """Split on commas at brace/paren/bracket depth 0, outside strings."""
    parts: list[str] = []
    depth = 0
    in_str = False
    start = 0
    i = 0
    while i < len(text):
        c = text[i]
        if in_str:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        elif c in "{[(":
            depth += 1
        elif c in "}])":
            depth -= 1
        elif c == "," and depth == 0:
            parts.append(text[start:i])
            start = i + 1
        i += 1
    parts.append(text[start:])
    return [p.strip() for p in parts if p.strip()]


def _extract_brace_block(text: str, open_idx: int) -> tuple[str, int]:
    """Return (inner text, index of matching '}') for the '{' at open_idx."""
    if open_idx < 0 or open_idx >= len(text) or text[open_idx] != "{":
        raise RuntimeProfileParseError(f"expected '{{' at offset {open_idx}")
    depth = 0
    in_str = False
    i = open_idx
    while i < len(text):
        c = text[i]
        if in_str:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return text[open_idx + 1:i], i
        i += 1
    raise RuntimeProfileParseError("unbalanced '{' in RuntimeProfile.cpp")


def _string_literal(field: str) -> str | None:
    m = re.fullmatch(r'"([^"\\]*)"', field.strip())
    return m.group(1) if m else None


def _unwrap_braces(field: str) -> str:
    s = field.strip()
    if s.startswith("{") and s.endswith("}"):
        return s[1:-1].strip()
    raise RuntimeProfileParseError(f"expected braced list, got: {s[:80]!r}")


def _parse_string_list(field: str, what: str) -> list[str]:
    """Parse ``{}`` or ``{"A", "B"}`` (also brace initialisers after a type)."""
    s = field.strip()
    if s == "{}" or s == "":
        return []
    if "{" not in s:
        raise RuntimeProfileParseError(f"{what}: expected a braced list, got {s[:80]!r}")
    inner = _unwrap_braces(s[s.index("{"):])
    if not inner:
        return []
    values = []
    for part in _split_top_level(inner):
        lit = _string_literal(part)
        if lit is None:
            raise RuntimeProfileParseError(f"{what}: expected a string literal, got {part[:80]!r}")
        values.append(lit)
    return values


def _parse_layout_entry(entry: str) -> tuple[str, list[str]]:
    """Parse one ``{"name", {"FMT", ...}}`` render-target layout entry."""
    inner = _unwrap_braces(entry)
    fields = _split_top_level(inner)
    if len(fields) != 2:
        raise RuntimeProfileParseError(
            f"layout entry needs name + formats, got {len(fields)} fields: {entry[:80]!r}")
    name = _string_literal(fields[0])
    if name is None:
        raise RuntimeProfileParseError(f"layout name is not a string literal: {fields[0][:80]!r}")
    formats = _parse_string_list(fields[1], f"layout {name} formats")
    if not formats:
        raise RuntimeProfileParseError(f"layout {name} has no colour formats")
    return name, formats


def _parse_layouts_table(text: str, what: str) -> dict[str, list[str]]:
    """Parse a ``= { {"name", {...}}, ... };`` vector-of-layouts initialiser."""
    m = re.search(re.escape(what) + r"\s*=\s*\{", text)
    if not m:
        raise RuntimeProfileParseError(f"could not find {what} initialiser")
    inner, _ = _extract_brace_block(text, m.end() - 1)
    if not inner.strip():
        raise RuntimeProfileParseError(f"{what} initialiser is empty")
    layouts: dict[str, list[str]] = {}
    for entry in _split_top_level(inner):
        name, formats = _parse_layout_entry(entry)
        layouts[name.lower()] = formats
    return layouts


def _target_layout(field: str, default_layouts: dict[str, list[str]],
                   target: str) -> tuple[str, list[str]]:
    """A target's own gbuffer layout, else the default gbuffer layout."""
    s = field.strip()
    if s in ("{}", ""):
        if "gbuffer" not in default_layouts:
            raise RuntimeProfileParseError(
                f"target {target} has no layouts and the default table has no 'gbuffer'")
        return "gbuffer", list(default_layouts["gbuffer"])
    inner = _unwrap_braces(s[s.index("{"):])
    if not inner:
        return "gbuffer", list(default_layouts.get("gbuffer") or _missing("gbuffer", target))
    for entry in _split_top_level(inner):
        name, formats = _parse_layout_entry(entry)
        if name.lower() == "gbuffer":
            return name, list(formats)
    raise RuntimeProfileParseError(f"target {target} layouts have no 'gbuffer' entry")


def _missing(name: str, target: str) -> list[str]:
    raise RuntimeProfileParseError(f"no '{name}' layout available for target {target}")


def parse_runtime_profile(path: Path):
    """Parse limits, GBuffer layouts and targetShaders from RuntimeProfile.cpp.

    Returns ``(targets, gbuffer_layouts, target_shaders)`` where targets maps
    ``macos``/``ios`` to the five limit keys, gbuffer_layouts maps each to
    ``(layout name, colour formats)``, and target_shaders maps each to a set
    of target-specific stems. Raises RuntimeProfileParseError with a clear
    message when any required piece cannot be found.
    """
    if not path.is_file():
        raise RuntimeProfileParseError(f"RuntimeProfile.cpp not found: {path}")
    text = _strip_cpp_comments(path.read_text(errors="replace"))

    # AppleTargetLimits: constant limits + the per-call bytes-per-pixel.
    m = re.search(r"\bProfileGpuLimits\s+AppleTargetLimits\s*\(([^)]*)\)\s*\{", text)
    if not m:
        raise RuntimeProfileParseError("AppleTargetLimits(...) function not found")
    body, _ = _extract_brace_block(text, m.end() - 1)
    assigned: dict[str, str] = {}
    for name, expr in re.findall(r"\blimits\.(\w+)\s*=\s*([^;]+);", body):
        assigned[name] = expr.strip()
    for key in _LIMIT_KEYS:
        if key not in assigned:
            raise RuntimeProfileParseError(
                f"AppleTargetLimits does not set {key}")
    fixed: dict[str, int] = {}
    bytes_expr = assigned["maxColorBytesPerPixel"]
    if re.fullmatch(r"\d+", bytes_expr):
        fixed["maxColorBytesPerPixel"] = int(bytes_expr)
        bytes_is_param = False
    elif re.fullmatch(r"[A-Za-z_]\w*", bytes_expr):
        bytes_is_param = True
    else:
        raise RuntimeProfileParseError(
            f"AppleTargetLimits maxColorBytesPerPixel is not a literal/parameter: {bytes_expr!r}")
    for key in _LIMIT_KEYS:
        if key == "maxColorBytesPerPixel":
            continue
        if not re.fullmatch(r"\d+", assigned[key]):
            raise RuntimeProfileParseError(
                f"AppleTargetLimits {key} is not an integer literal: {assigned[key]!r}")
        fixed[key] = int(assigned[key])
        if fixed[key] <= 0:
            raise RuntimeProfileParseError(f"AppleTargetLimits {key} must be > 0")

    default_layouts = _parse_layouts_table(
        text, "static const std::vector<ProfileRenderTargetLayoutDesc> layouts")
    if "gbuffer" not in default_layouts:
        raise RuntimeProfileParseError("default render-target layouts have no 'gbuffer'")

    # GetProfileTargets rows.
    m = re.search(
        r"static const std::vector<ProfileTargetDesc> targets\s*=\s*\{", text)
    if not m:
        raise RuntimeProfileParseError("GetProfileTargets target table not found")
    table, _ = _extract_brace_block(text, m.end() - 1)

    targets: dict[str, dict] = {}
    gbuffer_layouts: dict[str, tuple[str, list[str]]] = {}
    target_shaders: dict[str, set[str]] = {}
    for entry in _split_top_level(table):
        fields = _split_top_level(_unwrap_braces(entry))
        if len(fields) < 2:
            raise RuntimeProfileParseError(
                f"target row has {len(fields)} fields, expected at least 2: {entry[:100]!r}")
        target_id = _string_literal(fields[1])
        if target_id not in ("macos", "ios"):
            continue  # PC/Android rows use the 5-field form with defaults
        if len(fields) < 11:
            raise RuntimeProfileParseError(
                f"target {target_id} row has {len(fields)} fields, expected 11: {entry[:100]!r}")
        if target_id in targets:
            raise RuntimeProfileParseError(f"duplicate target row for {target_id}")
        limit_call = re.search(r"AppleTargetLimits\s*\(\s*(\d+)\s*\)", fields[10])
        if not limit_call:
            raise RuntimeProfileParseError(
                f"target {target_id} requiredLimits is not AppleTargetLimits(<int>): "
                f"{fields[10][:80]!r}")
        limits = dict(fixed)
        limits["maxColorBytesPerPixel"] = (
            int(limit_call.group(1)) if bytes_is_param else fixed["maxColorBytesPerPixel"])
        if limits["maxColorBytesPerPixel"] <= 0:
            raise RuntimeProfileParseError(
                f"target {target_id} maxColorBytesPerPixel must be > 0")
        targets[target_id] = limits
        gbuffer_layouts[target_id] = _target_layout(
            fields[5], default_layouts, target_id)
        target_shaders[target_id] = set(
            _parse_string_list(fields[7], f"target {target_id} targetShaders"))
    missing = [t for t in ("macos", "ios") if t not in targets]
    if missing:
        raise RuntimeProfileParseError(
            f"target row(s) missing from GetProfileTargets: {', '.join(missing)}")
    return targets, gbuffer_layouts, target_shaders


def resolve_metal_path(shaders_root: Path, target: str, hlsl_filename: str,
                       target_shaders: dict[str, set[str]]) -> Path:
    """Target file when the stem is in targetShaders, else top-level."""
    stem = stem_of(hlsl_filename)
    if stem in target_shaders.get(target, set()):
        return shaders_root / "targets" / target / f"{stem}.metal"
    return shaders_root / f"{stem}.metal"


def expand_includes(text: str, shaders_root: Path, stack: list[Path],
                    seen: set[Path], warnings: list[str], failures: list[str]) -> str:
    """Expand quoted ``#include`` directives relative to ``shaders_root``.

    Include-once (``seen`` is shared across the whole expansion), cycle
    detection via ``stack``. Missing include files, absolute / ``..``
    paths, cycles and excessive depth are failures.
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
            failures.append(f"FAIL include={inc} missing: {path}")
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
                 target: str, targets: dict, failures: list[str]) -> None:
    limits = targets[target]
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
                     shaders_root: Path, targets: dict, verbose: bool,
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
    check_counts(label, shader, stage_of(path.name), counts, target, targets, failures)
    for kind in ("sampler", "texture", "buffer"):
        prev = maxima[target][kind]
        if counts[kind] > prev[0]:
            maxima[target][kind] = (counts[kind], path.name)
    if verbose:
        print(f"OK target={target} shader={path.name} stage={stage_of(path.name)} "
              f"samplers={counts['sampler']} textures={counts['texture']} "
              f"buffers={counts['buffer']}")


def check_gbuffer(target: str, gbuffer_layouts: dict, targets: dict,
                  failures: list[str]) -> None:
    name, formats = gbuffer_layouts[target]
    limits = targets[target]
    before = len(failures)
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
    if len(failures) == before:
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
               targets: dict, failures: list[str], maxima: dict) -> None:
    """Check sampler/texture/buffer counts in a translated .meta file."""
    section = None
    counts = {"sampler": 0, "texture": 0, "buffer": 0}
    header_args: int | None = None

    def flush() -> None:
        if section is None:
            return
        check_counts(label + " source=meta", shader, section, counts, target, targets, failures)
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
    ap.add_argument("--runtime-profile", default=None,
                    help="RuntimeProfile.cpp to read limits/layouts/targetShaders from "
                         "(default: <root>/Framework/src/utils/RuntimeProfile.cpp)")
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
    profile_path = (Path(args.runtime_profile).expanduser()
                    if args.runtime_profile
                    else root / "Framework" / "src" / "utils" / "RuntimeProfile.cpp")
    try:
        targets_all, gbuffer_layouts, target_shaders = parse_runtime_profile(profile_path)
    except RuntimeProfileParseError as exc:
        print(f"FAIL could not parse RuntimeProfile.cpp from {profile_path}: {exc}")
        return 1
    targets_wanted = ["macos", "ios"] if args.target == "all" else [args.target]
    targets = {t: targets_all[t] for t in targets_wanted}
    print(f"INFO limits source: {profile_path} "
          f"(targetShaders={{{', '.join(sorted(set().union(*target_shaders.values())) or [])}}})")
    failures: list[str] = []
    warnings: list[str] = []
    maxima = {t: {"sampler": (0, ""), "texture": (0, ""), "buffer": (0, "")}
              for t in targets}

    for target in targets_wanted:
        check_gbuffer(target, gbuffer_layouts, targets, failures)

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
        manifest_path = shaders_root / "shader_permutations.json"
        if not manifest_path.is_file():
            print(f"FAIL shader_permutations.json not found: {manifest_path}")
            return 1
        graphics, compute = manifest_variants(shaders_root)
        meta_index = {}
        print(f"INFO variant source: {manifest_path} "
              f"({len(graphics)} graphics, {len(compute)} compute entries)")

    # Unique (target, resolved path) checks; first variant label wins.
    checked: set[tuple[str, str]] = set()

    def check_unique(target: str, path: Path, label: str, shader: str) -> None:
        key = (target, str(path))
        if key in checked:
            return
        checked.add(key)
        check_metal_file(path, label, shader, target, shaders_root, targets,
                         args.verbose, failures, warnings, maxima)

    # Graphics variants (VS + FS stages), then compute variants. Target
    # stems resolve to their target file (missing = FAIL, no fallback);
    # other stems resolve to the shared top-level file.
    for variant in graphics:
        for hlsl in (variant["vs"], variant["fs"]):
            if not hlsl:
                continue
            for target in targets_wanted:
                check_unique(
                    target,
                    resolve_metal_path(shaders_root, target, hlsl, target_shaders),
                    variant["label"], hlsl)
    for variant in compute:
        hlsl = variant.get("cs", "")
        if not hlsl:
            continue
        for target in targets_wanted:
            check_unique(
                target,
                resolve_metal_path(shaders_root, target, hlsl, target_shaders),
                variant["label"], hlsl)

    # Translated .meta counts (batch mode only). Every .meta under the batch
    # parent is checked once per target against its stage headers; the two
    # CS_PbfParticles rows have no .meta and are skipped gracefully.
    if args.batch:
        meta_checked = 0
        for meta_path in sorted(meta_index.values()):
            meta_checked += 1
            for target in targets_wanted:
                parse_meta(meta_path, "variant=batch", meta_path.name, target,
                           targets, failures, maxima)
        print(f"INFO meta files checked={meta_checked} "
              f"(missing CS_PbfParticles metas skipped)")

    # Scan every declared .metal file (including targets/**).
    metal_files = sorted(shaders_root.rglob("*.metal"))
    for metal in metal_files:
        rel = metal.relative_to(shaders_root)
        parts = rel.parts
        if len(parts) >= 3 and parts[0] == "targets":
            # Target-specific file: check only against its own target.
            if parts[1] not in targets_all:
                failures.append(
                    f"FAIL shader={metal.name} unknown target dir: {rel.parent}")
            elif parts[1] in targets_wanted:
                check_unique(parts[1], metal, "variant=scan", metal.name)
            continue
        for target in targets_wanted:
            check_unique(
                target,
                resolve_metal_path(shaders_root, target, metal.name, target_shaders),
                "variant=scan", metal.name)

    for warning in warnings:
        print(warning)
    for failure in failures:
        print(failure)
    for target in targets_wanted:
        mx = maxima[target]
        print(f"INFO target={target} max samplers={mx['sampler'][0]} ({mx['sampler'][1]}) "
              f"max textures={mx['texture'][0]} ({mx['texture'][1]}) "
              f"max buffers={mx['buffer'][0]} ({mx['buffer'][1]}) "
              f"files_checked={len([c for c in checked if c[0] == target])}")
    if failures:
        print(f"SUMMARY: FAIL ({len(failures)} failures)")
        return 1
    print(f"SUMMARY: PASS (targets={','.join(targets_wanted)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
