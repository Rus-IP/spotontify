#!/usr/bin/env bash
# Build a branch in CI (GitHub Actions with automatic Codemagic mac_mini_m2 fallback) and publish it to Feather:
# the only way agents start a Vitrine build.
#
#   scripts/ci/build.sh <branch> "<short title>" "<what changed>"
#   CI_BACKEND=codemagic scripts/ci/build.sh <branch> "<short>" "<what>"  # build directly on Codemagic
#   PUBLISH=false scripts/ci/build.sh <branch> "<short>" "<what>"         # build and check only
#
# Run it in the background under a deadline, e.g. `timeout 3600 scripts/ci/build.sh dev "…" "…"`: on SIGTERM it
# cancels its own GitHub Actions or Codemagic run. Everything else (backends, runners, step limits, logs on
# failure, no blind reruns, the publish wait) is described at the top of ci_build.py beside this file.
set -euo pipefail
PY=/Library/Developer/CommandLineTools/usr/bin/python3
[ -x "$PY" ] || PY="$(command -v python3)"
exec "$PY" "$(cd "$(dirname "$0")" && pwd)/ci_build.py" "$@"
