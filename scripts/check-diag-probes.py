#!/usr/bin/env python3
"""Pre-CI probe hygiene & raw NSLog check for spotify-vitrine (SR-3, SR-4).

- Skips tweak/Sources/Diagnostics/ (standard diagnostics infrastructure).
- Fails on raw `NSLog(` calls outside comments (use `SGLog(`).
- Detects temporary debug probes strictly by `[diag:` / `[DIAG:` prefix in non-comment code (excluding `[diag:mark]`).
- Fails if a `[diag:`/`[DIAG:` probe appears inside a hot-path method (`layoutSubviews`,
  `scrollViewDidScroll:`, `drawRect:`, `displayLink`) — single-line or multi-line — without an explicit guard.
- Ignores forward declarations ending with `;` before `{`.
- With `--release` (or on git branch `main`), fails if any temporary `[DIAG:...]` / `[diag:...]` probes remain.
"""
import argparse
import os
import re
import subprocess
import sys

SRC_EXT = (".m", ".mm", ".x", ".xm", ".h", ".c")
RAW_NSLOG_RE = re.compile(r"(?<!\w)NSLog\s*\(")
DIAG_TAG_RE = re.compile(r"\[diag:([A-Za-z0-9_.-]+)\]", re.I)
HOT_METHOD_RE = re.compile(r"^\s*[-+]\s*\([^)]+\)\s*(?:layoutSubviews\b|scrollViewDidScroll\s*:|drawRect\s*:|.*displayLink)", re.I)
GUARD_RE = re.compile(r"(dispatch_once|static\s+BOOL|CACurrentMediaTime|lastLog|//\s*diag:\s*guarded)")


def strip_line_comment(line):
    """Strip // comment outside double-quoted string literals."""
    in_str = False
    esc = False
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
        else:
            if ch == '"':
                in_str = True
            elif ch == "/" and i + 1 < n and line[i + 1] == "/":
                return line[:i]
        i += 1
    return line


def current_branch(root):
    try:
        p = subprocess.run(["git", "-C", root, "rev-parse", "--abbrev-ref", "HEAD"],
                           capture_output=True, text=True, timeout=2)
        return p.stdout.strip() if p.returncode == 0 else ""
    except Exception:
        return ""


def _check_hot_body(rel, hot_name, hot_body, errors):
    raw_body = "\n".join(raw for _, raw, _ in hot_body)
    if GUARD_RE.search(raw_body):
        return
    for lno, _, code in hot_body:
        m = DIAG_TAG_RE.search(code)
        if m and m.group(1).lower() != "mark":
            errors.append(
                f"{rel}:{lno}: unguarded {m.group(0)} in hot-path `{hot_name}` "
                f"(add static BOOL / dispatch_once / CACurrentMediaTime / lastLog or `// diag: guarded`)"
            )


def scan_file(path, rel):
    errors = []
    probes = []
    with open(path, encoding="utf-8", errors="ignore") as f:
        lines = f.read().splitlines()

    in_hot = False
    brace_depth = 0
    saw_open_brace = False
    hot_body = []
    hot_name = ""

    for idx, line in enumerate(lines, 1):
        code = strip_line_comment(line)
        code_s = code.strip()

        if code_s and RAW_NSLOG_RE.search(code):
            errors.append(f"{rel}:{idx}: raw NSLog( forbidden — use SGLog(")

        if code_s:
            for m in DIAG_TAG_RE.finditer(code):
                tag = m.group(1)
                if tag.lower() == "mark":
                    continue
                probes.append((rel, idx, m.group(0)))

        if not in_hot and code_s and HOT_METHOD_RE.search(code):
            # Ignore forward declarations like `- (void)layoutSubviews;` (semicolon before any `{`)
            if "{" not in code and ";" in code:
                continue
            in_hot = True
            hot_name = code_s[:60]
            opens = code.count("{")
            closes = code.count("}")
            saw_open_brace = opens > 0
            brace_depth = opens - closes
            hot_body = [(idx, line, code)]
            if saw_open_brace and brace_depth <= 0:
                _check_hot_body(rel, hot_name, hot_body, errors)
                in_hot = False
                hot_body = []
        elif in_hot:
            if not saw_open_brace and "{" not in code and ";" in code:
                # Multi-line forward declaration ending in `;`
                in_hot = False
                hot_body = []
                continue
            hot_body.append((idx, line, code))
            opens = code.count("{")
            closes = code.count("}")
            if opens > 0:
                saw_open_brace = True
            brace_depth += opens - closes
            if saw_open_brace and brace_depth <= 0:
                _check_hot_body(rel, hot_name, hot_body, errors)
                in_hot = False
                hot_body = []

    return errors, probes


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("target", nargs="?", default="tweak/Sources")
    ap.add_argument("--release", action="store_true")
    args = ap.parse_args()

    target = os.path.abspath(args.target)
    repo_root = os.path.dirname(os.path.dirname(target)) if target.endswith(os.path.join("tweak", "Sources")) else os.getcwd()
    is_release = args.release or current_branch(repo_root) == "main"

    errors = []
    probes = []
    for dp, dns, fns in os.walk(target):
        rel_dp = os.path.relpath(dp, target).replace("\\", "/")
        if rel_dp == "Diagnostics" or rel_dp.startswith("Diagnostics/"):
            dns[:] = []
            continue
        dns[:] = [d for d in sorted(dns) if d != "Diagnostics"]
        for fn in sorted(fns):
            if not fn.endswith(SRC_EXT):
                continue
            fp = os.path.join(dp, fn)
            rel = os.path.relpath(fp, repo_root).replace("\\", "/")
            e, p = scan_file(fp, rel)
            errors.extend(e)
            probes.extend(p)

    if probes:
        print(f"check-diag-probes: {len(probes)} active temporary probe(s):")
        for rel, idx, tag in probes:
            print(f"  {rel}:{idx} {tag}")
        if is_release:
            errors.append(f"SR-4: {len(probes)} temporary [DIAG:*] probe(s) remain on release/main")

    if errors:
        for e in errors:
            print(f"check-diag-probes: ERROR: {e}", file=sys.stderr)
        sys.exit(1)
    print("check-diag-probes: PASS")


if __name__ == "__main__":
    main()
