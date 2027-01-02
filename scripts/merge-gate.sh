#!/bin/sh
# Refuses a merge while GitHub's newest finished "Checks" run of a pull request is red: main is then likely broken,
# and each further merge hides it (14 in a row on 2026-12-24).
#
#   scripts/merge-gate.sh [<pull request>...]   # exit 0: merge. Exit 1: do not, with the reason on stderr
#
# A pull request whose own newest finished run passed may merge, since it may be the repair. Runs from forks do not count
# against others: anyone can make one fail. Call this in a script before it merges; .claude/hooks/merge-gate.py and
# softdev/.agents/hooks/merge_gate_check.py call it when an agent types the merge itself.
stop() {
    printf 'merge-gate: %s\n' "$1" >&2
    exit 1
}

repo="${MERGE_GATE_REPO:-My-Name-Is-Jeff/vitrine}"
gh_bin="${MERGE_GATE_GH:-gh}"
case "$repo" in *[!A-Za-z0-9_./-]*) stop "invalid repository name: $repo" ;; esac
repo_lc=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')
runs="repos/$repo/actions/workflows/checks.yml/runs?event=pull_request&per_page=50"
finished='select(.conclusion == "success" or .conclusion == "failure")'
export GH_PROMPT_DISABLED=1

# No title or branch name of a pull request is printed: others write those, and an agent reads this.
newest=$("$gh_bin" api "$runs" --jq "[.workflow_runs[] | select(((.head_repository.full_name // \"\") | ascii_downcase) == \"$repo_lc\") | $finished][0] | \"\(.conclusion) \(.html_url)\"" 2>/dev/null)
case $newest in
    success\ *) exit 0 ;;
    failure\ *) ;;
    null\ null) exit 0 ;;   # none of the newest has finished: not known to be red
    *) stop "could not read GitHub's checks, so this merge waits. Is gh logged in (gh auth status) and online? Everything but the merge can go on." ;;
esac
red="GitHub's newest finished check of a pull request failed: ${newest#* }"

[ $# -gt 0 ] || stop "$red. Repair that first. A pull request whose own check passed may merge: give its number."
for pull; do
    [ -n "$pull" ] || stop "$red. Repair that first. A pull request whose own check passed may merge: write its number out."
    head=$("$gh_bin" pr view -R "$repo" --json headRefOid --jq .headRefOid -- "$pull" 2>/dev/null)
    [ -n "$head" ] || stop "$red. Repair that first. (Could not read pull request $pull, which may merge if its own check passed.)"
    own=$("$gh_bin" api "$runs&head_sha=$head" --jq "[.workflow_runs[] | $finished][0].conclusion" 2>/dev/null)
    [ "$own" = success ] || stop "$red. Repair that first. Pull request $pull may merge once its own check has passed (now: ${own:-no result})."
done
