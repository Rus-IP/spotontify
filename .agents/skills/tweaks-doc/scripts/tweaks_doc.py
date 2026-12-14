#!/usr/bin/env python3
"""Read docs/tweaks.md by parts: the ones the files you touch need, never the whole guide.

    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --for <file> [<file> ...]
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --show "<part>" [...]
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --list
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --audit
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --audit-history [--since 2026-11-01]

The guide is parsed from the copy beside this script (or --root) on every call, so a worktree on another
branch gets its own version and nothing goes stale. Parts are its leaf sections, the Layers section's intro and
end, and one paragraph per feature folder (`Shared/LiveActivity`, `App/ModSettings.x`; the same folder name
can be in two layers, so the layer is part of the name).

--for picks: Layout and the Layers intro always; the paragraph of each touched folder; every part that names a
touched file (`Player.x`); Mod Settings for *Settings.m, App/ and Settings/; App language for Languages/;
Lossless for Shared/Lossless; Layout (and Diagnostics) for Core/, Settings/, Headers/, Diagnostics/. A folder with
no paragraph gets the top of its header and its file list instead: the code is its documentation. If the pick is
over half the guide, it says to read the guide whole instead.

Only the standard library; Python 3.9 and up. The softdev `tweaks-doc` hook imports this file.
"""
from __future__ import annotations

import argparse
import difflib
import os
import re
import statistics
import subprocess
import sys

DOC = "docs/tweaks.md"
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", ".."))
GROUPS = {"Shared:": "Shared", "Native:": "Native", "Redesigned:": "Redesigned", "App:": "App"}
BASE = ("Layout", "Layers")
FILE_RE = re.compile(r"\b([A-Za-z][\w+-]*\.(?:xm|x|mm|m|h|swift|plist))\b")
ENTRY_RE = re.compile(r"^    ([^\s,]+(?:, [^\s,]+)*)(?:\s|$)")
INFRA = ("Core", "Settings", "Headers", "Diagnostics")
MIN_PARAGRAPHS = 45
WHOLE_FRACTION = 0.5
# Folders the guide has no paragraph for (upstream's; their code is shown instead). A new folder must get a
# paragraph or be added here: --audit fails otherwise.
NO_PARAGRAPH = {
    "Shared/AppIcon", "Shared/Fonts", "Shared/KeyCommands", "Shared/LyricsMeanings", "Shared/SongDNA",
    "Shared/Toasts", "Native/AlbumQueue", "Native/NowPlaying", "Redesigned/CoverArt", "Redesigned/NowPlaying",
    "Redesigned/Pages", "Redesigned/SongDNA",
}
SCRIPT = "python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py"


class Part:
    __slots__ = ("name", "keys", "start", "end", "text")

    def __init__(self, name, keys, start, end, lines):
        self.name, self.keys, self.start, self.end = name, keys, start, end
        self.text = "\n".join(lines[start - 1:end]).rstrip("\n")

    @property
    def size(self):
        return len(self.text.encode()) + 1


def parse(text):
    """Parts of the guide in document order. Lines are 1-based and inclusive."""
    lines = text.split("\n")
    heads = [(i + 1, l) for i, l in enumerate(lines) if re.match(r"^#{2,3} ", l)]
    parts = []
    for j, (n, line) in enumerate(heads):
        end = heads[j + 1][0] - 1 if j + 1 < len(heads) else len(lines)
        name = line.lstrip("#").strip()
        if name != "Layers":
            keys = {name.lower(), re.sub(r"\s*\(.*\)$", "", name).lower()}
            parts.append(Part(name, keys, n, end, lines))
            continue
        parts.extend(_layers(lines, n, end))
    return parts


def _layers(lines, start, end):
    out, group, cur, intro_end, outro = [], None, None, None, None

    def close(upto):
        name, keys, s = cur
        out.append(Part(name, keys, s, upto, lines))

    for n in range(start, end + 1):
        line = lines[n - 1]
        if line.strip() in GROUPS and not line.startswith(" "):
            if intro_end is None:
                intro_end = n - 1
            if cur:
                close(n - 1)
                cur = None
            group = GROUPS[line.strip()]
            continue
        if group is None:
            continue
        m = ENTRY_RE.match(line)
        if m and not line.startswith("     "):
            if cur:
                close(n - 1)
            names = [x.strip().rstrip("/") for x in m.group(1).split(",") if x.strip()]
            folders = [f"{group}/{x}" for x in names]
            cur = (", ".join(folders), {f.lower() for f in folders}, n)
            continue
        if line and not line.startswith(" "):
            if cur:
                close(n - 1)
                cur = None
            outro, group = n, None
            break
    if cur:
        close(end)
    head = Part("Layers", {"layers", "layers intro"}, start, intro_end or end, lines)
    result = [head] + out
    if outro:
        result.append(Part("Layers (end)", {"layers (end)", "layers end"}, outro, end, lines))
    return result


def folder_of(path):
    """("Shared", "LiveActivity") for any path under tweak/Sources/, else None. Files directly in a layer
    (App/ModSettings.x) are their own folder."""
    m = re.search(r"(?:^|/)tweak/Sources/([^/]+)/([^/]+)", path.replace("\\", "/"))
    return (m.group(1), m.group(2)) if m else None


def find(parts, name):
    key = name.strip().lower().rstrip("/")
    exact = [p for p in parts if key in p.keys]
    if exact:
        return exact[0], []
    # A bare folder name: the one layer that has it.
    tail = [p for p in parts if any(k.split("/", 1)[-1] == key for k in p.keys if "/" in k)]
    if len(tail) == 1:
        return tail[0], []
    names = [p.name for p in parts]
    keys = sorted({k for p in parts for k in p.keys})
    near = difflib.get_close_matches(key, keys, n=5, cutoff=0.5)
    hint = [next(p.name for p in parts if k in p.keys) for k in near] or [p.name for p in tail] or names[:0]
    return None, list(dict.fromkeys(hint))


def mentions(parts):
    out = {}
    for p in parts:
        for m in FILE_RE.finditer(p.text):
            out.setdefault(m.group(1), []).append(p.name)
    return out


def select(parts, paths):
    """(part names in document order, folders without a paragraph)."""
    by_key = {k: p.name for p in parts for k in p.keys}
    want, missing = set(BASE), []
    named = mentions(parts)
    for path in paths:
        f = folder_of(path)
        if not f:
            continue
        layer, folder = f
        rel = path.replace("\\", "/").split("tweak/Sources/", 1)[1]
        base = rel.rsplit("/", 1)[-1]
        for name in named.get(base, []):
            want.add(name)
        if re.search(r"Settings\.m$", base) or layer in ("App", "Settings"):
            want.add("Mod Settings")
        if "Languages/" in rel or base.startswith("SGLanguage"):
            want.add("App language")
        if layer in INFRA:
            want.add("Layout")
            if layer == "Diagnostics":
                want.add("Diagnostics")
            continue
        if layer == "Shared" and folder == "Lossless":
            want.add("Lossless")
            continue
        key = f"{layer}/{folder}".lower()
        if key in by_key:
            want.add(by_key[key])
        elif f"{layer}/{folder}" not in missing:
            missing.append(f"{layer}/{folder}")
    names = [p.name for p in parts if p.name in want]
    return names, missing


def code_note(root, folder):
    """Top of the folder's header and its files, for a folder the guide has no paragraph for."""
    d = os.path.join(root, "tweak", "Sources", folder)
    if not os.path.isdir(d):
        return f"--- {folder}: no paragraph in the guide, and no such folder here ---"
    files = sorted(os.listdir(d))
    lines = [f"--- {folder}: no paragraph in the guide, its code instead ---", "Files: " + ", ".join(
        f"{f} ({os.path.getsize(os.path.join(d, f)) // 1000} KB)" for f in files if os.path.isfile(os.path.join(d, f)))]
    leaf = folder.rsplit("/", 1)[-1]
    headers = [f for f in files if f.endswith(".h")]
    header = f"{leaf}.h" if f"{leaf}.h" in headers else (headers[0] if headers else None)
    if header:
        with open(os.path.join(d, header), encoding="utf-8", errors="replace") as fh:
            top = fh.read().split("\n")[:40]
        lines += [f"Top of {header}:", *top]
    return "\n".join(lines)


def render(parts, names, missing=(), root=ROOT, max_chars=None):
    """Text of the named parts (and code notes), within max_chars; what does not fit is named for --show."""
    by_name = {p.name: p for p in parts}
    blocks = [(n, f"--- docs/tweaks.md: {n} ({by_name[n].size / 1000:.1f} KB) ---\n{by_name[n].text}") for n in names]
    blocks += [(m, code_note(root, m)) for m in missing]
    out, left, used = [], [], 0
    for name, block in blocks:
        if max_chars is not None and used + len(block) + 2 > max_chars:
            left.append(name)
            continue
        out.append(block)
        used += len(block) + 2
    if left:
        out.append("Not shown (over the size budget), read each with:\n" +
                   "\n".join(f'  {SCRIPT} --show "{n}"' for n in left))
    return "\n\n".join(out)


def folder_listing(parts):
    groups = {}
    for p in parts:
        for k in sorted(p.keys):
            if "/" in k and not k.startswith("layers"):
                layer, _, rest = p.name.partition("/")
                groups.setdefault(layer, []).append(p.name)
                break
    rows = []
    for layer, names in groups.items():
        rows.append(f"  {layer}: " + " ".join(n.split(", ")[0].split("/", 1)[1] for n in names))
    return "\n".join(rows)


def guidance(parts):
    """What an agent gets instead of the whole guide (a hook's refusal, --list)."""
    whole = sum(p.size for p in parts)
    sections = " · ".join(f"{p.name} ({p.size / 1000:.0f} KB)" for p in parts if "/" not in p.name)
    return (f"docs/tweaks.md is {whole / 1000:.0f} KB: read it by parts.\n"
            f"Before changing code: {SCRIPT} --for <files you will touch>\n"
            f"Any part: {SCRIPT} --show \"<name>\"   All parts: {SCRIPT} --list\n"
            f"Sections: {sections}\nFolder paragraphs (name them as Layer/Folder):\n{folder_listing(parts)}")


def read_doc(root):
    with open(os.path.join(root, DOC), encoding="utf-8") as f:
        return f.read()


# ---------- checks ----------

def audit(root, text=None):
    """List of problems (empty = fine)."""
    parts = parse(text if text is not None else read_doc(root))
    problems = []
    folders = [p for p in parts if "/" in p.name]
    if len(folders) < MIN_PARAGRAPHS:
        problems.append(f"only {len(folders)} folder paragraphs (expected {MIN_PARAGRAPHS}+): the guide's layout "
                        "changed and this parser is out of date; read it with grep meanwhile")
    covered = {k for p in folders for k in p.keys}
    src = os.path.join(root, "tweak", "Sources")
    for layer in ("Shared", "Native", "Redesigned", "App"):
        d = os.path.join(src, layer)
        if not os.path.isdir(d):
            continue
        for name in sorted(os.listdir(d)):
            if not os.path.isdir(os.path.join(d, name)):
                continue
            key = f"{layer}/{name}"
            if key.lower() in covered or key in NO_PARAGRAPH:
                continue
            if layer == "Shared" and name == "Lossless":
                continue
            problems.append(f"{key}: no paragraph in the guide and not in NO_PARAGRAPH")
    lines = (text if text is not None else read_doc(root)).split("\n")
    for i, l in enumerate(lines):
        if l.startswith("## "):
            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1
            if j < len(lines) and lines[j].startswith("### "):
                problems.append(f"\"{l[3:]}\" opens straight into \"{lines[j][4:]}\": its own text is filed under "
                                "the subsection")
    return problems


def git(root, *args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True, errors="replace").stdout


def touched_parts(parts, diff):
    names = set()
    for m in re.finditer(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@", diff, re.M):
        s, c = int(m.group(1)), int(m.group(2) or 1)
        for n in range(s, s + max(c, 1)):
            best = None
            for p in parts:
                if p.start <= n <= p.end and (best is None or p.end - p.start < best.end - best.start):
                    best = p
            if best:
                names.add(best.name)
    return names


def audit_history(root, since):
    """Replay past code commits: what --for would have given, and whether it held the doc part each commit
    itself edited. Returns (report lines, ok)."""
    revs = [l for l in git(root, "log", "--no-merges", f"--since={since}", "--format=%h", "--",
                           "tweak/Sources").split("\n") if l]
    fractions, hits, total, misses = [], 0, 0, []
    for h in revs:
        files = [f for f in git(root, "diff-tree", "--no-commit-id", "--name-only", "-r", h).split("\n") if f]
        parent = git(root, "show", f"{h}^:{DOC}")
        if not parent:
            continue
        pparts = parse(parent)
        names, _ = select(pparts, files)
        sizes = {p.name: p.size for p in pparts}
        whole = len(parent.encode())
        fractions.append(sum(sizes.get(n, 0) for n in names) / whole)
        if DOC in files:
            child = parse(git(root, "show", f"{h}:{DOC}"))
            edited = touched_parts(child, git(root, "diff", "-U0", f"{h}^", h, "--", DOC))
            edited &= {p.name for p in pparts}  # parts the commit created could not have been given
            got = edited & set(names)
            hits += len(got)
            total += len(edited)
            misses += [f"{h}: {n}" for n in sorted(edited - got)]
    if not fractions:
        return ["no commits to replay"], True
    fr = sorted(fractions)
    med, p90 = statistics.median(fr), fr[int(0.9 * (len(fr) - 1))]
    recall = hits / total if total else 1.0
    nparts = len([p for p in parse(read_doc(root)) if "/" in p.name])
    report = [
        f"commits replayed: {len(fr)} since {since}",
        f"share of the guide given: median {med:.0%}, p90 {p90:.0%}, max {fr[-1]:.0%}",
        f"recall on the doc parts those commits edited: {hits}/{total} ({recall:.0%})",
        f"folder paragraphs now: {nparts}",
    ] + [f"  not given: {m}" for m in misses]
    # p90: the 2026-12-14 validation estimated about 23%; the replay measures 26% (Mod Settings, 20 KB, comes with
    # every *Settings.m), so the bar is 30%: it is there to catch a rule that suddenly pulls in far more.
    checks = [(recall >= 0.9, "recall >= 90%"), (med <= 0.15, "median <= 15%"), (p90 <= 0.30, "p90 <= 30%"),
              (nparts >= MIN_PARAGRAPHS, f"paragraphs >= {MIN_PARAGRAPHS}")]
    report += [f"{'ok  ' if ok else 'FAIL'} {what}" for ok, what in checks]
    return report, all(ok for ok, _ in checks)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--root", default=ROOT, help="repository root (default: the one holding this script)")
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--for", dest="paths", nargs="+", metavar="FILE")
    g.add_argument("--show", nargs="+", metavar="PART")
    g.add_argument("--list", action="store_true")
    g.add_argument("--audit", action="store_true")
    g.add_argument("--audit-history", action="store_true")
    ap.add_argument("--since", default="2026-11-01")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    if a.audit_history:
        report, ok = audit_history(root, a.since)
        print("\n".join(report))
        return 0 if ok else 1
    text = read_doc(root)
    parts = parse(text)
    if a.audit:
        problems = audit(root, text)
        print("\n".join(problems) if problems else
              f"ok: {len([p for p in parts if '/' in p.name])} folder paragraphs, every folder accounted for")
        return 1 if problems else 0
    if a.list:
        print(guidance(parts))
        return 0
    if a.show:
        out, status = [], 0
        for name in a.show:
            part, hint = find(parts, name)
            if part:
                out.append(render(parts, [part.name], root=root))
            else:
                status = 1
                out.append(f"no part \"{name}\"" + (f"; closest: {', '.join(hint)}" if hint else "; see --list"))
        print("\n\n".join(out))
        return status
    names, missing = select(parts, a.paths)
    whole = len(text.encode())
    sizes = {p.name: p.size for p in parts}
    share = sum(sizes[n] for n in names) / whole
    if share > WHOLE_FRACTION:
        print(f"These files need {share:.0%} of docs/tweaks.md: read it whole (Read in pages of 400 lines).")
        return 0
    print(render(parts, names, missing, root=root))
    return 0


if __name__ == "__main__":
    sys.exit(main())
