#!/usr/bin/env python3
"""Validate the SPIR-V of the compute kernels with the engine's glslang settings.

The engine compiles HLSL compute kernels through glslang *without* optimisation
(`VulkanCompute.cpp`, `WebGPUShaderCompiler.cpp`). glslangValidator's default
post-processing hides some invalid SPIR-V (a buffer passed as an HLSL function
parameter passed the CLI without `-Od` but lost the Vulkan device when the
engine compiled it), so this check uses `-Od` and validates the result with
`spirv-val --target-env vulkan1.0`.

For every `CS_*.hlsl` in `Assets/Shaders`:

  1. read the entry point and permutations from `compute_kernels.json`;
  2. get the permutation defines from `shader_permutations.json`
     (`compute_permutations`), plus the engine's runtime permutation defines
     used by `FluidSimulation.cpp` (`SEED_DIVERGENT` for the divergent
     `CS_FluidSeed3D` variant);
  3. translate with
     `glslangValidator -D -V -S comp -e <entry> --auto-map-bindings
      --auto-map-locations -Od --target-env vulkan1.0`
     and the engine's built-in compute defines `T850_SPIRV=1` and
     `T850_VULKAN=1`;
  4. run `spirv-val --target-env vulkan1.0` on the generated SPIR-V.

The manifest-less `CS_*.hlsl` siblings (`CS_Volume*`, `CS_SeparableBlur`) are
checked too, with entry `CS` and no extra defines. Hand-written `.glsl`/`.metal`
twins are not validated here; this checks the canonical HLSL that Vulkan,
WebGPU's SPIR-V flow, D3D and the Metal translator consume.

Tools are located from `--glslang`/`--spirv-val`, then the `GLSLANG`/`SPIRV_VAL`
environment variables, then `PATH`. When either tool is missing the check prints
a `SKIP` line and exits `77` (never `PASS`).

Usage:
    python3 T850/scripts/validation/check_compute_spirv.py
    python3 T850/scripts/validation/check_compute_spirv.py --shaders DIR
    GLSLANG=/path/glslangValidator SPIRV_VAL=/path/spirv-val \\
        python3 T850/scripts/validation/check_compute_spirv.py

Exit codes:
    0  every checked shader translated and validated
    1  a shader failed glslang or spirv-val, or the manifest is invalid
    77 SKIP: glslangValidator or spirv-val is not available
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_SKIP = 77

ENGINE_COMPUTE_DEFINES = ("T850_SPIRV=1", "T850_VULKAN=1")

# Permutation defines produced by engine code rather than shader_permutations.json.
# Keep in sync with FluidSimulation.cpp (CS_FluidSeed3D divergent).
RUNTIME_PERMUTATION_DEFINES = {
    ("CS_FluidSeed3D.hlsl", "divergent"): ("SEED_DIVERGENT",),
}


class ShaderError(Exception):
    pass


def normalize_defines(defines):
    """Turn manifest define strings into glslang -D arguments."""
    result = []
    for define in defines or []:
        text = str(define).strip()
        if not text:
            continue
        # shader_permutations.json uses '#define NAME VALUE' spellings such as
        # "COMPUTE_READ_INPUT 1"; glslang's -D option expects NAME=VALUE.
        if "=" not in text:
            parts = text.split()
            if len(parts) == 2:
                text = f"{parts[0]}={parts[1]}"
            elif len(parts) > 2:
                text = f"{parts[0]}={' '.join(parts[1:])}"
        result.append(text)
    return result


def load_manifest_defines(shader_dir):
    """Return {(source, permutation): [define, ...]} from shader_permutations.json."""
    path = shader_dir / "shader_permutations.json"
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ShaderError(f"cannot parse {path}: {error}") from error
    table = {}
    for entry in data.get("compute_permutations", {}).values():
        source = entry.get("computeShader")
        permutation = entry.get("permutation", "base")
        if source:
            table[(source, permutation)] = normalize_defines(entry.get("defines", []))
    return table


def load_kernels(shader_dir, manifest_path):
    if not manifest_path.is_file():
        raise ShaderError(f"compute kernel manifest not found: {manifest_path}")
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ShaderError(f"cannot parse {manifest_path}: {error}") from error
    kernels = manifest.get("kernels")
    if not isinstance(kernels, list) or not kernels:
        raise ShaderError(f"{manifest_path} has no kernels")
    by_source = {}
    for kernel in kernels:
        source = kernel.get("source")
        entry = kernel.get("entry")
        if not source or not entry:
            raise ShaderError(f"{manifest_path} has a kernel without source/entry")
        if source in by_source:
            raise ShaderError(f"{manifest_path} lists {source} twice")
        by_source[source] = kernel
    return by_source


def build_variants(shader_dir, kernel_by_source, permutation_defines):
    """Return [(label, source_path, entry, tuple(define_args)), ...] in deterministic order."""
    files = sorted(shader_dir.glob("CS_*.hlsl"), key=lambda path: path.name)
    if not files:
        raise ShaderError(f"no CS_*.hlsl files under {shader_dir}")
    file_names = {path.name for path in files}
    for source in kernel_by_source:
        if source not in file_names:
            raise ShaderError(f"compute_kernels.json lists missing shader {source}")

    variants = []
    seen_file_variants = set()
    for path in files:
        kernel = kernel_by_source.get(path.name)
        if kernel is None:
            entry = "CS"
            permutations = ["base"]
        else:
            entry = kernel["entry"]
            permutations = kernel.get("permutations") or ["base"]

        base_defines = tuple(permutation_defines.get((path.name, "base"), []))
        entries = [("base", base_defines)]
        for permutation in permutations:
            if permutation == "base":
                continue
            if (path.name, permutation) in permutation_defines:
                defines = tuple(permutation_defines[(path.name, permutation)])
            else:
                defines = tuple(normalize_defines(RUNTIME_PERMUTATION_DEFINES.get((path.name, permutation), [])))
            entries.append((permutation, defines))

        for permutation, defines in entries:
            key = (path.name, entry, defines)
            if key in seen_file_variants:
                continue
            seen_file_variants.add(key)
            label = path.name if permutation == "base" else f"{path.name}#{permutation}"
            variants.append((label, path, entry, tuple(ENGINE_COMPUTE_DEFINES) + tuple(defines)))
    return variants


def resolve_tool(explicit, env_name, default_name):
    """Return the executable path, or None when missing."""
    candidate = explicit or os.environ.get(env_name) or default_name
    if os.sep in candidate or (os.altsep and os.altsep in candidate) or Path(candidate).is_file():
        path = Path(candidate)
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
        return None
    return shutil.which(candidate)


def to_text(value):
    """Decode bytes safely; subprocess TimeoutExpired can expose bytes even with text=True."""
    if isinstance(value, (bytes, bytearray)):
        return bytes(value).decode("utf-8", errors="replace")
    return value or ""


def run_tool(command, timeout):
    try:
        return subprocess.run(
            command, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout
        )
    except subprocess.TimeoutExpired as error:
        output = to_text(error.stdout) + to_text(error.stderr)
        return subprocess.CompletedProcess(command, 124, output, f"timed out after {timeout} s\n")


def describe_failure(result):
    text = (to_text(result.stdout) + to_text(result.stderr)).strip()
    if not text:
        return f"exit {result.returncode}"
    return f"exit {result.returncode}\n{text}"


def validate_shader(glslang, spirv_val, variant, spv_path):
    label, source_path, entry, defines = variant
    cmd = [
        glslang,
        "-D",
        "-V",
        "-S",
        "comp",
        "-e",
        entry,
        "--auto-map-bindings",
        "--auto-map-locations",
        "-Od",
        "--target-env",
        "vulkan1.0",
    ]
    cmd += [f"-D{define}" for define in defines]
    cmd += ["-o", str(spv_path), str(source_path)]
    translated = run_tool(cmd, timeout=120)
    if translated.returncode != 0:
        return f"{label}: glslangValidator failed ({describe_failure(translated)})"
    if not spv_path.is_file() or spv_path.stat().st_size == 0:
        return f"{label}: glslangValidator produced no SPIR-V"
    validated = run_tool([spirv_val, "--target-env", "vulkan1.0", str(spv_path)], timeout=120)
    if validated.returncode != 0:
        return f"{label}: spirv-val failed ({describe_failure(validated)})"
    return None


def main():
    default_shaders = Path(__file__).resolve().parents[2] / "Assets" / "Shaders"
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--shaders", default=None, help="Assets/Shaders directory (default: T850/Assets/Shaders)")
    parser.add_argument("--manifest", default=None, help="compute_kernels.json (default: <shaders>/compute_kernels.json)")
    parser.add_argument("--glslang", default=None, help="glslangValidator path (default: $GLSLANG or PATH)")
    parser.add_argument("--spirv-val", default=None, help="spirv-val path (default: $SPIRV_VAL or PATH)")
    parser.add_argument("--verbose", action="store_true", help="print one line per validated shader")
    args = parser.parse_args()

    shader_dir = Path(args.shaders) if args.shaders else default_shaders
    manifest_path = Path(args.manifest) if args.manifest else shader_dir / "compute_kernels.json"
    if not shader_dir.is_dir():
        print(f"FAIL: no shader directory at {shader_dir}")
        return EXIT_FAIL

    glslang = resolve_tool(args.glslang, "GLSLANG", "glslangValidator")
    spirv_val = resolve_tool(args.spirv_val, "SPIRV_VAL", "spirv-val")
    if not glslang or not spirv_val:
        missing = []
        if not glslang:
            missing.append("glslangValidator (set GLSLANG or --glslang, or add it to PATH)")
        if not spirv_val:
            missing.append("spirv-val (set SPIRV_VAL or --spirv-val, or add it to PATH)")
        print("SKIP compute SPIR-V validation: missing " + "; ".join(missing))
        return EXIT_SKIP

    try:
        kernel_by_source = load_kernels(shader_dir, manifest_path)
        permutation_defines = load_manifest_defines(shader_dir)
        variants = build_variants(shader_dir, kernel_by_source, permutation_defines)
    except ShaderError as error:
        print(f"FAIL: {error}")
        return EXIT_FAIL

    failures = []
    with tempfile.TemporaryDirectory(prefix="t850-check-compute-spirv-") as tmp:
        tmp_path = Path(tmp)
        for index, variant in enumerate(variants):
            label, _source, _entry, _defines = variant
            spv_path = tmp_path / f"{index:03d}-{label.replace('#', '-')}.spv"
            problem = validate_shader(glslang, spirv_val, variant, spv_path)
            if problem:
                failures.append(problem)
                print(f"FAIL {problem}")
            elif args.verbose:
                print(f"ok   {label}")

    shader_count = len({variant[1].name for variant in variants})
    if failures:
        print(f"FAIL: {len(failures)} of {len(variants)} compute shader variant(s) invalid")
        return EXIT_FAIL
    print(
        f"PASS: {shader_count} compute shader(s), {len(variants)} variant(s) translated with "
        f"-Od and validated by spirv-val (vulkan1.0)"
    )
    return EXIT_PASS


if __name__ == "__main__":
    sys.exit(main())
