#!/usr/bin/env python3
"""Check relative links and images under documentation/.

Scans every Markdown file (*.md, fenced code blocks skipped) and HTML file
(*.html, href/src) under documentation/ and verifies that each relative
link/image target exists on disk. External URL schemes (http:, https:,
mailto:, ...), protocol-relative URLs and pure #anchors are skipped; a
link's #fragment is ignored for the file check.

Usage (any directory):
    python3 T850/scripts/validation/check_doc_links.py
    python3 T850/scripts/validation/check_doc_links.py --root T850

Exit code 0 when every relative link resolves, 1 otherwise.
"""
from __future__ import annotations

import argparse
import re
import sys
import urllib.parse
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]  # T850/ source root
DEFAULT_DOCS = PROJECT.parent / "documentation"

MD_LINK_RE = re.compile(r"!?\[[^\]]*\]\(\s*(<[^>]*>|[^)\s]+)(?:\s+\"[^\"]*\")?\s*\)")
HTML_LINK_RE = re.compile(r"""(?:href|src)\s*=\s*["']([^"']+)["']""", re.IGNORECASE)
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*:")


def resolve_root(root_arg: str | None) -> Path:
    if root_arg:
        return (Path(root_arg).expanduser().resolve().parent / "documentation").resolve()
    return DEFAULT_DOCS.resolve()


def targets_in(path: Path) -> list[tuple[int, str]]:
    found: list[tuple[int, str]] = []
    text = path.read_text(encoding="utf-8")
    if path.suffix.lower() == ".md":
        in_fence = False
        fence = ""
        for lineno, line in enumerate(text.splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith("```") or stripped.startswith("~~~"):
                marker = stripped[:3]
                if not in_fence:
                    in_fence, fence = True, marker
                elif marker == fence:
                    in_fence = False
                continue
            if in_fence:
                continue
            for match in MD_LINK_RE.finditer(line):
                found.append((lineno, match.group(1).strip()))
    else:
        for lineno, line in enumerate(text.splitlines(), 1):
            for match in HTML_LINK_RE.finditer(line):
                found.append((lineno, match.group(1).strip()))
    return found


def check(docs: Path) -> tuple[int, int, list[str]]:
    files = sorted(p for p in docs.rglob("*")
                   if p.is_file() and p.suffix.lower() in (".md", ".html"))
    link_count = 0
    broken: list[str] = []
    for path in files:
        for lineno, raw in targets_in(path):
            target = raw.strip().strip("<>")
            if not target or target.startswith("#") or target.startswith("//"):
                continue
            if SCHEME_RE.match(target):
                continue
            link_count += 1
            part = target.split("#", 1)[0]
            if not part:
                continue
            resolved = (path.parent / urllib.parse.unquote(part)).resolve()
            if not resolved.exists():
                broken.append(f"{path.relative_to(docs.parent)}:{lineno} -> {target}")
    return link_count, len(files), broken


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=None,
                        help="T850 source root (default: derived from this file)")
    args = parser.parse_args(argv)
    docs = resolve_root(args.root)
    if not docs.is_dir():
        print(f"FAIL documentation directory not found: {docs}")
        return 1
    links, files, broken = check(docs)
    if broken:
        for entry in broken:
            print(f"FAIL {entry}")
        print(f"FAIL documentation links: {len(broken)} broken of {links} relative link(s) in {files} file(s)")
        return 1
    print(f"PASS documentation links: {links} relative link(s) in {files} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
