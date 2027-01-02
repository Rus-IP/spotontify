#!/bin/sh
# Every check that needs neither Theos nor a phone, in one command: `make check`, and the checks job of
# .github/workflows/checks.yml. The rules they hold are listed in AGENTS.md, "Rules and what enforces them".
#   scripts/check.sh            the source checks and the C tests: scripts/tests, harness/tabbar/*-check.c, harness/lossless/anchor-ring.c,
#                               and on a Mac a compile with the iOS 26 SDK's headers (check-sdk.sh)
#   scripts/check.sh sources    the source checks alone, as tweak/Makefile runs them before every build
# `make check-harnesses` (scripts/check-harnesses.sh) is the other half, for a Mac with Theos.
cd "$(dirname "$0")/.." || exit 1
status=0

sh scripts/check-layers.sh tweak/Sources || status=1
sh scripts/check-traps.sh tweak/Sources || status=1
python3 scripts/check-settings.py tweak/Sources || status=1
python3 scripts/check-languages.py tweak/Sources || status=1
python3 scripts/check-mistakes.py tweak/Sources || status=1
[ "$1" = sources ] && exit $status
python3 scripts/check-diag-probes.py tweak/Sources || status=1
python3 scripts/check-upstream-agents.py
if [ -f ../.agents/hooks/check_rules_budget.py ]; then
    python3 ../.agents/hooks/check_rules_budget.py || status=1
fi
if [ -z "${CI:-}" ] && [ "${GITHUB_ACTIONS:-}" != "true" ]; then
    vg_common_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || git rev-parse --git-common-dir 2>/dev/null || true)
    case "$vg_common_dir" in
        /*) ;;
        "") ;;
        *) vg_common_dir=$(cd "$vg_common_dir" 2>/dev/null && pwd || true) ;;
    esac
    if [ -n "$vg_common_dir" ] && [ "$(basename "$vg_common_dir")" = ".git" ]; then
        vg_main_repo=$(dirname "$vg_common_dir")
    else
        vg_main_repo=$(pwd)
    fi
    vg_cfg=""
    for vg_cand in \
        ".agents/rules/visual-gate.json" \
        "$vg_main_repo/.agents/rules/visual-gate.json" \
        "$vg_main_repo/../.agents/projects/$(basename "$vg_main_repo")/rules/visual-gate.json"
    do
        if [ -f "$vg_cand" ]; then
            vg_cfg="$vg_cand"
            break
        fi
    done
    if [ -n "$vg_cfg" ]; then
        vg_meta=$(python3 - "$vg_cfg" <<'PYEOF'
import json, os, re, subprocess, sys

cfg_path = sys.argv[1]
try:
    with open(cfg_path, "r", encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"ERROR: visual-gate.json is corrupt or unreadable ({cfg_path}): {exc}", file=sys.stderr)
    sys.exit(2)

if (
    not isinstance(cfg, dict)
    or not isinstance(cfg.get("data_dir"), str) or not cfg["data_dir"].strip()
    or not isinstance(cfg.get("gate_cli"), str) or not cfg["gate_cli"].strip()
    or not isinstance(cfg.get("ui_paths"), list)
    or not all(isinstance(x, str) and x for x in cfg["ui_paths"])
):
    print(f"ERROR: visual-gate.json has invalid schema ({cfg_path})", file=sys.stderr)
    sys.exit(2)

excludes = cfg.get("ui_path_excludes", [])
if not isinstance(excludes, list) or not all(isinstance(x, str) for x in excludes):
    print(f"ERROR: visual-gate.json has invalid ui_path_excludes ({cfg_path})", file=sys.stderr)
    sys.exit(2)

data_dir = os.path.realpath(os.path.expanduser(cfg["data_dir"]))
gate_cli = os.path.realpath(os.path.expanduser(cfg["gate_cli"]))
state_path = os.path.join(data_dir, "gate_state.json")
gate_state = None
try:
    with open(state_path, "r", encoding="utf-8") as f:
        gate_state = json.load(f)
except FileNotFoundError:
    gate_state = {}
except (OSError, ValueError) as exc:
    print(f"ERROR: gate_state.json is corrupt or unreadable ({state_path}): {exc}", file=sys.stderr)
    sys.exit(2)

if not isinstance(gate_state, dict):
    print(f"ERROR: gate_state.json must be a JSON object ({state_path})", file=sys.stderr)
    sys.exit(2)

active_task = gate_state.get("active_task")
if active_task is not None and not isinstance(active_task, dict):
    print(f"ERROR: invalid active_task in gate_state.json ({state_path})", file=sys.stderr)
    sys.exit(2)
if active_task is not None and active_task.get("screen_keys") is not None and not isinstance(active_task.get("screen_keys"), list):
    print(f"ERROR: invalid active_task.screen_keys in gate_state.json ({state_path})", file=sys.stderr)
    sys.exit(2)

def git(*args):
    return subprocess.run(["git", "-c", "core.quotePath=false", *args], capture_output=True, text=True)

def git_ok(*args):
    return git(*args).returncode == 0

changed = set()
git_failed = False
for cmd in (
    ("diff", "--name-only"),
    ("diff", "--cached", "--name-only"),
    ("ls-files", "--others", "--exclude-standard"),
):
    p = git(*cmd)
    if p.returncode != 0:
        git_failed = True
    else:
        changed.update(line.strip() for line in p.stdout.splitlines() if line.strip())

branch_p = git("rev-parse", "--abbrev-ref", "HEAD")
if branch_p.returncode != 0:
    git_failed = True
branch = branch_p.stdout.strip() if branch_p.returncode == 0 else ""
base = None
if branch == "dev":
    last_sha = gate_state.get("last_verified_dev_sha")
    if isinstance(last_sha, str) and re.fullmatch(r"[0-9a-fA-F]{40}", last_sha) and git_ok("merge-base", "--is-ancestor", last_sha, "HEAD"):
        base = last_sha
    elif git_ok("rev-parse", "--verify", "--quiet", "origin/main^{commit}"):
        base = "origin/main"
    elif git_ok("rev-parse", "--verify", "--quiet", "main^{commit}"):
        base = "main"
else:
    if git_ok("rev-parse", "--verify", "--quiet", "origin/dev^{commit}"):
        base = "origin/dev"
    elif git_ok("rev-parse", "--verify", "--quiet", "dev^{commit}"):
        base = "dev"
    elif git_ok("rev-parse", "--verify", "--quiet", "origin/main^{commit}"):
        base = "origin/main"
    elif git_ok("rev-parse", "--verify", "--quiet", "main^{commit}"):
        base = "main"

if base:
    dp = git("diff", "--name-only", f"{base}...HEAD")
    if dp.returncode != 0:
        git_failed = True
    else:
        changed.update(line.strip() for line in dp.stdout.splitlines() if line.strip())

def is_ui(rel):
    norm = rel.replace("\\", "/").lstrip("./")
    if not any(norm == p.rstrip("/") or norm.startswith(p.rstrip("/") + "/") for p in cfg["ui_paths"]):
        return False
    for ex in excludes:
        ex_norm = ex.rstrip("/")
        if norm == ex_norm or norm.startswith(ex_norm + "/"):
            return False
    return True

ui_dirty = git_failed or any(is_ui(f) for f in changed)
gate_active = bool(active_task and active_task.get("screen_keys")) or os.environ.get("VISUAL_GATE_STRICT") == "1"

if ui_dirty and gate_active:
    print(f"RUN\t{data_dir}\t{gate_cli}")
else:
    print("SKIP")
PYEOF
        )
        vg_py_rc=$?
        if [ "$vg_py_rc" -ne 0 ]; then
            status=1
        else
            case "$vg_meta" in
                RUN*)
                    vg_data_dir=$(printf '%s\n' "$vg_meta" | cut -f2)
                    vg_cli=$(printf '%s\n' "$vg_meta" | cut -f3)
                    vg_node=$(command -v node 2>/dev/null || true)
                    if [ -z "$vg_node" ] && [ -x /usr/local/bin/node ]; then vg_node=/usr/local/bin/node; fi
                    if [ -z "$vg_node" ] && [ -x /opt/homebrew/bin/node ]; then vg_node=/opt/homebrew/bin/node; fi
                    if [ -z "$vg_node" ]; then
                        echo "ERROR: node not found for active Visual Gate check" >&2
                        status=1
                    elif [ ! -f "$vg_cli" ]; then
                        echo "ERROR: visual_gate.mjs not found: $vg_cli" >&2
                        status=1
                    else
                        "$vg_node" "$vg_cli" --data-dir "$vg_data_dir" check --stage g1 || status=1
                    fi
                    ;;
            esac
        fi
    fi
fi
python3 scripts/check-change.py || status=1
python3 scripts/tests/check-mistakes-test.py && echo "tests: scripts/tests/check-mistakes-test.py passed" || status=1
python3 scripts/tests/check-nullable-test.py && echo "tests: scripts/tests/check-nullable-test.py passed" || status=1
python3 harness/lossless/anchor.py --selftest || status=1
python3 scripts/tests/merge-gate.py || status=1

out=$(mktemp -d "${TMPDIR:-/tmp}/vitrine-check.XXXXXX") || exit 1
trap 'rm -rf "$out"' EXIT
if [ "$(uname)" = Darwin ] && [ -z "${SDKROOT:-}" ]; then
    sdk_path=$(xcrun --show-sdk-path 2>/dev/null || true)
    [ -n "$sdk_path" ] && export SDKROOT="$sdk_path"
fi
for test in scripts/tests/*.c harness/tabbar/*-check.c harness/lossless/anchor-ring.c; do
    if cc -std=gnu11 -O1 -Wall -Werror -I scripts/tests/shim -I tweak/Sources/Redesigned/Navbar -Wno-deprecated -Wno-unknown-pragmas -pthread -o "$out/test" "$test" -lm \
        && "$out/test"; then
        echo "tests: $test passed"
    else
        echo "tests: $test failed" >&2
        status=1
    fi
done
# Foundation is a Mac's.
if [ "$(uname)" = Darwin ]; then
    for name in SGLRU SGAsked; do
        test=scripts/tests/$(echo $name | tr A-Z a-z).m
        if clang -fobjc-arc -framework Foundation -DSG_ASK_AGAIN=0.2 -I tweak/Sources "$test" "tweak/Sources/Core/$name.m" -o "$out/$name" \
            && "$out/$name"; then
            echo "tests: $test passed"
        else
            echo "tests: $test failed" >&2
            status=1
        fi
    done
    if clang -fobjc-arc -framework Foundation -I tweak/Sources scripts/tests/sgalbumsound.m \
        tweak/Sources/Shared/AdBlock/Protobuf.m \
        tweak/Sources/Shared/SpotifyMetadata/SGExtendedMetadata.m \
        tweak/Sources/Shared/SpotifyMetadata/SGAlbumSoundParse.m -o "$out/SGAlbumSound" \
        && "$out/SGAlbumSound"; then
        echo "tests: scripts/tests/sgalbumsound.m passed"
    else
        echo "tests: scripts/tests/sgalbumsound.m failed" >&2
        status=1
    fi
    ./scripts/check-sdk.sh || status=1
fi
exit $status
