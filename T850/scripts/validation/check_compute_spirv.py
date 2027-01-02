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

Before translating, a source rule scans every `*.hlsl` and `include/*.inc` for
array loads inside the unselected/always-evaluated side of `?:`, `&&`, `||` and
inside `if`/`while`/`for` conditions. HLSL evaluates both sides of those
operators, so an index that is only in range on the selected side still loads
off the end of a buffer or groupshared/local array (Mali faults on a[-1]). The
rule flags an index that shares identifiers with its guarding condition unless
the index (or a simple local definition it uses) is visibly bounded with
min/max/clamp or a trailing numeric bit mask. This is deliberately a
source-level guard; compile the shader where possible and inspect its SPIR-V
when the check complains.

The manifest-less `CS_*.hlsl` siblings (`CS_Volume*`, `CS_SeparableBlur`) are
checked too, with entry `CS` and no extra defines. Hand-written `.glsl`/`.metal`
twins are not validated here; this checks the canonical HLSL that Vulkan,
WebGPU's SPIR-V flow, D3D and the Metal translator consume.

Tools are located from `--glslang`/`--spirv-val`, then the `GLSLANG`/`SPIRV_VAL`
environment variables, then `PATH`. When either tool is missing the check prints
a `SKIP` line and exits `77` (never `PASS`). The source rule always runs
before the tool lookup; `--conditional-only` stops after it, so it needs no
tools.

Usage:
    python3 T850/scripts/validation/check_compute_spirv.py
    python3 T850/scripts/validation/check_compute_spirv.py --shaders DIR
    python3 T850/scripts/validation/check_compute_spirv.py --conditional-only --shaders DIR
    GLSLANG=/path/glslangValidator SPIRV_VAL=/path/spirv-val \\
        python3 T850/scripts/validation/check_compute_spirv.py

Exit codes:
    0  every checked shader translated and validated
    1  a shader failed glslang/spirv-val, a conditional-index rule failed, or the manifest is invalid
    77 SKIP: glslangValidator or spirv-val is not available
"""

from __future__ import annotations

import argparse
import json
import os
import re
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


# ---------------------------------------------------------------------------
# HLSL conditional-index source rule
# ---------------------------------------------------------------------------
# HLSL evaluates both arms of ?: (and both sides of && / ||). If one arm uses
# a buffer/groupshared/local index that is valid only when the condition holds,
# the load still executes off the end when it does not; Mali faults on the
# resulting a[-1] and resets the queue. The scan is intentionally lexical and
# conservative: it flags an array load in a branch/condition operand when the
# index shares identifiers with the guarding condition and no simple bound
# (min/max/clamp, trailing numeric mask) is visible on the index or a simple
# local definition it refers to. It never reports an array load whose index is
# independent of the condition.

_COND_KEYWORDS = {
    "true", "false", "int", "uint", "float", "bool", "if", "return",
    "min", "max", "abs", "saturate", "clamp", "all", "any",
}


def _strip_hlsl_source(text):
    """Remove comments and preprocessor lines, preserving line numbers."""
    cleaned = []
    in_block = False
    for line in text.splitlines():
        out = ""
        i = 0
        while i < len(line):
            if in_block:
                j = line.find("*/", i)
                if j < 0:
                    i = len(line)
                else:
                    in_block = False
                    i = j + 2
            else:
                j = line.find("/*", i)
                k = line.find("//", i)
                if k >= 0 and (j < 0 or k < j):
                    out += line[i:k]
                    i = len(line)
                elif j >= 0:
                    out += line[i:j]
                    in_block = True
                    i = j + 2
                else:
                    out += line[i:]
                    i = len(line)
        if out.lstrip().startswith("#"):
            out = ""
        cleaned.append(out)
    text = "\n".join(cleaned)
    return re.sub(r"\[\[[^\]]*\]\]", lambda m: " " * len(m.group(0)), text)


def _matching(text, start, opening, closing):
    depth = 0
    for i in range(start, len(text)):
        c = text[i]
        if c == opening:
            depth += 1
        elif c == closing:
            depth -= 1
            if depth == 0:
                return i
    return -1


def _ternary_colon(text, question):
    paren = bracket = brace = nested = 0
    i = question + 1
    while i < len(text):
        c = text[i]
        if c == "(":
            paren += 1
        elif c == ")":
            if paren == 0:
                return -1
            paren -= 1
        elif c == "[":
            bracket += 1
        elif c == "]":
            if bracket == 0:
                return -1
            bracket -= 1
        elif c == "{":
            brace += 1
        elif c == "}":
            if brace == 0:
                return -1
            brace -= 1
        elif paren == 0 and bracket == 0 and brace == 0:
            if c == "?":
                nested += 1
            elif c == ":":
                if nested == 0:
                    return i
                nested -= 1
            elif c == ";":
                return -1
        i += 1
    return -1


def _condition_start(text, question):
    paren = bracket = brace = 0
    i = question - 1
    while i >= 0:
        c = text[i]
        if c == ")":
            paren += 1
        elif c == "(":
            if paren == 0:
                return i + 1
            paren -= 1
        elif c == "]":
            bracket += 1
        elif c == "[":
            if bracket == 0:
                break
            bracket -= 1
        elif c == "}":
            brace += 1
        elif c == "{":
            if brace == 0:
                break
            brace -= 1
        elif paren == 0 and bracket == 0 and brace == 0:
            if c in ";{},\n":
                break
            if c == "=":
                prev = text[i - 1] if i > 0 else ""
                nxt = text[i + 1] if i + 1 < len(text) else ""
                if prev not in "<>!=" and nxt != "=":
                    break
        i -= 1
    return i + 1


def _false_arm_end(text, colon):
    paren = bracket = brace = 0
    i = colon + 1
    while i < len(text):
        c = text[i]
        if c == "(":
            paren += 1
        elif c == ")":
            if paren == 0:
                return i
            paren -= 1
        elif c == "[":
            bracket += 1
        elif c == "]":
            if bracket == 0:
                return i
            bracket -= 1
        elif c == "{":
            brace += 1
        elif c == "}":
            if brace == 0:
                return i
            brace -= 1
        elif paren == 0 and bracket == 0 and brace == 0 and c in ";,":
            return i
        i += 1
    return i


def _remove_array_accesses(expression):
    out = []
    i = 0
    while i < len(expression):
        if expression[i] == "[":
            close = _matching(expression, i, "[", "]")
            if close > i:
                out.append(" ")
                i = close + 1
                continue
        out.append(expression[i])
        i += 1
    return "".join(out)


def _constrained_identifiers(condition):
    text = _remove_array_accesses(condition)
    text = re.sub(r"\b[A-Za-z_]\w*\s*\(", " ", text)
    return {name for name in re.findall(r"\b[A-Za-z_]\w*\b", text)
            if name not in _COND_KEYWORDS}


def _array_accesses(text, start, end):
    out = []
    i = start
    pattern = re.compile(r"([A-Za-z_]\w*(?:\s*\([^()]*\))?)\s*\[")
    while i < end:
        match = pattern.search(text, i, end)
        if not match:
            break
        opening = match.end() - 1
        close = _matching(text, opening, "[", "]")
        if close < 0 or close >= end:
            break
        out.append((match.group(1).strip(), text[opening + 1:close], match.start()))
        i = close + 1
    return out


def _safe_conditional_index(index_expr, constrained):
    if not re.search(r"[A-Za-z_]\w*", index_expr):
        return True
    if re.search(r"\b(?:min|max|clamp)\s*\(", index_expr):
        return True
    if re.search(r"&\s*(?:\d+|0x[0-9a-fA-F]+)u?\)*\s*$", index_expr):
        return True
    identifiers = set(re.findall(r"\b[A-Za-z_]\w*\b", index_expr))
    return not (identifiers & constrained)


def _local_scalar_definitions(text):
    definitions = {}
    pattern = re.compile(
        r"(?m)^[ \t]*(?:const\s+)?(?:unsigned\s+)?(?:u?int|float[234]?|bool)"
        r"\s+([A-Za-z_]\w*)\s*=\s*([^;]+);")
    for match in pattern.finditer(text):
        definitions.setdefault(match.group(1), []).append(" ".join(match.group(2).split()))
    return {name: values[0] for name, values in definitions.items() if len(values) == 1}


def scan_conditional_loads(path):
    """Return [(line, array, index, condition, kind)] for unsafe conditional loads."""
    text = _strip_hlsl_source(path.read_text(encoding="utf-8", errors="ignore"))
    definitions = _local_scalar_definitions(text)
    flags = []
    seen = set()
    condition_spans = []
    ternary_spans = []

    for match in re.finditer(r"\b(if|while|for)\s*\(", text):
        opening = match.end() - 1
        closing = _matching(text, opening, "(", ")")
        if closing < 0:
            continue
        inner = text[opening + 1:closing]
        if match.group(1) == "for":
            depth = 0
            semicolons = []
            for idx, char in enumerate(inner):
                if char == "(":
                    depth += 1
                elif char == ")":
                    depth -= 1
                elif char == ";" and depth == 0:
                    semicolons.append(idx)
            if len(semicolons) >= 2:
                condition_spans.append((opening + 1 + semicolons[0] + 1,
                                        opening + 1 + semicolons[1]))
            elif len(semicolons) == 1:
                condition_spans.append((opening + 1 + semicolons[0] + 1, closing))
        else:
            condition_spans.append((opening + 1, closing))

    for match in re.finditer(r"\?", text):
        question = match.start()
        colon = _ternary_colon(text, question)
        if colon < 0:
            continue
        start = _condition_start(text, question)
        end = _false_arm_end(text, colon)
        ternary_spans.append((start, question, colon, end))
        condition_spans.append((start, question))

    def report(position, name, index_expr, condition, kind):
        expanded = index_expr
        for _ in range(2):
            changed = False

            def expand(token_match):
                nonlocal changed
                token = token_match.group(1)
                if token in definitions:
                    changed = True
                    return "(" + definitions[token] + ")"
                return token

            expanded = re.sub(r"\b([A-Za-z_]\w*)\b", expand, expanded)
            if not changed:
                break
        if _safe_conditional_index(index_expr + " " + expanded,
                                   _constrained_identifiers(condition)):
            return
        line = text[:position].count("\n") + 1
        key = (line, name, index_expr.strip())
        if key not in seen:
            seen.add(key)
            flags.append((line, name, index_expr.strip(), " ".join(condition.split()), kind))

    # Standalone `&&` / `||` expressions outside an if/for/while/ternary condition.
    for operator in re.finditer(r"&&|\|\|", text):
        position = operator.start()
        if any(start <= position < end for start, end in condition_spans):
            continue
        start = position - 1
        paren = bracket = 0
        while start >= 0:
            char = text[start]
            if char == ")":
                paren += 1
            elif char == "(":
                if paren == 0:
                    break
                paren -= 1
            elif char == "]":
                bracket += 1
            elif char == "[":
                if bracket == 0:
                    break
                bracket -= 1
            elif paren == 0 and bracket == 0 and char in ";{}=?,:\n":
                prev = text[start - 1] if start > 0 else ""
                nxt = text[start + 1] if start + 1 < len(text) else ""
                if char != "=" or (prev not in "<>!=" and nxt != "="):
                    break
            start -= 1
        start += 1
        end = operator.end()
        paren = bracket = 0
        while end < len(text):
            char = text[end]
            if char == "(":
                paren += 1
            elif char == ")":
                if paren == 0:
                    break
                paren -= 1
            elif char == "[":
                bracket += 1
            elif char == "]":
                if bracket == 0:
                    break
                bracket -= 1
            elif paren == 0 and bracket == 0 and char in ";{},?:":
                break
            end += 1
        condition = text[start:end]
        for name, index_expr, position in _array_accesses(text, start, end):
            report(position, name, index_expr, condition, "boolean")

    for start, end in condition_spans:
        condition = text[start:end]
        for name, index_expr, position in _array_accesses(text, start, end):
            report(position, name, index_expr, condition, "condition")

    for start, question, colon, end in ternary_spans:
        condition = text[start:question]
        for arm_start, arm_end in ((question + 1, colon), (colon + 1, end)):
            for name, index_expr, position in _array_accesses(text, arm_start, arm_end):
                report(position, name, index_expr, condition, "ternary")

    return sorted(flags)


def scan_shader_conditional_loads(shader_dir):
    """Scan every HLSL shader and shared include; return (file count, problems)."""
    files = sorted(shader_dir.rglob("*.hlsl")) + sorted(shader_dir.rglob("*.inc"))
    problems = []
    for path in files:
        try:
            relative = path.relative_to(shader_dir)
        except ValueError:
            relative = path
        for line, name, index_expr, condition, kind in scan_conditional_loads(path):
            problems.append(
                f"{relative}:{line}: {name}[{index_expr}] is loaded on both sides of "
                f"{kind} condition ({condition[:80]}) without an index bound")
    return len(files), problems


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
    parser.add_argument("--conditional-only", action="store_true",
                        help="run only the HLSL conditional-index source rule (no tools/manifest needed)")
    args = parser.parse_args()

    shader_dir = Path(args.shaders) if args.shaders else default_shaders
    manifest_path = Path(args.manifest) if args.manifest else shader_dir / "compute_kernels.json"
    if not shader_dir.is_dir():
        print(f"FAIL: no shader directory at {shader_dir}")
        return EXIT_FAIL

    file_count, source_problems = scan_shader_conditional_loads(shader_dir)
    if source_problems:
        for problem in source_problems:
            print(f"FAIL {problem}")
        print(f"FAIL: {len(source_problems)} unsafe conditional array load(s)")
        return EXIT_FAIL
    if args.conditional_only:
        print(f"PASS: conditional-index source check ({file_count} shader file(s))")
        return EXIT_PASS
    if args.verbose:
        print(f"ok   conditional-index source rule ({file_count} shader file(s))")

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
