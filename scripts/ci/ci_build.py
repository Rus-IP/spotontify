#!/usr/bin/env python3
"""Dispatch build-ipa.yml, hold every step to a limit taken from recent runs, and wait for the Feather publish.

Run through scripts/ci/build.sh (it only finds python3 and execs this file):

    scripts/ci/build.sh <branch> "<short title>" "<what changed>"

Environment:
    PUBLISH=false       build and check the IPA, publish nothing (the test path for workflow or script changes)
    QUEUE_LIMIT=120     seconds a runner may take to pick the job up before the next runner kind is tried
    WORKFLOW_REF=main   branch whose build-ipa.yml runs (a CI branch under test; the cache stays main's)
    RETRY_AFTER_FIX=".." the same commits failed before: say what changed outside git (a secret, the Drive file)
    DRY_RUN=1           preflight, notes and step limits only; dispatches nothing

What it does:
- Preflight: the branch exists on origin; lists branches not in dev and leftover tmp/ or test/ branches.
- Card: the build branch is the Feather card (dev -> "Spotify · Dev"); the short title goes to the subtitle; for
  dev, the branches merged into dev beyond main are listed in the notes under the owner's text.
- Runners: ARM macos-15 first; no runner within QUEUE_LIMIT -> cancel, macos-15-intel. If brew would compile on
  a runner (install-tools.sh exit 3), the other runner is tried once; if Intel fails that way after ARM was only
  skipped for its queue, it stops: install-tools.sh needs an update, and the owner is told.
- Step limits: for each step, the mean of its time in the last 5 successful runs on the same runner, leaving out
  samples over 3x the median of those 5: limit = max(3*mean, mean + 2 min). 3-4 runs: the same formula; 1-2 runs:
  max(4*max, max + 5 min); none on this runner but >= 3 on the other: the other runner's mean x 1.5, then the
  formula; none at all: the workflow's ceilings. Limits round up to a minute and never exceed the ceiling.
- A step past its limit: the run is cancelled, and once it has ended the step's first and last 40 lines are
  printed. Any failed step: the same print. The agent does not cancel, rerun or edit before reading it.
- No blind reruns: a failure is recorded against the branch commit and the workflow commit; the same pair is
  not dispatched again (RETRY_AFTER_FIX overrides, naming what changed). A transient error (lost runner,
  network, "Set up job") is retried once by itself.
- SIGTERM, SIGINT or SIGHUP (a `timeout` around this script, the session ending): the active run is cancelled.
- Publish: feather-repo's publish.yml run is found by its title "publish vitrine <sha>" (older runs: by the
  PUBLISHED line), held to its own limit from the last 5 successful publishes, and its PUBLISHED line printed.

Exit codes: 0 built (and published); 1 failed (the cause is printed); 2 usage or preflight; 3 a rerun refused;
4 no runner picked the job up; 143 stopped by a signal.

By hand, only if this script itself is broken (agents are blocked from it by the guard-cmd hook):
    gh workflow run build-ipa.yml -R Rus-IP/spotontify --ref main -f ref=<branch> -f runner=macos-15 \\
      -f subtitle="<short>" -f notes="<what changed>"
"""
from __future__ import annotations

import json
import math
import os
import re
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
NOBOTTLE = re.compile(r"Homebrew has no .* bottle.*")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")

ACTIVE = {"repo": None, "run": None}  # what a signal cancels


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
    """success | nobottle | transient | failed"""
    if conclusion == "success":
        return "success"
    if step == "Install tools" and NOBOTTLE.search(log_text or ""):
        return "nobottle"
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
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc) if s else None


# ---------- GitHub and git ----------

def sh(args, check=True, quiet=False):
    p = subprocess.run(args, capture_output=True, text=True)
    if check and p.returncode != 0:
        if not quiet:
            sys.stderr.write(p.stderr)
        raise RuntimeError(f"{' '.join(args[:4])}… failed ({p.returncode})")
    return p.stdout


def gh_json(args, check=True):
    out = sh(["gh"] + args, check=check)
    return json.loads(out) if out.strip() else None


def say(msg):
    print(f"[{datetime.now(timezone.utc).strftime('%H:%M:%S')}] {msg}", flush=True)


def run_jobs(repo, run_id):
    d = gh_json(["api", f"repos/{repo}/actions/runs/{run_id}/jobs"])
    return (d or {}).get("jobs") or []


def run_info(repo, run_id):
    return gh_json(["api", f"repos/{repo}/actions/runs/{run_id}"])


def cancel(repo, run_id, wait=True):
    sh(["gh", "run", "cancel", str(run_id), "-R", repo], check=False)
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
    out = sh(["gh", "run", "view", str(run_id), "-R", REPO, "--log", "--job", str(job_id)], check=False, quiet=True)
    rows = [l.split("\t", 2) for l in out.splitlines()]
    mine = [r[2] for r in rows if len(r) == 3 and r[1] == step_name]
    whole = [r[2] if len(r) == 3 else "\t".join(r) for r in rows]
    # Strip the runner's timestamp prefix.
    strip = lambda ls: [re.sub(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ", "", l) for l in ls]
    return strip(mine) if mine else strip(whole), bool(mine)


def print_step(run_id, job_id, step_name, why):
    lines, exact = step_log(run_id, job_id, step_name)
    say(f"{why}. Step \"{step_name}\"{'' if exact else ' (whole job log: the step has no lines of its own)'}, "
        f"first and last {HEAD_TAIL} lines:")
    for l in head_tail(lines):
        print("    " + l)
    print(f"    (full log: gh run view {run_id} -R {REPO} --log --job {job_id})", flush=True)
    return "\n".join(lines)


# ---------- one run ----------

def find_new_run(before, since):
    for _ in range(45):
        runs = gh_json(["run", "list", "-R", REPO, "-w", WORKFLOW, "-L", "10",
                        "--json", "databaseId,createdAt,event"]) or []
        fresh = [r for r in runs if str(r["databaseId"]) not in before and r.get("event") == "workflow_dispatch"
                 and parse_ts(r["createdAt"]) >= since]
        if fresh:
            return str(min(fresh, key=lambda r: r["createdAt"])["databaseId"])
        time.sleep(2)
    raise RuntimeError("the dispatched run did not appear")


def dispatch(args, runner):
    before = {str(r["databaseId"]) for r in gh_json(["run", "list", "-R", REPO, "-w", WORKFLOW, "-L", "10",
                                                      "--json", "databaseId"]) or []}
    since = datetime.now(timezone.utc).replace(microsecond=0)
    time.sleep(1)
    cmd = ["gh", "workflow", "run", WORKFLOW, "-R", REPO, "--ref", args["workflow_ref"],
           "-f", f"ref={args['branch']}", "-f", "upload_method=artifacts", "-f", f"runner={runner}",
           "-f", f"publish={'true' if args['publish'] else 'false'}",
           "-f", f"subtitle={args['subtitle']}", "-f", f"notes={args['notes']}"]
    sh(cmd)
    rid = find_new_run(before, since)
    ACTIVE.update(repo=REPO, run=rid)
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


def watch(rid, limits):
    """success | nobottle | transient | failed | overrun, plus the failed step's log text."""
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
            if not job:
                say(f"run {rid} ended {info.get('conclusion')} before any job started (workflow error?): "
                    f"gh run view {rid} -R {REPO}")
                return "failed", ""
            name = failed[1]["name"] if failed else "?"
            text = print_step(rid, job["id"], name, f"run {rid} ended {info.get('conclusion')}")
            return classify(name, text, info.get("conclusion")), text
        now = datetime.now(timezone.utc)
        for key, s in zip(keys, steps):
            if s.get("status") != "in_progress" or not s.get("started_at"):
                continue
            limit, how = limits.get(key) or (ceiling_for(key), "ceiling")
            took = (now - parse_ts(s["started_at"])).total_seconds()
            if took > limit:
                say(f"step \"{s['name']}\" at {int(took)} s, over its {limit // 60} min limit ({how}): "
                    f"cancelling run {rid}")
                cancel(REPO, rid)
                ACTIVE.update(run=None)
                text = print_step(rid, job["id"], s["name"], f"run {rid} cancelled")
                return "overrun", text
        time.sleep(30)


# ---------- publish ----------

def publish_limit():
    runs = gh_json(["run", "list", "-R", FEATHER, "-w", "publish.yml", "--status", "success", "-L", "20",
                    "--json", "displayTitle,createdAt,updatedAt"]) or []
    own = [r for r in runs if r.get("displayTitle", "").startswith(f"publish {APP} ")]
    pool = own if len(own) >= 3 else runs
    secs = [(parse_ts(r["updatedAt"]) - parse_ts(r["createdAt"])).total_seconds() for r in pool]
    return step_limit(secs, [], PUBLISH_CEILING_MIN * 60)


def find_publish(sha, since):
    """The publish.yml run of this build: by title, or (publish.yml before run-name) by its PUBLISHED line."""
    checked = set()
    deadline = time.time() + 300
    while time.time() < deadline:
        runs = gh_json(["run", "list", "-R", FEATHER, "-w", "publish.yml", "-L", "10",
                        "--json", "databaseId,displayTitle,createdAt,status"]) or []
        for r in runs:
            if parse_ts(r["createdAt"]) < since:
                continue
            title = r.get("displayTitle", "")
            m = re.match(rf"publish {APP} (\w+)$", title)
            if m and sha.startswith(m.group(1)):
                return str(r["databaseId"])
            if not title.startswith("publish ") and r["status"] == "completed" and r["databaseId"] not in checked:
                checked.add(r["databaseId"])
                log = sh(["gh", "run", "view", str(r["databaseId"]), "-R", FEATHER, "--log"], check=False, quiet=True)
                line = next((l for l in log.splitlines() if f"PUBLISHED app={APP} " in l), "")
                if line and (f"sha={sha[:7]}" in line or sha[:7] in line):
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
    ACTIVE.update(repo=FEATHER, run=pid)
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
    log = sh(["gh", "run", "view", pid, "-R", FEATHER, "--log"], check=False, quiet=True)
    line = next((l for l in log.splitlines() if "PUBLISHED app=" in l), "")
    if info.get("conclusion") != "success" or not line:
        lines = [re.sub(r"^[^\t]*\t[^\t]*\t\S+ ", "", l) for l in log.splitlines()]
        say(f"publish run {pid} ended {info.get('conclusion')}; first and last {HEAD_TAIL} lines:")
        for l in head_tail(lines):
            print("    " + l)
        return 1
    print(line[line.index("PUBLISHED app="):], flush=True)
    return 0


# ---------- main ----------

def on_signal(signum, _frame):
    rid, repo = ACTIVE.get("run"), ACTIVE.get("repo")
    if rid:
        say(f"stopped by signal {signum}: cancelling run {rid}")
        cancel(repo, rid, wait=False)
    sys.exit(143)


def preflight(branch):
    sh(["git", "fetch", "-q", "--prune", "origin"])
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


def main(argv):
    if len(argv) != 3 or not all(a.strip() for a in argv):
        print(__doc__.split("Environment:")[0].strip(), file=sys.stderr)
        return 2
    branch, short, what = argv
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, on_signal)
    os.chdir(sh(["git", "rev-parse", "--show-toplevel"]).strip())
    publish = os.environ.get("PUBLISH", "true").lower() not in ("false", "0", "no")
    queue_limit = int(os.environ.get("QUEUE_LIMIT", "120"))
    workflow_ref = os.environ.get("WORKFLOW_REF", "main")
    sha = preflight(branch)
    wf_sha = sh(["git", "rev-parse", f"origin/{workflow_ref}"]).strip()
    notes = what.strip()
    if branch == "dev":
        subjects = sh(["git", "log", "--merges", "--reverse", "--format=%s", "origin/main..origin/dev"]).splitlines()
        notes = dev_notes(what, merged_branches(subjects))
    say(f"building {branch} {sha[:7]} with {workflow_ref}'s workflow {wf_sha[:7]}; "
        f"card: {branch}; publish: {'yes' if publish else 'no'}")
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

    hist = history(sdir)
    if os.environ.get("DRY_RUN"):
        for runner in (ARM, INTEL):
            print_limits(limits_for(hist, runner), runner)
        say(f"dry run: nothing dispatched ({len(hist)} successful runs in the history)")
        return 0

    args = {"branch": branch, "workflow_ref": workflow_ref, "publish": publish, "subtitle": short.strip(),
            "notes": notes}
    queue_skipped, nobottle_on, retried = set(), set(), False
    runner = ARM
    while True:
        limits = limits_for(hist, runner)
        print_limits(limits, runner)
        rid = dispatch(args, runner)
        say(f"run {rid} on {runner}: https://github.com/{REPO}/actions/runs/{rid}")
        other = INTEL if runner == ARM else ARM
        if not wait_for_runner(rid, runner, queue_limit):
            queue_skipped.add(runner)
            if other in nobottle_on:
                say(f"brew would compile on {other}, and no {runner} runner came in {queue_limit} s: update "
                    "scripts/ci/install-tools.sh and tell the owner")
                return 1
            if other in queue_skipped:
                say("no runner of either kind picked the job up; try again later")
                return 4
            runner = other
            continue
        result, _ = watch(rid, limits)
        if result == "success":
            break
        if result == "nobottle":
            nobottle_on.add(runner)
            if other in nobottle_on:
                say("brew would compile on both runners: update scripts/ci/install-tools.sh and tell the owner")
                return 1
            if other in queue_skipped:
                say(f"brew would compile on {runner}, and {other} was skipped for its queue: update "
                    "scripts/ci/install-tools.sh and tell the owner (no retry without a change)")
                fails.append({"sha": sha, "workflow_sha": wf_sha, "run": rid, "why": f"nobottle on {runner}"})
                save_json(fails_path, fails)
                return 1
            say(f"brew would compile on {runner}: trying {other}")
            runner = other
            continue
        if result == "transient" and not retried:
            retried = True
            say(f"run {rid}: transient error, one automatic retry on {runner}")
            continue
        fails.append({"sha": sha, "workflow_sha": wf_sha, "run": rid, "why": result,
                      "retry_after_fix": retry_reason, "at": datetime.now(timezone.utc).isoformat()})
        save_json(fails_path, fails)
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
