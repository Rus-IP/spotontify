#!/usr/bin/env bash
# Dispatch build-ipa.yml on the ARM runner first, fall back to Intel, and wait for the result.
#
#   scripts/ci/build.sh <ref> <track> "<track title>" "<notes>"
#
# - ARM (macos-15) first. If its job has not started in QUEUE_LIMIT seconds (default 600), the run is cancelled
#   and dispatched again on macos-15-intel.
# - If Install tools fails because brew would compile something (scripts/ci/install-tools.sh names it in the
#   log), the build is dispatched once on the other runner. Both failing stops with the formulae named: then the
#   pinned binaries or the tool list in install-tools.sh need an update, not a retry.
# - Any other failure stops at once and prints the failed step.
# Prints the PUBLISHED line of feather-repo's publish.yml at the end.
set -euo pipefail

REF="${1:?ref}" TRACK="${2:?track}" TITLE="${3:?track title}" NOTES="${4:?notes}"
REPO=Rus-IP/spotontify
# The input IPA's link stays out of this public repo: from $IPA_URL, else from the local .agents/rules/build.md.
IPA_URL="${IPA_URL:-$(grep -o 'https://drive\.usercontent\.google\.com/download?id=[^"]*' "$(git rev-parse --show-toplevel)/.agents/rules/build.md" 2>/dev/null | head -1)}"
[ -n "$IPA_URL" ] || { echo "no input IPA link: set IPA_URL or keep it in .agents/rules/build.md" >&2; exit 1; }
QUEUE_LIMIT="${QUEUE_LIMIT:-600}"

say() { echo "[$(date -u +%H:%M:%S)] $*"; }

dispatch() { # runner -> run id
  local before; before="$(gh run list -R "$REPO" -w build-ipa.yml -L 1 --json databaseId --jq '.[0].databaseId // 0')"
  gh workflow run build-ipa.yml -R "$REPO" --ref main -f ref="$REF" -f ipa_url="$IPA_URL" \
    -f upload_method=artifacts -f runner="$1" -f track="$TRACK" -f track_title="$TITLE" -f notes="$NOTES" >/dev/null
  local id
  for _ in $(seq 1 30); do
    id="$(gh run list -R "$REPO" -w build-ipa.yml -L 1 --json databaseId --jq '.[0].databaseId // 0')"
    [ "$id" != "$before" ] && { echo "$id"; return; }
    sleep 2
  done
  echo "::error::the dispatched run did not appear" >&2; exit 1
}

job_started() { # run id -> 0 when a runner picked the job up
  [ "$(gh run view "$1" -R "$REPO" --json jobs --jq '[.jobs[]|select(.status!="queued")]|length')" -gt 0 ]
}

run_on() { # runner -> prints run id; returns 10 when no runner started in time
  local id t=0; id="$(dispatch "$1")"
  say "run $id on $1, waiting for a runner" >&2
  until job_started "$id"; do
    if [ "$t" -ge "$QUEUE_LIMIT" ]; then
      gh run cancel "$id" -R "$REPO" >/dev/null || true
      say "no $1 runner in $((QUEUE_LIMIT / 60)) min, run $id cancelled" >&2
      return 10
    fi
    sleep 20; t=$((t + 20))
  done
  echo "$id"
}

result() { # run id -> success | nobottle | failed:<step>
  gh run watch "$1" -R "$REPO" --exit-status >/dev/null 2>&1 && { echo success; return; }
  local step; step="$(gh run view "$1" -R "$REPO" --json jobs --jq '[.jobs[].steps[]|select(.conclusion=="failure")|.name][0] // "?"')"
  if [ "$step" = "Install tools" ] && gh run view "$1" -R "$REPO" --log-failed 2>/dev/null | grep -q 'Homebrew has no .* bottle'; then
    gh run view "$1" -R "$REPO" --log-failed | grep -o 'Homebrew has no .*' | head -1 >&2
    echo nobottle
  else
    echo "failed:$step"
  fi
}

tried=()
runner=macos-15
while :; do
  tried+=("$runner")
  other=$([ "$runner" = macos-15 ] && echo macos-15-intel || echo macos-15)
  if ! id="$(run_on "$runner")"; then
    [[ " ${tried[*]} " == *" $other "* ]] && { say "no runner of either kind started; try again later"; exit 1; }
    runner=$other; continue
  fi
  r="$(result "$id")"
  case "$r" in
    success) break ;;
    nobottle)
      [[ " ${tried[*]} " == *" $other "* ]] && { say "brew would compile on both runners: update scripts/ci/install-tools.sh"; exit 1; }
      say "run $id: brew would compile on $runner, trying $other"; runner=$other ;;
    *) say "run $id failed at step: ${r#failed:}"; exit 1 ;;
  esac
done

say "run $id built on $runner; waiting for publish.yml"
for _ in $(seq 1 30); do
  pid="$(gh run list -R Rus-IP/feather-repo -w publish.yml -L 5 --json databaseId,createdAt \
    --jq "[.[]|select(.createdAt >= \"$(gh run view "$id" -R "$REPO" --json createdAt --jq .createdAt)\")][-1].databaseId // empty")"
  [ -n "$pid" ] && break; sleep 10
done
[ -n "${pid:-}" ] || { say "publish.yml did not start"; exit 1; }
gh run watch "$pid" -R Rus-IP/feather-repo --exit-status >/dev/null 2>&1 || { say "publish run $pid failed"; exit 1; }
gh run view "$pid" -R Rus-IP/feather-repo --log | grep -o 'PUBLISHED app=.*' | head -1
