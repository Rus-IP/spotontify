#!/usr/bin/env bash
# Build a branch in CI and publish it to the owner's Feather repo: the only way agents start a Vitrine build.
#
#   scripts/ci/build.sh <branch> "<short title>" "<what changed>"
#   PUBLISH=false scripts/ci/build.sh <branch> "<short>" "<what>"     # build and check only
#
# Run it in the background under a deadline, e.g. `timeout 3600 scripts/ci/build.sh dev "…" "…"`: on SIGTERM it
# cancels its own run. Everything else (runners, step limits, logs on failure, no blind reruns, the publish
# wait) and the manual fallback are described at the top of ci_build.py beside this file.
set -euo pipefail
PY=/Library/Developer/CommandLineTools/usr/bin/python3
[ -x "$PY" ] || PY="$(command -v python3)"
exec "$PY" "$(cd "$(dirname "$0")" && pwd)/ci_build.py" "$@"
