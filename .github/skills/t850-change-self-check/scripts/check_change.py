#!/usr/bin/env python3
"""Pre-commit checks for a T850 change (skill: .github/skills/t850-change-self-check).

Checks the commits since the merge base with --base, plus staged, unstaged and untracked files.
Read-only: it never builds, runs DayScene or changes the repository.

  python3 .github/skills/t850-change-self-check/scripts/check_change.py [--base origin/master]
          [--desktop-only <path> ...] [--skip-validators]

Exit status: 0 when no check fails (warnings allowed), 1 when a check fails, 2 on a usage error.
"""
import argparse
import json
import os
import posixpath
import py_compile
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PROTECTED = [
    (re.compile(r"^T850/config\.json$"), "machine-local runtime config"),
    (re.compile(r"^T850/Librerias/vcpkg$"), "vcpkg submodule pointer (Dawn and every package are pinned to it)"),
    (re.compile(r"^T850/Assets/\.t850-cloud-assets\.json$"), "local asset-download cache"),
    (re.compile(r"^T850/bin/"), "build output and the shared runtime asset links"),
    (re.compile(r"(^|/)dumps_[^/]*/"), "frame dumps"),
    (re.compile(r"(^|/)VisualBaselines/"), "generated visual baselines"),
]
SCRATCH = re.compile(r"\.(orig|rej|bak)$|(^|/)_probe|(^|/)__parity/|(^|/)dumps_")
KERNEL = re.compile(r"^T850/Assets/Shaders/CS_[^/]+\.hlsl$")
# Compute kernels plus the hand-written graphics twins: check_gl_twins.py also
# guards FS_Quad/FS_Mesh/VS_Quad/VS_Mesh/FS_WireMesh #if names in .wgsl/.glsl.
TWIN_INPUTS = re.compile(
    r"^T850/Assets/Shaders/(CS_[^/]+\.(hlsl|glsl)|compute_kernels\.json"
    r"|(FS_Quad|FS_Mesh|VS_Quad|VS_Mesh|FS_WireMesh)\.(hlsl|wgsl|glsl))$")
FLUID_INPUTS = re.compile(r"^T850/(Assets/Shaders/(CS_(Fluid|Particle|Pbf)[^/]*\.hlsl|compute_kernels\.json)"
                          r"|Framework/src/utils/ComputeKernelRegistry\.cpp)$")
REFERENCES = re.compile(r"^T850/scripts/validation/backyard8_references\.json$")
# Hashed by SetupDawn.ps1 ($recipeFiles); Windows x64/ARM64 builds fail its check until setup reruns.
DAWN_RECIPE = re.compile(r"^T850/(cmake/(vcpkg-overlays|dawn-package)/|scripts/SetupDawn\.ps1$"
                         r"|Framework/(include|src)/(video/webgpu/WebGPUShaderCompiler|utils/ShaderPreprocessor)\.(h|cpp)$"
                         r"|Librerias/simplecpp/simplecpp\.(h|cpp)$)")
NOT_PORTABLE = [
    (re.compile(r"\b(isfinite|isnan|isinf)\s*\("),
     "WebGPU's Tint aborts on OpIsNan/OpIsInf; test the exponent bits: (asuint(x) & 0x7F800000u) != 0x7F800000u"),
    (re.compile(r"\.(Sample|SampleBias|SampleCmp)\s*\("),
     "implicit-derivative sampling is not valid in a compute shader; use SampleLevel or SampleCmpLevelZero"),
    (re.compile(r"\bdd[xy](_coarse|_fine)?\s*\("), "derivatives are not available in a compute shader"),
]
IPV4 = re.compile(r"(?<![\d.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?![\d.])")
NON_WINDOWS = re.compile(r"STEAM_DECK|LINUX|UNIX|ANDROID|APPLE|NOT\s+(WIN32|MSVC)", re.I)
# Windows headers define these as macros (minwindef.h: near, far; rpcndr.h: small;
# objbase.h/unknwn.h: interface), so a declaration using one breaks MSVC before the compiler
# sees the name. Only unqualified declarations count; comments, strings and member access
# (camera.near, Foo::near) are left alone.
WINDOWS_MACRO_NAMES = ("near", "far", "small", "interface")
WINDOWS_MACRO_HEADER = {"near": "minwindef.h", "far": "minwindef.h",
                        "small": "rpcndr.h", "interface": "objbase.h/unknwn.h"}
_WINDOWS_MACRO_RE = re.compile(r"(?<![A-Za-z0-9_$])(" + "|".join(WINDOWS_MACRO_NAMES) + r")(?![A-Za-z0-9_$])")
_NOT_A_TYPE_WORD = {"return", "delete", "throw", "new", "case", "goto", "else", "do",
                    "co_return", "co_yield", "co_await", "sizeof", "alignof", "typeid", "noexcept"}
ANDROID_HINT = (" (Android builds from its own list: add it there, or pass --desktop-only <path> "
                "and say why in the commit message)")

LISTS = {
    "fw_vcx": "T850/Framework/Framework.vcxproj",
    "fw_fil": "T850/Framework/Framework.vcxproj.filters",
    "fw_cmake": "T850/Framework/CMakeLists.txt",
    "ds_vcx": "T850/DayScene/DayScene.vcxproj",
    "ds_fil": "T850/DayScene/App.vcxproj.filters",
    "ds_cmake": "T850/DayScene/CMakeLists.txt",
    "ig_vcx": "T850/FrameworkImGui/FrameworkImGui.vcxproj",
    "ig_fil": "T850/FrameworkImGui/FrameworkImGui.vcxproj.filters",
    "ig_cmake": "T850/FrameworkImGui/CMakeLists.txt",
    "ed_vcx": "T850/T8ditor/T8ditor.vcxproj",
    "ed_props": "T850/T8ditor/EditorSources.props",
    "ed_fil": "T850/T8ditor/T8ditorCore.vcxproj.filters",
    "ed_cmake": "T850/T8ditor/CMakeLists.txt",
    "android": "T850/cmake/AndroidBuild.cmake",
}


class Check:
    def __init__(self, name):
        self.name, self.errors, self.warnings, self.skipped = name, [], [], ""


def git(repo, *args, check=True):
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if check and r.returncode:
        print(f"check_change: git {' '.join(args)} failed: {r.stderr.strip()}", file=sys.stderr)
        sys.exit(2)
    return r.stdout


def name_status(repo, *revs):
    rows = []
    for line in git(repo, "diff", "--name-status", "-M", "--no-color", *revs).splitlines():
        parts = line.split("\t")
        kind = parts[0][:1]
        if kind == "R":
            rows += [("D", parts[1]), ("A", parts[2])]
        elif kind == "C":
            rows.append(("A", parts[2]))
        elif len(parts) > 1:
            rows.append((kind, parts[1]))
    return rows


def added_lines(repo, merge_base, untracked):
    """{path: [(line_number, text)]} for lines added since the merge base, uncommitted included."""
    result, path, number = {}, None, 0
    for line in git(repo, "diff", "-U0", "--no-color", "--no-ext-diff", merge_base).splitlines():
        if line.startswith("+++ "):
            target = line[4:].strip('"')
            path = target[2:] if target.startswith("b/") else None
        elif line.startswith("@@"):
            m = re.search(r"\+(\d+)", line)
            number = int(m.group(1)) if m else 0
        elif line.startswith("+") and path:
            result.setdefault(path, []).append((number, line[1:]))
            number += 1
    for p in untracked:
        try:
            data = (repo / p).read_bytes()
        except OSError:
            continue
        if len(data) > 2_000_000 or b"\0" in data[:8192]:
            continue
        result[p] = list(enumerate(data.decode("utf-8", "replace").splitlines(), 1))
    return result


def has_entry(text, entry):
    return re.search(r"(?<![A-Za-z0-9_.])" + re.escape(entry) + r"(?![A-Za-z0-9_])", text) is not None


def cmake_conditions(text, entry):
    """The if() conditions around `entry` in a CMake file: [] if unconditional, None if absent."""
    stack = []
    pattern = re.compile(r"(?<![A-Za-z0-9_.])" + re.escape(entry) + r"(?![A-Za-z0-9_])")
    for line in text.splitlines():
        s = line.split("#", 1)[0].strip()
        m = re.match(r"(if|elseif|else|endif)\s*\((.*)\)$", s, re.I)
        if m:
            kind = m.group(1).lower()
            if kind == "if":
                stack.append(m.group(2).strip())
            elif kind == "elseif" and stack:
                stack[-1] = m.group(2).strip()
            elif kind == "else" and stack:
                stack[-1] = f"NOT ({stack[-1]})"
            elif kind == "endif" and stack:
                stack.pop()
            continue
        if pattern.search(s):
            return list(stack)
    return None


def build_entries(path):
    """(group, CMake entry, MSBuild entry, Android entry) for a source, or None outside the known roots."""
    name = path.rsplit("/", 1)[-1]
    if path.startswith("T850/Framework/src/"):
        rel = path[len("T850/Framework/"):]
        return "fw", rel, rel.replace("/", "\\"), "Framework/" + rel
    if re.match(r"^T850/DayScene/[^/]+\.cpp$", path):
        return "ds", name, name, "DayScene/" + name
    if path.startswith("T850/FrameworkImGui/src/"):
        rel = path[len("T850/FrameworkImGui/"):]
        return "ig", rel, rel.replace("/", "\\"), "FrameworkImGui/" + rel
    if re.match(r"^T850/T8ditor/[^/]+\.cpp$", path):
        return "ed", name, name, None
    return None


def check_build_lists(repo, added, deleted, desktop_only, check):
    texts = {k: (repo / v).read_text(encoding="utf-8", errors="replace") if (repo / v).exists() else ""
             for k, v in LISTS.items()}

    def need(key, entry, path, hint=""):
        if not has_entry(texts[key], entry):
            check.errors.append(f"{path}: missing from {LISTS[key][5:]} (entry '{entry}'){hint}")

    for path in sorted(p for p in added if p.endswith(".cpp")):
        where = build_entries(path)
        if where is None:
            if path.startswith("T850/") and not path.startswith("T850/Librerias/"):
                check.warnings.append(f"{path}: not under a known build-list root; confirm its build lists by hand")
            continue
        group, cmake_entry, msbuild_entry, android_entry = where
        if "android" in path.lower():
            if android_entry:
                need("android", android_entry, path)
            continue
        if group == "ed":
            need("ed_cmake", cmake_entry, path)
            if cmake_entry == "EditorMain.cpp":
                need("ed_vcx", msbuild_entry, path)
            else:
                need("ed_props", msbuild_entry, path)
                need("ed_fil", msbuild_entry, path)
            continue
        need(f"{group}_cmake", cmake_entry, path)
        conditions = cmake_conditions(texts[f"{group}_cmake"], cmake_entry) or []
        if not any(NON_WINDOWS.search(c) for c in conditions):
            need(f"{group}_vcx", msbuild_entry, path)
            # DayScene has no live filters file: App.vcxproj.filters matches no project name.
            if group != "ds":
                need(f"{group}_fil", msbuild_entry, path)
        if not conditions and path not in desktop_only:
            need("android", android_entry, path, ANDROID_HINT)

    for path in sorted(p for p in deleted if p.endswith(".cpp")):
        where = build_entries(path)
        if where is None:
            continue
        group, cmake_entry, msbuild_entry, android_entry = where
        for key in (k for k in LISTS if k.startswith(group + "_")):
            entry = cmake_entry if key.endswith("_cmake") else msbuild_entry
            if has_entry(texts[key], entry):
                check.errors.append(f"{path}: deleted but still listed in {LISTS[key][5:]} ('{entry}')")
        if android_entry and has_entry(texts["android"], android_entry):
            check.errors.append(f"{path}: deleted but still listed in cmake/AndroidBuild.cmake")


def run_validator(repo, script, check):
    path = repo / "T850" / "scripts" / "validation" / script
    if not path.exists():
        check.warnings.append(f"{script} not found")
        return
    r = subprocess.run([sys.executable, str(path)], cwd=repo / "T850", capture_output=True, text=True,
                       encoding="utf-8", errors="replace", timeout=900)
    if r.returncode:
        tail = (r.stdout + r.stderr).strip().splitlines()[-8:]
        check.errors.append(f"{script} exited {r.returncode}:\n" + "\n".join("        " + t for t in tail))



# ---------------------------------------------------------------------------
# android-sdl: the Android target builds without SDL3 headers or library. Any SDL
# include that is active with OS_ANDROID defined in a source AndroidBuild.cmake
# compiles, or in a repo header such a source reaches, is an error: guard it with an
# OS_ANDROID condition (for example #if !defined(OS_ANDROID)).
ANDROID_PREPROCESSOR_DEFINES = {
    "OS_ANDROID": "1",
    "__ANDROID__": "1",
    "ANDROID": "1",
    "T850_ANDROID_NATIVE_ACTIVITY": "1",
}


def _repo_relative(repo, path):
    try:
        return path.resolve().relative_to(repo.resolve()).as_posix()
    except (OSError, ValueError):
        return None


def _android_build_info(repo):
    """(compiled source paths, include dirs) from T850/cmake/AndroidBuild.cmake."""
    cmake = repo / "T850" / "cmake" / "AndroidBuild.cmake"
    try:
        text = cmake.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return set(), []
    sources = set()
    source_re = re.compile(r"\$\{T850_SOURCE_DIR\}/([A-Za-z0-9_./-]+\.(?:cpp|c))")
    for m in source_re.finditer(text):
        sources.add("T850/" + posixpath.normpath(m.group(1)))
    for gm in re.finditer(r"file\s*\(\s*GLOB(?:_RECURSE)?\s+(?:\w+\s+)?([^)]*)\)", text):
        for pattern in re.findall(r"\$\{T850_SOURCE_DIR\}/([A-Za-z0-9_./*?-]+)", gm.group(1)):
            for match in sorted((repo / "T850").glob(pattern)):
                if match.is_file() and match.suffix in (".cpp", ".c"):
                    rel = _repo_relative(repo, match)
                    if rel:
                        sources.add(rel)
    include_dirs = []
    for block in re.finditer(r"target_include_directories\s*\(([^)]*)\)", text):
        body = block.group(1)
        for token in re.findall(r"\$\{T850_SOURCE_DIR\}/([A-Za-z0-9_./-]+)", body):
            candidate = repo / "T850" / token
            if candidate.is_dir():
                include_dirs.append(candidate)
        if "${T850_ANDROID_VCPKG_ROOT}" in body:
            for triplet in ("arm64-android", "x64-android"):
                candidate = (repo / "T850" / "Librerias" / "vcpkg" / "installed" /
                             triplet / "include")
                if candidate.is_dir():
                    include_dirs.append(candidate)
    for token in ("DayScene", "FrameworkImGui/include", "Framework", "Framework/include"):
        candidate = repo / "T850" / token
        if candidate.is_dir():
            include_dirs.append(candidate)
    unique = []
    seen = set()
    for d in include_dirs:
        key = str(d.resolve())
        if key not in seen:
            seen.add(key)
            unique.append(d)
    return sources, unique


def _strip_cpp_comments(text):
    out = []
    i, n, quote = 0, len(text), None
    while i < n:
        ch = text[i]
        if quote:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == quote:
                quote = None
            i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            out.append("  ")
            i += 2
            while i < n and not (text[i] == "*" and i + 1 < n and text[i + 1] == "/"):
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
            if i < n:
                out.append("  ")
                i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _directive_lines(text):
    """(first line number, logical line) with C comments stripped and \\ continuations joined."""
    lines = _strip_cpp_comments(text).splitlines()
    result, buf, start = [], None, 0
    for number, raw in enumerate(lines, 1):
        if buf is None:
            buf, start = raw, number
        else:
            buf += raw
        if buf.endswith("\\"):
            buf = buf[:-1]
            continue
        result.append((start, buf))
        buf = None
    if buf is not None:
        result.append((start, buf))
    return result


def _macro_value(text):
    value = text.strip()
    if not value:
        return "1"
    if re.fullmatch(r"-?(?:0[xX][0-9a-fA-F]+|\d+)[uUlL]*", value):
        return re.sub(r"[uUlL]+$", "", value)
    return "1"


def _eval_cpp_condition(expr, defs, include_exists):
    expr = expr.strip()

    def defined_repl(m):
        return "1" if m.group(1) in defs else "0"

    expr = re.sub(r"\bdefined\s*\(\s*([A-Za-z_]\w*)\s*\)", defined_repl, expr)
    expr = re.sub(r"\bdefined\s+([A-Za-z_]\w*)", defined_repl, expr)

    def has_include_repl(m):
        header = m.group(1).strip().strip("<>\"")
        return "1" if header and include_exists(header) else "0"

    expr = re.sub(r"\b__has_include(?:_next)?\s*\(\s*([^()]*)\s*\)",
                  has_include_repl, expr)
    expr = re.sub(r"\b__has_(?:builtin|cpp_attribute|attribute|feature|extension)"
                  r"\s*\(\s*[^()]*\s*\)", "0", expr)
    for _ in range(4):
        expanded = re.sub(
            r"\b([A-Za-z_]\w*)\s*\(\s*([^()]*)\s*\)",
            lambda m: defs.get(m.group(1), "0")
            if re.fullmatch(r"-?(?:0[xX][0-9a-fA-F]+|\d+)", defs.get(m.group(1), ""))
            else "0", expr)
        if expanded == expr:
            break
        expr = expanded

    def ident_repl(m):
        name = m.group(0)
        if name == "true":
            return "1"
        if name == "false":
            return "0"
        return defs.get(name, "0")

    expr = re.sub(r"\b[A-Za-z_]\w*\b", ident_repl, expr)
    expr = re.sub(r"&&", " and ", expr)
    expr = re.sub(r"\|\|", " or ", expr)
    expr = re.sub(r"(?<![=!<>])!(?!=)", " not ", expr)
    expr = re.sub(r"\b(\d+)[uUlL]+\b", r"\1", expr)
    if not re.fullmatch(r"[\s0-9A-Za-z_+\-*/%<>=!()&|~.]+", expr):
        return True
    try:
        return bool(eval(expr, {"__builtins__": {}}, {}))
    except Exception:
        return True

def _resolve_header(repo, current, header, include_dirs, cache):
    key = (str(current), header)
    if key in cache:
        return cache[key]
    found = None
    for directory in [current.parent] + include_dirs:
        candidate = directory / header
        try:
            if candidate.is_file():
                rel = _repo_relative(repo, candidate)
                if rel:
                    found = rel
                    break
        except OSError:
            pass
    cache[key] = found
    return found


def _parse_android_file(repo, rel, include_dirs, resolve_cache):
    """(SDL includes active under OS_ANDROID, repo headers it includes) for one file."""
    path = repo / rel
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return [], []
    defs = dict(ANDROID_PREPROCESSOR_DEFINES)
    stack = []
    sdl_events, includes = [], []

    def include_exists(header):
        return _resolve_header(repo, path, header, include_dirs, resolve_cache) is not None

    for number, line in _directive_lines(text):
        m = re.match(r"^\s*#\s*([A-Za-z_]\w*)\b(.*)$", line)
        if not m:
            continue
        directive, rest = m.group(1).lower(), m.group(2)
        parent_active = stack[-1][2] if stack else True
        if directive == "if":
            cond = _eval_cpp_condition(rest, defs, include_exists) if parent_active else False
            stack.append([parent_active, cond, parent_active and cond])
            continue
        if directive == "ifdef":
            name = rest.strip().split()[0] if rest.strip() else ""
            cond = name in defs
            stack.append([parent_active, cond, parent_active and cond])
            continue
        if directive == "ifndef":
            name = rest.strip().split()[0] if rest.strip() else ""
            cond = name not in defs
            stack.append([parent_active, cond, parent_active and cond])
            continue
        if directive == "elif":
            if stack:
                parent, taken, _ = stack[-1]
                if parent and not taken:
                    cond = _eval_cpp_condition(rest, defs, include_exists)
                    stack[-1] = [parent, cond, cond]
                else:
                    stack[-1] = [parent, taken, False]
            continue
        if directive == "else":
            if stack:
                parent, taken, _ = stack[-1]
                stack[-1] = [parent, True, parent and not taken]
            continue
        if directive == "endif":
            if stack:
                stack.pop()
            continue
        active = stack[-1][2] if stack else True
        if not active:
            continue
        if directive == "define":
            dm = re.match(r"\s*([A-Za-z_]\w*)(?:\([^)]*\))?\s*(.*)$", rest)
            if dm:
                defs[dm.group(1)] = _macro_value(dm.group(2))
        elif directive == "undef":
            name = rest.strip().split()[0] if rest.strip() else ""
            defs.pop(name, None)
        elif directive == "include":
            im = re.match(r"\s*([<\"])([^>\"]+)[>\"]", rest)
            if not im:
                continue
            header = im.group(2)
            if header.startswith("SDL"):
                sdl_events.append((number, header))
            target = _resolve_header(repo, path, header, include_dirs, resolve_cache)
            if target is not None and target not in includes:
                includes.append(target)
    return sdl_events, includes


def check_android_sdl(repo, changed, check):
    sources, include_dirs = _android_build_info(repo)
    if not sources:
        return
    changed_files = {p for p in changed if (repo / p).is_file()}
    if not changed_files:
        return
    parsed, resolve_cache = {}, {}

    def parsed_file(rel):
        if rel not in parsed:
            parsed[rel] = _parse_android_file(repo, rel, include_dirs, resolve_cache)
        return parsed[rel]

    # Every repo header that any Android-compiled source can reach.
    reachable, pending = set(), list(sources)
    while pending:
        rel = pending.pop()
        if rel in reachable:
            continue
        reachable.add(rel)
        _, includes = parsed_file(rel)
        pending.extend(h for h in includes if h not in reachable)
    roots = sorted(p for p in changed_files if p in sources or p in reachable)
    if not roots:
        return
    targets, pending = {}, [(r, [r]) for r in roots]
    while pending:
        rel, chain = pending.pop(0)
        if rel in targets:
            continue
        targets[rel] = chain
        _, includes = parsed_file(rel)
        for header in includes:
            if header not in targets:
                pending.append((header, chain + [header]))
    for rel in sorted(targets):
        sdl_events, _ = parsed_file(rel)
        for number, header in sdl_events:
            chain = targets[rel]
            via = f" (via {' -> '.join(chain)})" if len(chain) > 1 else ""
            check.errors.append(
                f"{rel}:{number}: active SDL include <{header}> under OS_ANDROID; "
                f"Android has no SDL3 headers/library{via}")

def _strip_cpp_line(text):
    """Drop // and /* */ comments and string/char literal contents from one line."""
    out, i, n, quote = [], 0, len(text), None
    while i < n:
        ch = text[i]
        if quote:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == quote:
                quote = None
                out.append(" ")
            i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            out.append(" ")
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            break
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            j = text.find("*/", i + 2)
            if j < 0:
                break
            out.append(" ")
            i = j + 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _drop_template_suffix(text):
    while text.endswith(">"):
        depth, i = 0, len(text) - 1
        while i >= 0:
            if text[i] == ">":
                depth += 1
            elif text[i] == "<":
                depth -= 1
                if depth == 0:
                    break
            i -= 1
        if i < 0 or depth:
            break
        text = text[:i].rstrip()
    return text


def _prev_decl_word(prefix):
    """The type word immediately before a declarator name, or None for a use/expression."""
    raw = prefix.rstrip()
    if not raw or raw.endswith(("::", "->", ".")):
        return None
    deco_start = len(raw)
    while deco_start > 0 and raw[deco_start - 1] in "*&":
        deco_start -= 1
    deco, word_part = raw[deco_start:], raw[:deco_start]
    gap = word_part[len(word_part.rstrip()):]
    word_part = _drop_template_suffix(word_part.rstrip())
    m = re.search(r"([A-Za-z_]\w*)$", word_part)
    if not m:
        return None
    if deco and gap:
        return None  # "a * near" is arithmetic, not "Type* near"
    return None if m.group(1) in _NOT_A_TYPE_WORD else m.group(1)


def windows_macro_declarations(text):
    """Names among near/far/small/interface declared on one C++ line."""
    code = _strip_cpp_line(text)
    if not code.strip() or code.lstrip().startswith("#"):
        return []
    found = []
    for m in _WINDOWS_MACRO_RE.finditer(code):
        start, end = m.span(1)
        prefix, suffix = code[:start], code[end:].lstrip()
        if prefix.rstrip().endswith(("::", "->", ".")) or _prev_decl_word(prefix) is None:
            continue
        if suffix[:1] in ("=", ";", "{", "[", ",", ")", ":", "(") and not suffix.startswith("::"):
            found.append(m.group(1))
        elif not suffix:
            found.append(m.group(1))
    return list(dict.fromkeys(found))


def check_windows_macros(lines, check):
    for path, rows in sorted(lines.items()):
        if not path.endswith((".cpp", ".h", ".hpp")):
            continue
        for number, text in rows:
            for name in windows_macro_declarations(text):
                check.errors.append(
                    f"{path}:{number}: declares '{name}', a Windows header macro "
                    f"({WINDOWS_MACRO_HEADER[name]}); rename the identifier")


SHADER_PERMUTATIONS = "T850/Assets/Shaders/shader_permutations.json"
SHADER_PERMUTATIONS_GROWTH_LIMIT = 0.20


def shader_permutation_entries(text):
    """Total graphics + compute entries in shader_permutations.json, or None."""
    try:
        data = json.loads(text)
    except (ValueError, TypeError):
        return None
    if not isinstance(data, dict):
        return None
    total = 0
    found = False
    for section in ("permutations", "compute_permutations"):
        value = data.get(section)
        if isinstance(value, dict):
            total += len(value)
            found = True
        elif value is not None:
            return None
    return total if found else None


def check_shader_permutation_growth(repo, merge_base, changed, check):
    """WARN when the recorded permutation list grows by more than 20% in one change."""
    if SHADER_PERMUTATIONS not in changed:
        return
    path = repo / SHADER_PERMUTATIONS
    try:
        current_text = path.read_text(encoding="utf-8-sig")
    except OSError:
        return
    current = shader_permutation_entries(current_text)
    base_text = git(repo, "show", f"{merge_base}:{SHADER_PERMUTATIONS}", check=False)
    base = shader_permutation_entries(base_text) if base_text else None
    if current is None or base is None or base == 0:
        return
    growth = (current - base) / base
    if growth > SHADER_PERMUTATIONS_GROWTH_LIMIT:
        check.warnings.append(
            f"{SHADER_PERMUTATIONS}: entries (graphics+compute) grew {base} -> {current} "
            f"(+{growth * 100:.1f}%), more than {SHADER_PERMUTATIONS_GROWTH_LIMIT * 100:.0f}% in one change; "
            "check for duplicate or dead permutations (the shader probe and shader compile time grow with the corpus)")


SHELL_PIPEFAIL = re.compile(r"^\s*set\b.*\bpipefail\b")
# A single pipe (not `||`) into grep with a q flag: grep -q stops at the first
# match, so under pipefail a still-writing producer can SIGPIPE (141) and a
# present entry reads as missing. Here-strings / file input do not have this.
SHELL_PIPE_GREP_Q = re.compile(
    r"(?<!\|)\|(?!\|)\s*grep\s+(?:-[A-Za-z]+\s+)*-[A-Za-z]*q[A-Za-z]*(?:\s|$)"
    r"|(?<!\|)\|(?!\|)\s*grep\s+--quiet(?:\s|$)")


def check_shell_pipefail(repo, lines, check):
    """Warn on an added `| grep -q` in a .sh file that sets pipefail.

    pipefail is read from the whole file, not just added lines: most scripts
    set it once at the top and a later `| grep -q` addition still races.
    Comments and here-string lines are not flagged.
    """
    for path, rows in sorted(lines.items()):
        if not path.endswith(".sh"):
            continue
        try:
            text = (repo / path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if not any(SHELL_PIPEFAIL.match(line) for line in text.splitlines()):
            continue
        for number, added in rows:
            stripped = added.strip()
            if stripped.startswith("#") or "<<<" in added:
                continue
            if SHELL_PIPE_GREP_Q.search(added):
                check.warnings.append(
                    f"{path}:{number}: `| grep -q` under pipefail; grep -q can stop "
                    "before the writer finishes and SIGPIPE the pipeline, so use "
                    "a here-string or pure bash")


POWERSHELL_BOMS = (b"\xef\xbb\xbf", b"\xff\xfe", b"\xfe\xff", b"\x00\x00\xfe\xff")


def check_powershell_ascii(repo, changed, check):
    """Changed .ps1/.psm1 without a BOM must be ASCII.

    Windows PowerShell 5.1 decodes a BOM-less file with the ANSI code page, so UTF-8
    multibyte characters can supply the closing quotation mark (an em dash ends in
    byte 0x94 == U+201D). A UTF-8 (or UTF-16) BOM makes 5.1 read UTF-8 correctly.
    Only changed files are checked; legacy files stay untouched until edited.
    """
    for path in sorted(p for p in changed if p.lower().endswith((".ps1", ".psm1")) and (repo / p).is_file()):
        try:
            data = (repo / path).read_bytes()
        except OSError:
            continue
        if data.startswith(POWERSHELL_BOMS):
            continue
        for number, line in enumerate(data.splitlines(), 1):
            if any(byte >= 0x80 for byte in line):
                check.errors.append(
                    f"{path}:{number}: non-ASCII bytes in a PowerShell file without a byte order mark; "
                    "save it as ASCII or UTF-8 with BOM (Windows PowerShell 5.1 misreads BOM-less UTF-8)")


def check_skills(repo, check):
    """Every .github/skills/*/SKILL.md: valid header, listed in AGENTS.md and
    in the t850-engine router, relative links resolve, and the .opencode /
    .claude skill links point at .github/skills."""
    skills_dir = repo / ".github" / "skills"
    skill_files = sorted(skills_dir.glob("*/SKILL.md")) if skills_dir.is_dir() else []
    if not skill_files:
        check.errors.append(".github/skills/*/SKILL.md: no skill files found")
        return
    try:
        agents_text = (repo / "AGENTS.md").read_text(encoding="utf-8", errors="replace")
    except OSError:
        agents_text = ""
    # Membership means an actual list entry, not a passing mention in prose:
    # AGENTS.md needs a "- `name`" bullet, the router needs a table row
    # containing "`name`". A bare substring test passes when the entry is
    # removed but the name survives in a paragraph.
    agents_bullets = {m.group(1) for line in agents_text.splitlines()
                      if (m := re.match(r"^\s*-\s+`([A-Za-z0-9_-]+)`", line))}
    router = skills_dir / "t850-engine" / "SKILL.md"
    try:
        router_text = router.read_text(encoding="utf-8", errors="replace")
    except OSError:
        router_text = ""
    # Only the "Route the Task" table counts: a row whose second cell is
    # exactly "`name` skill". Mentions in other tables or prose do not.
    router_rows = set()
    for line in router_text.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.split("|")]
        if len(cells) > 2 and re.fullmatch(r"`([A-Za-z0-9_-]+)` skill(?:,.*)?", cells[2]):
            router_rows.add(re.fullmatch(r"`([A-Za-z0-9_-]+)` skill(?:,.*)?", cells[2]).group(1))
    for path in skill_files:
        rel = _repo_relative(repo, path)
        name = path.parent.name
        text = path.read_text(encoding="utf-8", errors="replace")
        lines = text.splitlines()
        if not lines or lines[0].strip() != "---":
            check.errors.append(f"{rel}: missing frontmatter opening ---")
            continue
        try:
            end = lines.index("---", 1)
        except ValueError:
            check.errors.append(f"{rel}: frontmatter closing --- not found")
            continue
        header = {}
        for line in lines[1:end]:
            m = re.match(r"^(name|description|argument-hint)\s*:\s*(.+?)\s*$", line)
            if m:
                header[m.group(1)] = m.group(2).strip().strip('"').strip("'")
        if header.get("name") != name:
            check.errors.append(f"{rel}: header name {header.get('name')!r} != directory {name!r}")
        if not header.get("description") or not header["description"].startswith("Use "):
            check.errors.append(f"{rel}: description must start with 'Use' and say when to use the skill")
        if not header.get("argument-hint"):
            check.errors.append(f"{rel}: missing argument-hint")
        if name not in agents_bullets:
            check.errors.append(f"{rel}: skill {name} not listed as a bullet in AGENTS.md")
        if name not in router_rows:
            check.errors.append(f"{rel}: skill {name} not listed as a table row in t850-engine router")
        for m in re.finditer(r"\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)", text):
            target = m.group(1)
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            file_part = target.split("#", 1)[0]
            if not file_part:
                continue
            resolved = (path.parent / file_part).resolve()
            if not resolved.exists():
                check.errors.append(f"{rel}: relative link {target} does not resolve")
    for link in (".opencode/skills", ".claude/skills"):
        link_path = repo / link
        # Judge the index first: on Windows without symlink support the
        # working copy can be a plain text file while the index is right.
        index = git(repo, "ls-files", "-s", "--", link, check=False).splitlines()
        if index and index[0].split()[1] == "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391":
            index = []  # intent-to-add placeholder (git add -N): judge the working copy
        if index:
            mode, _rest = index[0].split(None, 1)
            target = git(repo, "show", f":{link}", check=False).rstrip("\n")
            if mode != "120000" or target != "../.github/skills":
                check.errors.append(
                    f"{link}: git index mode {mode} target {target!r}; "
                    "expected mode 120000 target '../.github/skills' "
                    "(git config core.symlinks true, delete the file, "
                    "git checkout -- " + link + "; Developer Mode/admin may be needed)")
        elif not link_path.exists():
            check.errors.append(f"{link}: not in the git index and not present in the working copy")
        if link_path.is_symlink():
            if (link_path.parent / os.readlink(link_path)).resolve() != skills_dir.resolve():
                check.errors.append(f"{link}: symlink target does not resolve to .github/skills")
        elif link_path.exists():
            # Working copy is a plain file (Windows, core.symlinks off):
            # warn and repair only if the index itself is right.
            if index and index[0].split(None, 1)[0] == "120000":
                check.warnings.append(
                    f"{link}: plain file in working copy, index is a 120000 symlink; "
                    "repair with git config core.symlinks true, delete the file, "
                    "git checkout -- " + link + " (Developer Mode/admin may be needed)")
            else:
                check.errors.append(f"{link}: expected a symlink to ../.github/skills")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--base", help="base ref (default origin/master, else master)")
    ap.add_argument("--desktop-only", action="append", default=[], metavar="PATH",
                    help="a new source that must not build on Android (repeatable)")
    ap.add_argument("--skip-validators", action="store_true",
                    help="skip check_gl_twins.py and check_fluid_constants.py")
    args = ap.parse_args()

    top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode:
        print("check_change: run inside the T850 repository", file=sys.stderr)
        return 2
    repo = Path(top.stdout.strip())
    candidates = [args.base] if args.base else ["origin/master", "master"]
    base = next((b for b in candidates
                 if git(repo, "rev-parse", "--verify", "--quiet", b, check=False).strip()), None)
    if base is None:
        print(f"check_change: base {' or '.join(candidates)} not found", file=sys.stderr)
        return 2
    merge_base = git(repo, "merge-base", base, "HEAD").strip()
    desktop_only = {p if p.startswith("T850/") else "T850/" + p.lstrip("./") for p in args.desktop_only}

    committed = {p for _, p in name_status(repo, merge_base, "HEAD")}
    staged = set(git(repo, "diff", "--cached", "--name-only").splitlines())
    untracked = [p for p in git(repo, "ls-files", "--others", "--exclude-standard").splitlines() if p]
    net = name_status(repo, merge_base)
    added = {p for k, p in net if k == "A"} | set(untracked)
    deleted = {p for k, p in net if k == "D"}
    changed = {p for _, p in net} | set(untracked)
    worktree_only = ({p for _, p in name_status(repo, "HEAD")} | set(untracked)) - committed - staged
    lines = added_lines(repo, merge_base, untracked)
    commits = []
    for record in git(repo, "log", "--format=%h%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%s%x1f%B%x1e",
                      f"{merge_base}..HEAD").split("\x1e"):
        record = record.strip("\n")
        if record:
            commits.append(record.split("\x1f", 6))

    print("T850 change self-check")
    print(f"  base {base}, merge base {merge_base[:7]}, {len(commits)} commits, {len(changed)} changed files "
          f"({len(untracked)} untracked)")
    checks = []

    c = Check("protected-files"); checks.append(c)
    for path in sorted(committed | staged | worktree_only):
        for pattern, why in PROTECTED:
            if pattern.search(path):
                if path in committed or path in staged:
                    c.errors.append(f"{path}: {why}; do not commit it")
                else:
                    c.warnings.append(f"{path}: {why}; changed locally, keep it out of commits")
                break

    c = Check("attribution"); checks.append(c)
    for short, an, ae, cn, ce, subject, body in commits:
        if re.search(r"(?im)^\s*co-authored-by:.*copilot", body):
            c.errors.append(f"{short} '{subject}': Co-authored-by Copilot trailer "
                            "(repository rule: no Copilot attribution)")
        if "copilot" in f"{an} {ae} {cn} {ce}".lower():
            c.errors.append(f"{short} '{subject}': author or committer is Copilot")

    c = Check("host-details"); checks.append(c)
    secrets = []
    for var in ("T850_WIN_HOST", "T850_WIN_ROOT"):
        value = os.environ.get(var, "").strip()
        if len(value) >= 4:
            secrets.append((var, value.lower()))
            if "@" in value and len(value.split("@", 1)[1]) >= 4:
                secrets.append((var + " host", value.split("@", 1)[1].lower()))
    for path, rows in sorted(lines.items()):
        if path.startswith("T850/Librerias/"):
            continue
        for number, text in rows:
            for m in IPV4.finditer(text):
                a, b, d3, d4 = (int(x) for x in m.groups())
                if max(a, b, d3, d4) <= 255 and (a == 10 or (a == 172 and 16 <= b <= 31) or (a == 192 and b == 168)):
                    c.errors.append(f"{path}:{number}: private IP address {m.group(0)}")
            low = text.lower()
            for var, value in secrets:
                if value in low:
                    c.errors.append(f"{path}:{number}: contains the value of {var}")

    c = Check("hlsl-portability"); checks.append(c)
    for path, rows in sorted(lines.items()):
        if not KERNEL.match(path):
            continue
        for number, text in rows:
            code = text.split("//", 1)[0]
            for pattern, why in NOT_PORTABLE:
                m = pattern.search(code)
                if m:
                    c.errors.append(f"{path}:{number}: '{m.group(0).strip()}': {why}")

    c = Check("windows-macros"); checks.append(c)
    check_windows_macros(lines, c)

    c = Check("shader-permutations"); checks.append(c)
    check_shader_permutation_growth(repo, merge_base, changed, c)

    c = Check("shell-pipefail"); checks.append(c)
    check_shell_pipefail(repo, lines, c)

    for name, pattern, script in (("gl-twins", TWIN_INPUTS, "check_gl_twins.py"),
                                  ("fluid-constants", FLUID_INPUTS, "check_fluid_constants.py")):
        c = Check(name); checks.append(c)
        if args.skip_validators:
            c.skipped = "--skip-validators"
        elif not any(pattern.match(p) for p in changed):
            c.skipped = "no relevant change"
        else:
            run_validator(repo, script, c)

    c = Check("build-lists"); checks.append(c)
    check_build_lists(repo, added, deleted, desktop_only, c)

    c = Check("android-sdl"); checks.append(c)
    check_android_sdl(repo, changed, c)

    c = Check("skills"); checks.append(c)
    check_skills(repo, c)

    c = Check("json"); checks.append(c)
    for path in sorted(p for p in changed if p.endswith(".json") and (repo / p).is_file()
                       and not p.startswith(("T850/Librerias/", "T850/bin/"))):
        try:
            json.loads((repo / path).read_text(encoding="utf-8-sig"))
        except (ValueError, UnicodeDecodeError) as e:
            c.errors.append(f"{path}: {e}")

    c = Check("python"); checks.append(c)
    with tempfile.TemporaryDirectory() as scratch:
        for path in sorted(p for p in changed if p.endswith(".py") and (repo / p).is_file()):
            try:
                py_compile.compile(str(repo / path), cfile=os.path.join(scratch, "x.pyc"), doraise=True)
            except py_compile.PyCompileError as e:
                c.errors.append(f"{path}: {e.msg.strip().splitlines()[-1]}")

    c = Check("powershell-ascii"); checks.append(c)
    check_powershell_ascii(repo, changed, c)

    c = Check("whitespace"); checks.append(c)
    # cr-at-eol: the generated GL twins are CRLF on purpose, so a CR before the newline is not trailing space.
    r = subprocess.run(["git", "-C", str(repo), "-c", "core.whitespace=blank-at-eol,space-before-tab,blank-at-eof,cr-at-eol",
                        "diff", "--check", merge_base], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode:
        for line in r.stdout.splitlines():
            if not line or line.startswith("+"):
                continue
            # Generated files (GL twins carry a "GENERATED from" banner) keep their generator's layout.
            try:
                head = (repo / line.split(":", 1)[0]).read_bytes()[:512]
            except OSError:
                head = b""
            if b"GENERATED from" not in head and len(c.errors) < 10:
                c.errors.append(line)

    c = Check("review-flags"); checks.append(c)
    for path in sorted(changed):
        if REFERENCES.match(path):
            c.warnings.append(f"{path}: reference re-freeze; needs reviewer sign-off and visual evidence")
        if DAWN_RECIPE.match(path):
            c.warnings.append(f"{path}: Dawn recipe file; Windows x64/ARM64 builds report 'Dawn setup changed' "
                              "until SetupDawn.ps1 reruns on each machine (say so in the commit message)")
    for path in sorted(untracked):
        if SCRATCH.search(path):
            c.warnings.append(f"{path}: scratch file left in the tree")

    failed = [c for c in checks if c.errors]
    warned = [c for c in checks if c.warnings]
    for c in checks:
        status = "FAIL" if c.errors else "WARN" if c.warnings else "SKIP" if c.skipped else "PASS"
        print(f"{status:5s} {c.name}" + (f" ({c.skipped})" if status == "SKIP" else ""))
        for e in c.errors:
            print(f"      error: {e}")
        for w in c.warnings:
            print(f"      warning: {w}")
    print(f"RESULT: {'FAIL' if failed else 'PASS'} ({len(failed)} failed, {len(warned)} with warnings)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
