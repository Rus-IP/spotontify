#!/usr/bin/env python3
"""Mechanical upstream/main:AGENTS.md drift detector for spotify-vitrine (O-5).

CI-safe: if `upstream/main` ref OR `.agents/rules/upstream-agents-sha.txt` is missing, exits 0 silently.
If blob SHA changed, prints `git diff` + 3-step sync protocol (exit 0 normally, exit 1 with --strict).
"""
import argparse
import os
import subprocess
import sys


def git(root, *args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--repo", default=os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    args = ap.parse_args()

    root = os.path.realpath(args.repo)
    sha_file = os.path.join(root, ".agents", "rules", "upstream-agents-sha.txt")
    if not os.path.isfile(sha_file):
        sys.exit(0)

    p = git(root, "rev-parse", "--verify", "upstream/main:AGENTS.md")
    if p.returncode != 0:
        sys.exit(0)
    cur_sha = p.stdout.strip()

    saved_raw = open(sha_file, encoding="utf-8").read().strip().split()
    saved_sha = saved_raw[0] if saved_raw else ""

    if cur_sha == saved_sha:
        print(f"upstream-agents: OK ({cur_sha[:8]})")
        sys.exit(0)

    print(f"upstream-agents: WARNING — upstream/main:AGENTS.md changed ({saved_sha[:8] or 'none'} -> {cur_sha[:8]})")
    if saved_sha:
        diff = git(root, "diff", saved_sha, cur_sha)
        if diff.stdout:
            lines = diff.stdout.splitlines()
            print("\n".join(lines[:80]))
            if len(lines) > 80:
                print(f"... ({len(lines) - 80} more diff lines; run: git diff {saved_sha} upstream/main:AGENTS.md)")
    print(
        "\n3-step sync protocol:\n"
        "  1) Review diff above: keep ONLY new crash traps, layer/version invariants, and non-scripted rules;\n"
        "     drop Theos/make commands and duplicates of `./scripts/check.sh`.\n"
        "  2) Update compressed `AGENTS.md` (<= 6 500 B, verify with `check_rules_budget.py`) or `on-demand/`.\n"
        "  3) Report to owner; after confirmation, update `.agents/rules/upstream-agents-sha.txt` to " + cur_sha
    )
    sys.exit(1 if args.strict else 0)


if __name__ == "__main__":
    main()
