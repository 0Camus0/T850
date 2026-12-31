#!/usr/bin/env python3
"""HLSL sampler-register <-> native Metal ``smpN`` audit (B1, DESIGN §7.1/§7.2).

Pure Python 3, standard library only. Parses HLSL
``SamplerState NAME : register(sN)`` declarations and ``.Sample*`` sites per
texture in ``Assets/Shaders/*.hlsl``, and native graphics ``.metal``
``args.texM.sample(args.smpK, ...)`` usage (plus the local-alias form
``sampler SS = args.smpK`` / ``texture2d<float> texM = args.texM`` used by
``FS_Quad``, and ``T850_SAMPLE_ENVIRONMENT(tex, smp, ...)``), asserting
``K == N`` for every used pair, where ``N`` is the HLSL sampler register
assigned to that texture (DESIGN §7.1 sample-site table). Shared HLSL
samplers allow several textures to use the same ``K`` (e.g. FS_Mesh
``tex16..tex23, tex25`` -> ``s0``/``s7``).

Convention (B1, all graphics ``.metal``): ``smpN`` means HLSL sampler
register ``sN`` -- not texture slot N. Compute ``.metal`` files keep the
manifest binding index convention and are not checked here.

Rules:
  * every used (texture, sampler) pair must match the HLSL assignment;
  * every declared ``smpK`` binding must be < 16 and member names unique;
  * declared-but-unused samplers are INFO only (e.g. pre-B1 FS_Mesh
    ``smp1``/``smp4`` are declared but never sampled);
  * a native stem with sampler members but no HLSL file is a clear error;
  * shaders with no sample sites (Load-only textures, no samplers) pass.

Exit code is non-zero on any violation; violations name shader, texture
and register. Run now for the pre-B1 baseline (FS_Mesh/FS_Quad/FS_WireMesh/
FS_EditorLine fail), then again after the B1 shader change.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

MAX_SAMPLER_REGISTER = 16

_T850ARGS_RE = re.compile(r"struct\s+T850Args\s*\{(.*?)\n\};", re.S)
_MEMBER_RE = re.compile(
    r"^(?P<type>.*?)\s*\*?\s*(?P<name>\w+)\s*\[\[id\((\d+)\)\]\]\s*;?\s*$"
)
_HLSL_TEX_RE = re.compile(
    r"(?:Texture2D|TextureCube|Texture1D|Texture2DArray|Texture3D)"
    r"(?:\s*<[^>]+>)?\s+(\w+)\s*:\s*register\(t(\d+)\)"
)
_HLSL_SMP_RE = re.compile(r"SamplerState\s+(\w+)\s*:\s*register\(s(\d+)\)")
_HLSL_SMP_IMPLICIT_RE = re.compile(r"SamplerState\s+(\w+)\s*;")
_HLSL_SAMPLE_RE = re.compile(r"(\w+)\.Sample\w*\s*\(\s*(\w+)")
_SMP_ALIAS_RE = re.compile(r"sampler\s+(\w+)\s*=\s*args\.smp(\d+)")
_TEX_ALIAS_RE = re.compile(
    r"texture\w*(?:\s*<[^>]+>)?\s+(\w+)\s*=\s*args\.tex(\d+)")
_DIRECT_SAMPLE_RE = re.compile(r"args\.tex(\d+)\.sample\s*\(\s*args\.smp(\d+)")
_ARGS_ALIAS_SAMPLE_RE = re.compile(
    r"args\.tex(\d+)\.sample\s*\(\s*(?!args\.)(\w+)")
_LOCAL_SAMPLE_RE = re.compile(r"(\w+)\.sample\s*\(\s*(\w+)")
_ENV_MACRO_RE = re.compile(
    r"T850_SAMPLE_ENVIRONMENT\s*\(\s*(\w+)\s*,\s*(\w+)")
_SMP_NAME_RE = re.compile(r"smp(\d+)$")
_TEX_NAME_RE = re.compile(r"tex(\d+)$")


def resolve_root(raw: str | None) -> Path:
    """Resolve the T850 source root (the dir holding ``Assets/Shaders``)."""
    candidates = []
    if raw:
        base = Path(raw).expanduser()
        candidates.append(base)
        candidates.append(base / "T850")
    candidates.append(Path(__file__).resolve().parents[2])
    candidates.append(Path.cwd())
    for cand in candidates:
        if (cand / "Assets" / "Shaders").is_dir():
            return cand
    return candidates[0] if candidates else Path(".")


def parse_native_args(text: str) -> tuple[list[tuple[str, int]], list[str]]:
    """Return (sampler members, texture members) as (name, [[id]]) pairs."""
    samplers: list[tuple[str, int]] = []
    textures: list[tuple[str, int]] = []
    m = _T850ARGS_RE.search(text)
    if not m:
        return samplers, textures
    for raw in m.group(1).splitlines():
        line = re.sub(r"//.*$", "", raw).strip()
        if not line or line.startswith("#"):
            continue
        mm = _MEMBER_RE.match(line)
        if not mm:
            continue
        kind = mm.group("type").strip()
        if kind.startswith("sampler"):
            samplers.append((mm.group("name"), int(mm.group(3))))
        elif kind.startswith("texture"):
            textures.append((mm.group("name"), int(mm.group(3))))
    return samplers, textures


def parse_hlsl(text: str) -> dict[int, set[int]]:
    """Map HLSL texture register t -> set of HLSL sampler registers s.

    First declaration wins for a texture name (FS_Quad re-declares the
    same textures in several pass sections, consistently). Implicit
    ``SamplerState SS;`` is s0 (DESIGN §7.1: FS/FS_Text)."""
    tex_by_name: dict[str, int] = {}
    for name, reg in _HLSL_TEX_RE.findall(text):
        tex_by_name.setdefault(name, int(reg))
    smp_by_name: dict[str, int] = {}
    for name, reg in _HLSL_SMP_RE.findall(text):
        smp_by_name.setdefault(name, int(reg))
    for name in _HLSL_SMP_IMPLICIT_RE.findall(text):
        smp_by_name.setdefault(name, 0)
    expected: dict[int, set[int]] = {}
    for tex_name, smp_name in _HLSL_SAMPLE_RE.findall(text):
        if tex_name not in tex_by_name or smp_name not in smp_by_name:
            continue  # macro parameters / undeclared names
        expected.setdefault(tex_by_name[tex_name], set()).add(smp_by_name[smp_name])
    # FS_Quad samples env/IBL textures through the T850_SAMPLE_ENVIRONMENT
    # macro (expands to texture.SampleLevel(sampler, ...)) instead of a
    # direct .Sample* site.
    for tex_name, smp_name in _ENV_MACRO_RE.findall(text):
        if tex_name not in tex_by_name or smp_name not in smp_by_name:
            continue
        expected.setdefault(tex_by_name[tex_name], set()).add(smp_by_name[smp_name])
    return expected


def unique_alias(mapping: dict[str, set[int]]) -> dict[str, int]:
    """Keep only aliases whose local name maps to one args index."""
    return {name: next(iter(vals)) for name, vals in mapping.items() if len(vals) == 1}


def native_used_pairs(text: str) -> set[tuple[int, int]]:
    """Collect (texture index, sampler index) pairs used in sample sites."""
    smp_alias_raw: dict[str, set[int]] = {}
    for name, idx in _SMP_ALIAS_RE.findall(text):
        smp_alias_raw.setdefault(name, set()).add(int(idx))
    tex_alias_raw: dict[str, set[int]] = {}
    for name, idx in _TEX_ALIAS_RE.findall(text):
        tex_alias_raw.setdefault(name, set()).add(int(idx))
    smp_alias = unique_alias(smp_alias_raw)
    tex_alias = unique_alias(tex_alias_raw)

    def resolve_tex(name: str) -> int | None:
        if name in tex_alias:
            return tex_alias[name]
        m = _TEX_NAME_RE.match(name)
        return int(m.group(1)) if m else None

    def resolve_smp(name: str) -> int | None:
        if name in smp_alias:
            return smp_alias[name]
        m = _SMP_NAME_RE.match(name)
        return int(m.group(1)) if m else None

    pairs: set[tuple[int, int]] = set()
    for tex_idx, smp_idx in _DIRECT_SAMPLE_RE.findall(text):
        pairs.add((int(tex_idx), int(smp_idx)))
    for tex_idx, smp_name in _ARGS_ALIAS_SAMPLE_RE.findall(text):
        if (idx := resolve_smp(smp_name)) is not None:
            pairs.add((int(tex_idx), idx))
    for tex_name, smp_name in _LOCAL_SAMPLE_RE.findall(text):
        if tex_name.startswith("args.") or smp_name.startswith("args."):
            continue
        tex_idx, smp_idx = resolve_tex(tex_name), resolve_smp(smp_name)
        if tex_idx is not None and smp_idx is not None:
            pairs.add((tex_idx, smp_idx))
    for tex_name, smp_name in _ENV_MACRO_RE.findall(text):
        tex_idx, smp_idx = resolve_tex(tex_name), resolve_smp(smp_name)
        if tex_idx is not None and smp_idx is not None:
            pairs.add((tex_idx, smp_idx))
    return pairs


def check_file(metal: Path, hlsl: Path | None, failures: list[str],
               infos: list[str]) -> None:
    text = metal.read_text(errors="replace")
    samplers, _textures = parse_native_args(text)
    stem = metal.stem
    if not samplers:
        infos.append(f"INFO shader={stem}.metal no sampler members; pass")
        return
    if hlsl is None or not hlsl.is_file():
        failures.append(
            f"FAIL shader={stem}.metal HLSL file missing: {stem}.hlsl "
            f"(needed to verify smpN = HLSL sN)")
        return
    expected = parse_hlsl(hlsl.read_text(errors="replace"))

    seen_names: set[str] = set()
    for name, _arg_id in samplers:
        if name in seen_names:
            failures.append(f"FAIL shader={stem}.metal duplicate sampler member {name}")
        seen_names.add(name)
        m = _SMP_NAME_RE.match(name)
        if not m:
            infos.append(f"INFO shader={stem}.metal sampler member {name} is not smpN")
            continue
        if int(m.group(1)) >= MAX_SAMPLER_REGISTER:
            failures.append(
                f"FAIL shader={stem}.metal sampler={name} register={m.group(1)} "
                f"limit={MAX_SAMPLER_REGISTER} (declared binding must be <16)")

    pairs = native_used_pairs(text)
    for tex_idx, smp_idx in sorted(pairs):
        if tex_idx not in expected:
            infos.append(
                f"INFO shader={stem}.metal texture=tex{tex_idx} sampler=smp{smp_idx} "
                f"no HLSL sample site (Load-only or undeclared)")
            continue
        if smp_idx not in expected[tex_idx]:
            failures.append(
                f"FAIL shader={stem}.metal texture=tex{tex_idx} sampler=smp{smp_idx} "
                f"expected HLSL s{sorted(expected[tex_idx])[0]} "
                f"(smpN must equal HLSL sN for this texture)")
    used_smp = {smp_idx for _, smp_idx in pairs}
    for name, _arg_id in samplers:
        m = _SMP_NAME_RE.match(name)
        if m and int(m.group(1)) not in used_smp:
            infos.append(
                f"INFO shader={stem}.metal sampler={name} declared but not used "
                f"in a sample site")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=None,
                    help="T850 source root (default: derived from this file)")
    ap.add_argument("--stem", default=None, help="check only this stem (e.g. FS_Mesh)")
    args = ap.parse_args(argv)

    root = resolve_root(args.root)
    shaders_root = root / "Assets" / "Shaders"
    if not shaders_root.is_dir():
        print(f"FAIL shaders root not found: {shaders_root}")
        return 1

    stems: list[str] = []
    if args.stem:
        stems = [args.stem]
    else:
        stems = sorted(p.stem for p in shaders_root.glob("FS_*.metal")) + \
            sorted(p.stem for p in shaders_root.glob("FS.metal")) + \
            sorted(p.stem for p in shaders_root.glob("VS_*.metal")) + \
            sorted(p.stem for p in shaders_root.glob("VS.metal"))
        stems = sorted(set(stems))

    failures: list[str] = []
    infos: list[str] = []
    checked = 0
    for stem in stems:
        metal = shaders_root / f"{stem}.metal"
        if not metal.is_file():
            continue
        checked += 1
        check_file(metal, shaders_root / f"{stem}.hlsl", failures, infos)
    for info in infos:
        print(info)
    for failure in failures:
        print(failure)
    if failures:
        print(f"SUMMARY: FAIL ({len(failures)} violations, {checked} shaders checked)")
        return 1
    print(f"SUMMARY: PASS ({checked} shaders checked)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
