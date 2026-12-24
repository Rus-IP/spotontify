#!/usr/bin/env python3
"""Dispatch Vitrine CI builds (GitHub Actions + automatic Codemagic mac_mini_m2 fallback) and wait for Feather publish.

Run through scripts/ci/build.sh (it only finds python3 and execs this file):

    scripts/ci/build.sh <branch> "<short title>" "<what changed>"

Environment:
    CI_BACKEND=auto     auto | gh | codemagic
                        auto: GH macos-15 (120s) -> GH macos-15-intel (120s) -> Codemagic mac_mini_m2 fallback
    PUBLISH=false       build and check the IPA, publish nothing (the test path for workflow or script changes)
    QUEUE_LIMIT=120     seconds a runner may take to pick the job up before the next runner kind is tried
    WORKFLOW_REF=main   branch whose build-ipa.yml runs (a CI branch under test; the cache stays main's)
    RETRY_AFTER_FIX=".." the same commits failed before: say what changed outside git (a secret, the Drive file)
    DRY_RUN=1           preflight, notes, step limits, and Codemagic readiness only; dispatches nothing
    CODEMAGIC_APP_ID="" Codemagic app id (default: read from local .agents/rules/ci.json)
    CODEMAGIC_HELPER="" optional explicit path to shared ios-ci-build/scripts/codemagic.py
    ALLOW_PERSONAL_GH=1 opt-in fallback to personal gh/git if gh-bot/git-bot is unavailable

What it does:
- Preflight: the branch exists on origin; lists branches not in dev and leftover tmp/ or test/ branches.
- Card: the build branch is the Feather card (dev -> "Spotify · Dev"); the short title goes to the subtitle; for
  dev, the branches merged into dev beyond main are listed in the notes under the owner's text.
- Backends & runners:
  - In `auto` mode: ARM macos-15 first; no runner within QUEUE_LIMIT -> cancel, macos-15-intel. If both GH pools
    fail to acquire a runner (queue timeout / capacity / nobottle), it automatically falls back to Codemagic
    `mac_mini_m2` (`vitrine-ipa`) without locking out `failures.json`.
  - In `gh` mode: GitHub Actions only (no Codemagic fallback).
  - In `codemagic` mode: builds directly on Codemagic `mac_mini_m2` (requires `codemagic.yaml` on the built branch).
- Step limits: for each step on GH, the mean of its time in the last 5 successful runs on the same runner, leaving out
  samples over 3x the median of those 5: limit = max(3*mean, mean + 2 min). 3-4 runs: the same formula; 1-2 runs:
  max(4*max, max + 5 min); none on this runner but >= 3 on the other: the other runner's mean x 1.5, then the
  formula; none at all: the workflow's ceilings. Limits round up to a minute and never exceed the ceiling.
- A step past its limit: the run is cancelled, and once it has ended the step's first and last 40 lines are
  printed. Any failed step: the same print. The agent does not cancel, rerun or edit before reading it.
- No blind reruns: a failure is recorded against the branch commit and the workflow commit; the same pair is
  not dispatched again (RETRY_AFTER_FIX overrides, naming what changed). A transient error (lost runner,
  network, "Set up job") is retried once by itself. GH queue/capacity failures never lock out Codemagic fallback.
- SIGTERM, SIGINT or SIGHUP (a `timeout` around this script, the session ending): the active GH or Codemagic run
  is cancelled.
- Publish: on GH, feather-repo's publish.yml run is found by its title "publish vitrine <sha>" (or its PUBLISHED
  line), held to its own limit from the last 5 successful publishes, and its PUBLISHED line printed. On Codemagic,
  a 10-minute public URL for the built `.ipa` is passed to `publish.yml` via stdin (`gh-bot api ... --input -`).

Exit codes: 0 built (and published); 1 failed (the cause is printed); 2 usage or preflight; 3 a rerun refused;
4 no runner picked the job up; 143 stopped by a signal.
"""
from __future__ import annotations

import importlib.util
import json
import math
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from datetime import datetime, timezone

REPO = "Rus-IP/spotontify"
FEATHER = "Rus-IP/feather-repo"
WORKFLOW = "build-ipa.yml"
APP = "vitrine"
ARM, INTEL = "macos-15", "macos-15-intel"

CODEMAGIC_WORKFLOW_ID = "vitrine-ipa"
CODEMAGIC_STEP_TIMEOUT_S = 1800
CODEMAGIC_TOTAL_TIMEOUT_S = 2700
CODEMAGIC_QUEUE_LIMIT_S = 300
CODEMAGIC_ARTIFACT_TTL_S = 600

# Kept equal to the timeout-minutes in .github/workflows/build-ipa.yml (test_ci_build.py checks it).
CEILINGS_MIN = {
    "Install tools": 10,
    "Download IPA": 10,
    "Build release IPA": 30,
    "Check the built IPA": 10,
    "Upload artifact": 10,
    "Publish to Feather repo": 5,
}
JOB_CEILING_MIN = 60
PUBLISH_CEILING_MIN = 10
SAMPLES = 5
HEAD_TAIL = 40

TRANSIENT = re.compile(
    r"runner has received a shutdown signal|lost communication with the server|"
    r"The hosted runner encountered an error|curl: \((?:6|7|18|28|35|52|56)\)|Could not resolve host|"
    r"Connection reset by peer|502 Bad Gateway|503 Service Unavailable|Failed to download action",
    re.I,
)
CAPACITY = re.compile(
    r"The job was not acquired by Runner|capacity constraints|"
    r"No runner matching the specified labels",
    re.I,
)
NOBOTTLE = re.compile(r"Homebrew has no .* bottle.*")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
FRAC_SEC_RE = re.compile(r"\.(\d+)")

ACTIVE = {"backend": None, "repo": None, "run": None, "cm": None, "cm_token": None}  # what a signal cancels


# ---------- pure logic (tested by test_ci_build.py) ----------

def step_keys(names):
    """Step names, made unique in order: the workflow has several "Run actions/checkout@v5"."""
    seen, keys = {}, []
    for name in names:
        n = seen.get(name, 0)
        seen[name] = n + 1
        keys.append(name if n == 0 else f"{name} #{n + 1}")
    return keys


def kept_samples(samples):
    """The last SAMPLES samples, without those over 3x their median (one slow success must not lift the norm)."""
    five = list(samples)[:SAMPLES]
    if not five:
        return []
    med = statistics.median(five)
    return [s for s in five if med <= 0 or s <= 3 * med]


def _formula(base):
    return max(3 * base, base + 120)


def step_limit(this_runner, other_runner, ceiling_s):
    """(limit in seconds, how it was found). Samples are seconds, newest first."""
    this = list(this_runner)[:SAMPLES]
    other = list(other_runner)[:SAMPLES]
    if len(this) >= 3:
        kept = kept_samples(this)
        limit, how = _formula(statistics.mean(kept)), f"mean of {len(kept)} runs"
    elif this:
        worst = max(this)
        limit, how = max(4 * worst, worst + 300), f"{len(this)} run(s) only"
    elif len(other) >= 3:
        limit, how = _formula(1.5 * statistics.mean(kept_samples(other))), "other runner x1.5"
    else:
        return ceiling_s, "no norm: first build, ceilings"
    limit = int(math.ceil(limit / 60.0) * 60)
    if ceiling_s:
        limit = min(limit, ceiling_s)
    return limit, how


def ceiling_for(key):
    base = re.sub(r" #\d+$", "", key)
    return 60 * CEILINGS_MIN.get(base, JOB_CEILING_MIN)


def classify(step, log_text, conclusion):
    """success | nobottle | capacity | transient | failed"""
    if conclusion == "success":
        return "success"
    if step == "Install tools" and NOBOTTLE.search(log_text or ""):
        return "nobottle"
    if CAPACITY.search(log_text or ""):
        return "capacity"
    if step == "Set up job" or TRANSIENT.search(log_text or ""):
        return "transient"
    return "failed"


def merged_branches(subjects):
    """Branch names from "Merge branch '<b>' into dev" subjects, oldest first, no repeats."""
    out = []
    for s in subjects:
        m = re.match(r"Merge (?:remote-tracking )?branch '([^']+)' into dev", s)
        if not m:
            continue
        b = m.group(1)
        if b.startswith("origin/"):
            b = b[len("origin/"):]
        if b in ("main", "dev") or b in out:
            continue
        out.append(b)
    return out


def dev_notes(what_changed, branches):
    """Notes for a dev build: the owner's words, then the branches dev holds beyond main, grouped by prefix."""
    lines = [what_changed.strip()]
    if branches:
        word = "ветка" if len(branches) % 10 == 1 and len(branches) % 100 != 11 else (
            "ветки" if len(branches) % 10 in (2, 3, 4) and len(branches) % 100 not in (12, 13, 14) else "веток")
        lines.append(f"В dev сверх main — {len(branches)} {word}.")
        groups = {}
        for b in branches:
            prefix, _, rest = b.partition("/")
            if not rest:
                prefix, rest = "other", b
            groups.setdefault(prefix, []).append(rest)
        for prefix, names in groups.items():
            lines.append(f"{prefix}: {', '.join(names)}")
    return "\n".join(l for l in lines if l)


def head_tail(lines, n=HEAD_TAIL):
    lines = [ANSI.sub("", l) for l in lines]
    if len(lines) <= 2 * n:
        return lines
    return lines[:n] + [f"… {len(lines) - 2 * n} lines left out …"] + lines[-n:]


def parse_ts(s):
    """Parse ISO-8601 timestamps safely on Python 3.9 (handles Z/z and 1-9 fractional digits)."""
    if not s or not isinstance(s, str):
        return None
    text = s.strip()
    if not text:
        return None
    if text[-1] in ("Z", "z"):
        text = text[:-1] + "+00:00"
    text = FRAC_SEC_RE.sub(lambda m: "." + (m.group(1)[:6].ljust(6, "0")), text, count=1)
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def vitrine_version_tag(raw_version):
    """Format version.txt the same way build-ipa.yml does: 1.0.0-beta.20 -> beta20, 1.1.0 -> 1.1.0."""
    raw = (raw_version or "").strip()
    if not raw:
        return ""
    if raw.startswith("1.0.0-"):
        raw = raw[len("1.0.0-"):]
    return raw.replace("beta.", "beta", 1)


def parse_backend(value):
    backend = (value or "auto").strip().lower()
    if backend not in ("auto", "gh", "codemagic"):
        raise ValueError(f"Invalid CI_BACKEND={value!r}: expected auto, gh, or codemagic")
    return backend


def matches_published_line(line, app, sha="", full_log=""):
    if not re.search(rf"\bPUBLISHED app={re.escape(app)}(?:\s|$)", line):
        return False
    if not sha:
        return True
    prefix = sha[:7]
    if re.search(rf"\bsha={re.escape(prefix)}\w*", line):
        return True
    if re.search(rf"(?:^|[^0-9a-fA-F]){re.escape(prefix)}(?:$|[^0-9a-fA-F])", line):
        return True
    if full_log and re.search(rf"\bINPUT_SHORT_SHA:\s*{re.escape(prefix)}[0-9a-fA-F]*\b", full_log):
        return True
    return False


# ---------- local config & shared codemagic module loading ----------

def _git_main_repo_dir():
    try:
        common = sh(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], quiet=True).strip()
    except RuntimeError:
        return None
    if not common:
        return None
    real = os.path.realpath(common)
    return os.path.dirname(real) if os.path.basename(real) == ".git" else real


def resolve_codemagic_app_id(env=None):
    """Resolve Codemagic app_id from CODEMAGIC_APP_ID env or local non-git .agents/rules/ci.json."""
    source = os.environ if env is None else env
    from_env = (source.get("CODEMAGIC_APP_ID") or "").strip()
    if from_env:
        return from_env

    candidates = []
    main_repo = _git_main_repo_dir()
    if main_repo:
        candidates.append(os.path.join(main_repo, ".agents", "rules", "ci.json"))
    try:
        candidates.append(os.path.join(os.path.realpath(os.getcwd()), ".agents", "rules", "ci.json"))
    except OSError:
        pass

    for path in candidates:
        data = load_json(path, None)
        if isinstance(data, dict):
            app_id = (data.get("codemagic_app_id") or "").strip()
            if app_id:
                return app_id
    raise RuntimeError(
        "Codemagic app_id not configured. Set CODEMAGIC_APP_ID or create local .agents/rules/ci.json "
        'with {"codemagic_app_id": "<app_id>"}.'
    )


def _codemagic_candidate_paths():
    candidates = []
    explicit = (os.environ.get("CODEMAGIC_HELPER") or "").strip()
    if explicit:
        candidates.append(explicit if explicit.endswith(".py") else os.path.join(explicit, "codemagic.py"))

    scripts_env = (os.environ.get("IOS_CI_BUILD_SCRIPTS") or "").strip()
    if scripts_env:
        candidates.append(os.path.join(scripts_env, "codemagic.py"))

    roots = []
    main_repo = _git_main_repo_dir()
    if main_repo:
        roots.append(main_repo)
    roots.append(os.path.realpath(os.getcwd()))

    for start in roots:
        cur = start
        for _ in range(6):
            candidates.append(os.path.join(cur, ".agents", "skills", "ios-ci-build", "scripts", "codemagic.py"))
            parent = os.path.dirname(cur)
            if parent == cur:
                break
            cur = parent

    home = os.path.expanduser("~")
    candidates.append(os.path.join(home, ".gemini", "config", "skills", "ios-ci-build", "scripts", "codemagic.py"))
    candidates.append(os.path.join(home, ".agents", "skills", "ios-ci-build", "scripts", "codemagic.py"))
    return candidates


def load_codemagic():
    """Dynamically load shared ios-ci-build/scripts/codemagic.py."""
    for path in _codemagic_candidate_paths():
        if path and os.path.isfile(path):
            spec = importlib.util.spec_from_file_location("ios_ci_build_codemagic", path)
            if spec and spec.loader:
                mod = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(mod)
                return mod
    try:
        import codemagic as mod  # type: ignore
        return mod
    except ImportError as exc:
        raise RuntimeError(
            "Shared codemagic.py helper not found. Set CODEMAGIC_HELPER or install "
            ".agents/skills/ios-ci-build/scripts/codemagic.py."
        ) from exc


# ---------- GitHub and git ----------

def resolve_gh_bin():
    if shutil.which("gh-bot"):
        return "gh-bot"
    if os.environ.get("ALLOW_PERSONAL_GH") == "1":
        return "gh"
    raise RuntimeError(
        "gh-bot not found on PATH (required by github-app.md). "
        "Install gh-bot or explicitly set ALLOW_PERSONAL_GH=1."
    )


def resolve_git_net_bin():
    if shutil.which("git-bot"):
        return "git-bot"
    if os.environ.get("ALLOW_PERSONAL_GH") == "1":
        return "git"
    raise RuntimeError(
        "git-bot not found on PATH (required by github-app.md). "
        "Install git-bot or explicitly set ALLOW_PERSONAL_GH=1."
    )


def sh(args, check=True, quiet=False):
    p = subprocess.run(args, capture_output=True, text=True)
    if check and p.returncode != 0:
        if not quiet:
            sys.stderr.write(p.stderr)
        raise RuntimeError(f"{' '.join(args[:4])}… failed ({p.returncode})")
    return p.stdout


def gh_json(args, check=True):
    out = sh([resolve_gh_bin()] + args, check=check)
    return json.loads(out) if out.strip() else None


def say(msg):
    print(f"[{datetime.now(timezone.utc).strftime('%H:%M:%S')}] {msg}", flush=True)


def run_jobs(repo, run_id):
    d = gh_json(["api", f"repos/{repo}/actions/runs/{run_id}/jobs"])
    return (d or {}).get("jobs") or []


def run_info(repo, run_id):
    return gh_json(["api", f"repos/{repo}/actions/runs/{run_id}"])


def cancel(repo, run_id, wait=True):
    sh([resolve_gh_bin(), "run", "cancel", str(run_id), "-R", repo], check=False)
    if not wait:
        return
    for _ in range(60):
        if (run_info(repo, run_id) or {}).get("status") == "completed":
            return
        time.sleep(5)


def state_dir():
    d = os.path.join(sh(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"]).strip(), "vitrine-ci")
    os.makedirs(d, exist_ok=True)
    return d


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def save_json(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=1, ensure_ascii=False)
    os.replace(tmp, path)


def branch_has_file(branch, rel_path):
    proc = subprocess.run(
        ["git", "cat-file", "-e", f"origin/{branch}:{rel_path}"],
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.returncode == 0


def read_version_tag(branch):
    proc = subprocess.run(
        ["git", "show", f"origin/{branch}:version.txt"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return vitrine_version_tag(proc.stdout)
    if os.path.isfile("version.txt"):
        try:
            with open("version.txt", encoding="utf-8") as f:
                return vitrine_version_tag(f.read())
        except OSError:
            pass
    return ""


# ---------- step history and limits ----------

def history(sdir):
    """{run_id: {"runner": label, "steps": [[key, seconds], …]}} of recent successful runs, cached locally."""
    path = os.path.join(sdir, "history.json")
    cache = load_json(path, {})
    runs = gh_json(["run", "list", "-R", REPO, "-w", WORKFLOW, "--status", "success", "-L", "25",
                    "--json", "databaseId"]) or []
    ids = [str(r["databaseId"]) for r in runs]
    per_runner = {}
    for rid in ids:
        if rid not in cache:
            jobs = run_jobs(REPO, rid)
            if not jobs:
                continue
            job = jobs[0]
            labels = job.get("labels") or []
            steps = job.get("steps") or []
            keys = step_keys([s.get("name", "") for s in steps])
            rows = []
            for key, s in zip(keys, steps):
                a, b = parse_ts(s.get("started_at")), parse_ts(s.get("completed_at"))
                if s.get("conclusion") == "success" and a and b:
                    rows.append([key, (b - a).total_seconds()])
            cache[rid] = {"runner": labels[0] if labels else "?", "steps": rows}
        runner = cache[rid]["runner"]
        per_runner[runner] = per_runner.get(runner, 0) + 1
        if per_runner.get(ARM, 0) >= SAMPLES and per_runner.get(INTEL, 0) >= SAMPLES:
            break
    save_json(path, cache)
    return [(rid, cache[rid]) for rid in ids if rid in cache]


def samples_by_step(hist, runner):
    out = {}
    for _, rec in hist:  # newest first
        if rec["runner"] != runner:
            continue
        for key, secs in rec["steps"]:
            lst = out.setdefault(key, [])
            if len(lst) < SAMPLES:
                lst.append(secs)
    return out


def limits_for(hist, runner):
    other = INTEL if runner == ARM else ARM
    this_s, other_s = samples_by_step(hist, runner), samples_by_step(hist, other)
    keys = list(dict.fromkeys(list(this_s) + list(other_s) + list(CEILINGS_MIN)))
    return {k: step_limit(this_s.get(k, []), other_s.get(k, []), ceiling_for(k)) for k in keys}


def print_limits(limits, runner):
    shown = [k for k in limits if re.sub(r" #\d+$", "", k) in CEILINGS_MIN]
    parts = [f"{k} {limits[k][0] // 60} min" for k in shown]
    hows = sorted({limits[k][1] for k in shown})
    say(f"step limits on {runner}: " + "; ".join(parts) + f" ({', '.join(hows)})")


# ---------- logs ----------

def step_log(run_id, job_id, step_name):
    out = sh([resolve_gh_bin(), "run", "view", str(run_id), "-R", REPO, "--log", "--job", str(job_id)],
             check=False, quiet=True)
    rows = [l.split("\t", 2) for l in out.splitlines()]
    mine = [r[2] for r in rows if len(r) == 3 and r[1] == step_name]
    whole = [r[2] if len(r) == 3 else "\t".join(r) for r in rows]
    strip = lambda ls: [re.sub(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ", "", l) for l in ls]
    return strip(mine) if mine else strip(whole), bool(mine)


def print_step(run_id, job_id, step_name, why):
    lines, exact = step_log(run_id, job_id, step_name)
    say(f"{why}. Step \"{step_name}\"{'' if exact else ' (whole job log: the step has no lines of its own)'}, "
        f"first and last {HEAD_TAIL} lines:")
    for l in head_tail(lines):
        print("    " + l)
    print(f"    (full log: gh-bot run view {run_id} -R {REPO} --log --job {job_id})", flush=True)
    return "\n".join(lines)


# ---------- one GH run ----------

def find_new_run(before, since):
    for _ in range(45):
        runs = gh_json(["run", "list", "-R", REPO, "-w", WORKFLOW, "-L", "10",
                        "--json", "databaseId,createdAt,event"]) or []
        fresh = [r for r in runs if str(r["databaseId"]) not in before and r.get("event") == "workflow_dispatch"
                 and (parse_ts(r["createdAt"]) or since) >= since]
        if fresh:
            return str(min(fresh, key=lambda r: r["createdAt"])["databaseId"])
        time.sleep(2)
    raise RuntimeError("the dispatched run did not appear")


def dispatch(args, runner):
    before = {str(r["databaseId"]) for r in gh_json(["run", "list", "-R", REPO, "-w", WORKFLOW, "-L", "10",
                                                      "--json", "databaseId"]) or []}
    since = datetime.now(timezone.utc).replace(microsecond=0)
    time.sleep(1)
    cmd = [resolve_gh_bin(), "workflow", "run", WORKFLOW, "-R", REPO, "--ref", args["workflow_ref"],
           "-f", f"ref={args['branch']}", "-f", "upload_method=artifacts", "-f", f"runner={runner}",
           "-f", f"publish={'true' if args['publish'] else 'false'}",
           "-f", f"subtitle={args['subtitle']}", "-f", f"notes={args['notes']}"]
    sh(cmd)
    rid = find_new_run(before, since)
    ACTIVE.update(backend="gh", repo=REPO, run=rid, cm=None, cm_token=None)
    return rid


def wait_for_runner(rid, runner, queue_limit):
    t0 = time.time()
    while True:
        jobs = run_jobs(REPO, rid)
        if jobs and jobs[0].get("status") != "queued":
            return True
        info = run_info(REPO, rid) or {}
        if info.get("status") == "completed":
            return True  # started and ended already (or never could start): the watcher reports it
        if time.time() - t0 >= queue_limit:
            cancel(REPO, rid)
            ACTIVE.update(run=None)
            say(f"no {runner} runner in {queue_limit} s: run {rid} cancelled")
            return False
        time.sleep(10)


def _fetch_job_annotations_text(job_id, retry_empty=False):
    for attempt in range(2 if retry_empty else 1):
        ann = gh_json(["api", f"repos/{REPO}/check-runs/{job_id}/annotations"], check=False) or []
        text = "\n".join(a.get("message", "") for a in ann if isinstance(a, dict)).strip()
        if text or attempt == 1:
            return text
        time.sleep(2)
    return ""


def watch(rid, limits):
    """success | nobottle | capacity | transient | failed | overrun, plus the failed step's log text."""
    while True:
        info = run_info(REPO, rid) or {}
        jobs = run_jobs(REPO, rid)
        job = jobs[0] if jobs else {}
        steps = job.get("steps") or []
        keys = step_keys([s.get("name", "") for s in steps])
        if info.get("status") == "completed":
            ACTIVE.update(run=None)
            if info.get("conclusion") == "success":
                return "success", ""
            failed = next(((k, s) for k, s in zip(keys, steps)
                           if s.get("conclusion") in ("failure", "cancelled", "timed_out")), None)
            if not job or not steps:
                check_run_text = ""
                if job and job.get("id"):
                    check_run_text = _fetch_job_annotations_text(
                        job["id"], retry_empty=(info.get("conclusion") == "failure")
                    )
                if CAPACITY.search(check_run_text) or info.get("conclusion") in ("cancelled", "timed_out"):
                    say(f"run {rid} ended {info.get('conclusion')} before any step ran (GitHub runner capacity issue)")
                    return "capacity", check_run_text
                say(f"run {rid} ended {info.get('conclusion')} before any job started (workflow error?): "
                    f"gh-bot run view {rid} -R {REPO}")
                return "failed", check_run_text
            name = failed[1]["name"] if failed else "?"
            text = print_step(rid, job["id"], name, f"run {rid} ended {info.get('conclusion')}")
            return classify(name, text, info.get("conclusion")), text
        now = datetime.now(timezone.utc)
        for key, s in zip(keys, steps):
            if s.get("status") != "in_progress" or not s.get("started_at"):
                continue
            limit, how = limits.get(key) or (ceiling_for(key), "ceiling")
            started = parse_ts(s["started_at"])
            if not started:
                continue
            took = (now - started).total_seconds()
            if took > limit:
                say(f"step \"{s['name']}\" at {int(took)} s, over its {limit // 60} min limit ({how}): "
                    f"cancelling run {rid}")
                cancel(REPO, rid)
                ACTIVE.update(run=None)
                text = print_step(rid, job["id"], s["name"], f"run {rid} cancelled")
                return "overrun", text
        time.sleep(30)


# ---------- GH publish ----------

def publish_limit():
    runs = gh_json(["run", "list", "-R", FEATHER, "-w", "publish.yml", "--status", "success", "-L", "20",
                    "--json", "displayTitle,createdAt,updatedAt"]) or []
    own = [r for r in runs if r.get("displayTitle", "").startswith(f"publish {APP} ")]
    pool = own if len(own) >= 3 else runs
    secs = []
    for r in pool:
        a, b = parse_ts(r.get("createdAt")), parse_ts(r.get("updatedAt"))
        if a and b:
            secs.append((b - a).total_seconds())
    return step_limit(secs, [], PUBLISH_CEILING_MIN * 60)


def find_publish(sha, since):
    """The publish.yml run of this build: by title, or (publish.yml before run-name) by its PUBLISHED line."""
    checked = set()
    deadline = time.time() + 300
    while time.time() < deadline:
        runs = gh_json(["run", "list", "-R", FEATHER, "-w", "publish.yml", "-L", "10",
                        "--json", "databaseId,displayTitle,createdAt,status"]) or []
        for r in runs:
            created = parse_ts(r.get("createdAt"))
            if created is None or created < since:
                continue
            title = r.get("displayTitle", "")
            m = re.match(rf"^publish {re.escape(APP)} ([0-9a-fA-F]{{7,}})$", title)
            if m and sha.lower().startswith(m.group(1).lower()):
                return str(r["databaseId"])
            if not title.startswith("publish ") and r["status"] == "completed" and r["databaseId"] not in checked:
                checked.add(r["databaseId"])
                log = sh([resolve_gh_bin(), "run", "view", str(r["databaseId"]), "-R", FEATHER, "--log"],
                         check=False, quiet=True)
                line = next((l for l in log.splitlines() if matches_published_line(l, APP, sha, full_log=log)), "")
                if line:
                    return str(r["databaseId"])
        time.sleep(10)
    return None


def wait_publish(build_id, sha):
    since = parse_ts((run_info(REPO, build_id) or {}).get("created_at")) or datetime.now(timezone.utc)
    limit, how = publish_limit()
    say(f"waiting for feather-repo publish.yml (limit {limit // 60} min, {how})")
    pid = find_publish(sha, since)
    if not pid:
        say("publish.yml run for this build did not appear in 5 min: check the build's Publish step log")
        return 1
    ACTIVE.update(backend="gh", repo=FEATHER, run=pid, cm=None, cm_token=None)
    t0 = None
    while True:
        info = run_info(FEATHER, pid) or {}
        if info.get("status") == "completed":
            ACTIVE.update(run=None)
            break
        started = parse_ts(info.get("run_started_at"))
        t0 = started or t0
        if t0 and (datetime.now(timezone.utc) - t0).total_seconds() > limit:
            say(f"publish run {pid} over its {limit // 60} min limit: cancelling")
            cancel(FEATHER, pid)
            ACTIVE.update(run=None)
            info = run_info(FEATHER, pid) or {}
            break
        time.sleep(15)
    log = sh([resolve_gh_bin(), "run", "view", pid, "-R", FEATHER, "--log"], check=False, quiet=True)
    line = next((l for l in log.splitlines() if matches_published_line(l, APP, sha, full_log=log)), "")
    if info.get("conclusion") != "success" or not line:
        lines = [re.sub(r"^[^\t]*\t[^\t]*\t\S+ ", "", l) for l in log.splitlines()]
        say(f"publish run {pid} ended {info.get('conclusion')}; first and last {HEAD_TAIL} lines:")
        for l in head_tail(lines):
            print("    " + l)
        return 1
    print(line[line.index("PUBLISHED app="):], flush=True)
    return 0


# ---------- Codemagic backend ----------

def run_codemagic_backend(args, sha, version_tag):
    """Build on Codemagic mac_mini_m2 and publish via short-lived artifact URL.

    Returns (exit_code, build_id, failure_reason).
    """
    if not branch_has_file(args["branch"], "codemagic.yaml"):
        say(
            f"origin/{args['branch']} has no codemagic.yaml: merge ci/codemagic-builder (or add codemagic.yaml) "
            "before building on Codemagic"
        )
        return 2, None, "missing codemagic.yaml"

    app_id = resolve_codemagic_app_id()
    cm = load_codemagic()
    token = cm.get_api_token()
    cm_vars = {}
    for opt in ("PIXIE", "CLOVER", "EEVEE_ICONS"):
        if opt in os.environ and os.environ[opt] != "":
            cm_vars[opt] = os.environ[opt]
    bid = cm.trigger_build(
        app_id,
        CODEMAGIC_WORKFLOW_ID,
        args["branch"],
        cm_vars or None,
        token=token,
    )
    ACTIVE.update(backend="codemagic", repo=None, run=bid, cm=cm, cm_token=token)
    say(f"Codemagic build {bid} ({CODEMAGIC_WORKFLOW_ID} on mac_mini_m2) triggered for {args['branch']} {sha[:7]}")

    try:
        build = cm.poll_build(
            bid,
            step_timeout_s=CODEMAGIC_STEP_TIMEOUT_S,
            total_timeout_s=CODEMAGIC_TOTAL_TIMEOUT_S,
            queue_limit_s=CODEMAGIC_QUEUE_LIMIT_S,
            token=token,
            cancel_on_signal=True,
            say_fn=say,
        )
    except cm.CodemagicSignalError:
        ACTIVE.update(run=None, cm=None, cm_token=None)
        return 143, bid, "signal"
    except cm.CodemagicBuildError as exc:
        ACTIVE.update(run=None, cm=None, cm_token=None)
        say(f"Codemagic build {bid} failed ({exc.status}): {exc}")
        return (4 if exc.status == "queue_timeout" else 1), bid, exc.status
    except cm.CodemagicError as exc:
        try:
            cm.cancel_build(bid, token=token)
        except Exception:
            pass
        ACTIVE.update(run=None, cm=None, cm_token=None)
        say(f"Codemagic build {bid} error: {exc}")
        return 1, bid, "error"
    finally:
        ACTIVE.update(run=None, cm=None, cm_token=None)

    say(f"Codemagic build {bid} finished on mac_mini_m2")
    if not args["publish"]:
        say("PUBLISH=false: built and checked on Codemagic, nothing published")
        return 0, bid, ""

    short_sha = ((build.get("commit") or {}).get("hash") or "")[:7] or sha[:7]
    art_name, signed_url = cm.create_artifact_public_url(
        build.get("artefacts") or [],
        lambda n: n.endswith(".ipa"),
        ttl_seconds=CODEMAGIC_ARTIFACT_TTL_S,
        token=token,
    )
    say(f"created {CODEMAGIC_ARTIFACT_TTL_S}s Feather download link for {art_name}")
    try:
        cm.publish_to_feather(
            resolve_gh_bin(),
            signed_url,
            app=APP,
            short_sha=short_sha,
            branch=args["branch"],
            track="",
            track_title="",
            subtitle=args["subtitle"],
            notes=args["notes"],
            version_tag=version_tag,
            source_repo=REPO,
            wait=True,
            say_fn=say,
            on_run_selected=lambda rid: ACTIVE.update(backend="gh", repo=FEATHER, run=rid, cm=None, cm_token=None),
        )
    finally:
        ACTIVE.update(run=None)
    return 0, bid, ""


# ---------- main ----------

def on_signal(signum, _frame):
    rid = ACTIVE.get("run")
    backend = ACTIVE.get("backend")
    if rid:
        say(f"stopped by signal {signum}: cancelling {backend or 'gh'} run {rid}")
        if backend == "codemagic":
            cm = ACTIVE.get("cm")
            if cm is not None:
                try:
                    cm.cancel_build(rid, token=ACTIVE.get("cm_token"))
                except Exception:
                    pass
        elif ACTIVE.get("repo"):
            try:
                cancel(ACTIVE["repo"], rid, wait=False)
            except Exception:
                pass
    sys.exit(143)


def preflight(branch):
    sh([resolve_git_net_bin(), "fetch", "-q", "--prune", "origin"])
    refs = sh(["git", "for-each-ref", "--format=%(refname:short) %(committerdate:short)", "refs/remotes/origin"])
    remote = dict(l.split(" ", 1) for l in refs.splitlines() if " " in l)
    if f"origin/{branch}" not in remote:
        say(f"origin/{branch} does not exist: push it first")
        sys.exit(2)
    leftovers = [b for b in remote if re.match(r"origin/(tmp|test)/", b)]
    if leftovers:
        say("leftover throwaway branches (delete them): " + ", ".join(b[7:] for b in leftovers))
    if "origin/dev" in remote:
        unmerged = sh(["git", "branch", "-r", "--no-merged", "origin/dev"]).split()
        unmerged = [b for b in unmerged if b.startswith("origin/") and b not in ("origin/HEAD", "origin/main", "origin/dev")
                    and not re.match(r"origin/(tmp|test)/", b)]
        if unmerged:
            say("branches not in dev: " + ", ".join(f"{b[7:]} ({remote.get(b, '?')})" for b in unmerged))
    return sh(["git", "rev-parse", f"origin/{branch}"]).strip()


def _record_failure(fails_path, fails, sha, wf_sha, rid, why, retry_reason, backend="gh"):
    fails.append({
        "sha": sha,
        "workflow_sha": wf_sha,
        "backend": backend,
        "run": rid,
        "why": why,
        "retry_after_fix": retry_reason,
        "at": datetime.now(timezone.utc).isoformat(),
    })
    save_json(fails_path, fails)


def main(argv):
    if len(argv) != 3 or not all(a.strip() for a in argv):
        print(__doc__.split("Environment:")[0].strip(), file=sys.stderr)
        return 2
    branch, short, what = argv
    try:
        backend = parse_backend(os.environ.get("CI_BACKEND", "auto"))
    except ValueError as exc:
        say(str(exc))
        return 2

    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, on_signal)
    os.chdir(sh(["git", "rev-parse", "--show-toplevel"]).strip())
    publish = os.environ.get("PUBLISH", "true").lower() not in ("false", "0", "no")
    queue_limit = int(os.environ.get("QUEUE_LIMIT", "120"))
    workflow_ref = os.environ.get("WORKFLOW_REF", "main")
    sha = preflight(branch)
    wf_sha = sh(["git", "rev-parse", f"origin/{workflow_ref}"]).strip()
    version_tag = read_version_tag(branch)
    notes = what.strip()
    if branch == "dev":
        subjects = sh(["git", "log", "--merges", "--reverse", "--format=%s", "origin/main..origin/dev"]).splitlines()
        notes = dev_notes(what, merged_branches(subjects))
    say(f"building {branch} {sha[:7]} with {workflow_ref}'s workflow {wf_sha[:7]}; "
        f"backend: {backend}; card: {branch}; publish: {'yes' if publish else 'no'}")
    print("notes:\n" + "\n".join("    " + l for l in notes.splitlines()), flush=True)

    sdir = state_dir()
    fails_path = os.path.join(sdir, "failures.json")
    fails = load_json(fails_path, [])
    retry_reason = os.environ.get("RETRY_AFTER_FIX", "").strip()
    earlier = [f for f in fails if f["sha"] == sha and f["workflow_sha"] == wf_sha]
    if earlier and not retry_reason:
        f = earlier[-1]
        say(f"refused: run {f['run']} already failed on these commits ({f['why']}). Change the branch or the "
            "workflow first, or set RETRY_AFTER_FIX=\"<what changed outside git>\".")
        return 3

    if os.environ.get("DRY_RUN"):
        if backend in ("auto", "gh"):
            hist = history(sdir)
            for runner in (ARM, INTEL):
                print_limits(limits_for(hist, runner), runner)
            say(f"GH history: {len(hist)} successful runs")
        has_cm = branch_has_file(branch, "codemagic.yaml")
        try:
            app_id_ok = bool(resolve_codemagic_app_id())
        except RuntimeError:
            app_id_ok = False
        token_ok = False
        try:
            cm_mod = load_codemagic()
            token_ok = bool(cm_mod.get_api_token())
        except Exception:
            token_ok = False
        say(
            f"Codemagic readiness: codemagic.yaml on origin/{branch} = {'yes' if has_cm else 'NO'}; "
            f"app_id = {'yes' if app_id_ok else 'NO'}; token = {'yes' if token_ok else 'NO'}; "
            f"workflow = {CODEMAGIC_WORKFLOW_ID}, version_tag = {version_tag or '?'}"
        )
        if backend == "codemagic" and (not has_cm or not app_id_ok):
            return 2
        say("dry run: nothing dispatched")
        return 0

    args = {"branch": branch, "workflow_ref": workflow_ref, "publish": publish, "subtitle": short.strip(),
            "notes": notes}

    def _run_cm_fallback(reason_msg):
        if reason_msg:
            say(reason_msg)
        rc, bid, cm_reason = run_codemagic_backend(args, sha, version_tag)
        if rc == 1 and cm_reason not in ("queue_timeout",):
            _record_failure(fails_path, fails, sha, wf_sha, bid, cm_reason, retry_reason, backend="codemagic")
        return rc

    if backend == "codemagic":
        return _run_cm_fallback("")

    hist = history(sdir)
    queue_or_cap_skipped, nobottle_on, retried = set(), set(), False
    runner = ARM
    while True:
        limits = limits_for(hist, runner)
        print_limits(limits, runner)
        rid = dispatch(args, runner)
        say(f"run {rid} on {runner}: https://github.com/{REPO}/actions/runs/{rid}")
        other = INTEL if runner == ARM else ARM
        if not wait_for_runner(rid, runner, queue_limit):
            queue_or_cap_skipped.add(runner)
            if other in nobottle_on:
                if backend == "auto":
                    return _run_cm_fallback(
                        f"brew would compile on {other}, and no {runner} runner came in {queue_limit} s: "
                        "falling back to Codemagic mac_mini_m2"
                    )
                say(f"brew would compile on {other}, and no {runner} runner came in {queue_limit} s: update "
                    "scripts/ci/install-tools.sh and tell the owner")
                return 1
            if other in queue_or_cap_skipped:
                if backend == "auto":
                    return _run_cm_fallback(
                        "no GitHub Actions runner of either kind picked the job up: falling back to Codemagic mac_mini_m2"
                    )
                say("no runner of either kind picked the job up; try again later")
                return 4
            runner = other
            continue
        result, _ = watch(rid, limits)
        if result == "success":
            break
        if result == "capacity":
            queue_or_cap_skipped.add(runner)
            if other not in queue_or_cap_skipped and other not in nobottle_on:
                say(f"GitHub Actions runner capacity failure on {runner}: trying {other}")
                runner = other
                continue
            if backend == "auto":
                return _run_cm_fallback(
                    "GitHub Actions macOS pools unavailable (capacity/queue): falling back to Codemagic mac_mini_m2"
                )
            say("GitHub Actions runner capacity failure on both pools; try again later")
            return 4
        if result == "nobottle":
            nobottle_on.add(runner)
            if other in nobottle_on:
                if backend == "auto":
                    return _run_cm_fallback(
                        "brew would compile on both GitHub runners: falling back to Codemagic mac_mini_m2"
                    )
                say("brew would compile on both runners: update scripts/ci/install-tools.sh and tell the owner")
                return 1
            if other in queue_or_cap_skipped:
                if backend == "auto":
                    return _run_cm_fallback(
                        f"brew would compile on {runner}, and {other} was skipped for queue/capacity: "
                        "falling back to Codemagic mac_mini_m2"
                    )
                say(f"brew would compile on {runner}, and {other} was skipped for its queue: update "
                    "scripts/ci/install-tools.sh and tell the owner (no retry without a change)")
                _record_failure(fails_path, fails, sha, wf_sha, rid, f"nobottle on {runner}", retry_reason, backend="gh")
                return 1
            say(f"brew would compile on {runner}: trying {other}")
            runner = other
            continue
        if result == "transient" and not retried:
            retried = True
            say(f"run {rid}: transient error, one automatic retry on {runner}")
            continue
        _record_failure(fails_path, fails, sha, wf_sha, rid, result, retry_reason, backend="gh")
        say(f"run {rid} {result}: read the lines above; fix the cause before building again")
        return 1

    say(f"run {rid} built on {runner}")
    if not publish:
        say("PUBLISH=false: built and checked, nothing published")
        return 0
    return wait_publish(rid, sha)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except RuntimeError as exc:
        say(f"error: {exc}")
        sys.exit(1)
