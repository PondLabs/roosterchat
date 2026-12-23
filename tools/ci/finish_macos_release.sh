#!/usr/bin/env bash
# Finishes a release whose macOS jobs got no machine (macos-retry.yml).
#
# GitHub is often short of macOS runners and cancels a job none took in 15
# minutes. ci.yml publishes Windows and Linux without them, but the Mac files
# only join the release, and the web app is only deployed, once somebody
# re-runs the failed jobs. This does both: it deploys the web app, then
# re-runs the jobs that never started until they have run.
#
#   finish_macos_release.sh <run id> [--dry-run]
#
# It leaves alone a run in which anything really failed (a job that started
# and did not pass), and stops when a newer push is making its own release.
# Needs gh, GH_TOKEN with actions: write, and GH_REPO.
set -euo pipefail

run=$1
dry=${2:-}
tries=${TRIES:-12}
pause=${PAUSE_SECONDS:-300}

act() {
  if [ "$dry" = --dry-run ]; then echo "would: gh $*"; else gh "$@"; fi
}

jobs() {
  gh api --paginate "repos/$GH_REPO/actions/runs/$run/jobs?per_page=100" --jq ".jobs[] | $1"
}

# Jobs that started and did not pass, and jobs no machine took.
failed() { jobs 'select(.conclusion == "failure" or .conclusion == "timed_out" or (.conclusion == "cancelled" and (.steps | length) > 0)) | .name'; }
never_started() { jobs 'select(.conclusion == "cancelled" and (.steps | length) == 0) | .name'; }

# A push since then has its own release: deploying main would put the web app
# ahead of it, and its run carries the Mac files anyway.
superseded() {
  local newest
  newest=$(gh run list --workflow ci.yml --branch main --limit 1 --json databaseId --jq '.[0].databaseId')
  [ "$newest" = "$run" ] && return 1
  echo "Run $newest is making a newer release: leaving this one."
}

if superseded; then exit 0; fi

if [ "$(jobs 'select(.name == "publish") | .conclusion')" = success ]; then
  echo "Windows and Linux are published: deploying the web app without waiting for macOS."
  act workflow run pages.yml --ref main
fi

for try in $(seq 1 "$tries"); do
  broken=$(failed)
  if [ -n "$broken" ]; then
    echo "::error::Not re-running, these failed: $(echo "$broken" | paste -sd, -)"
    exit 1
  fi
  waiting=$(never_started)
  if [ -z "$waiting" ]; then
    echo "Every job has run."
    exit 0
  fi
  if echo "$waiting" | grep -qvi macos; then
    echo "::error::Not re-running, no machine took a job that is not macOS's: $(echo "$waiting" | paste -sd, -)"
    exit 1
  fi
  if superseded; then exit 0; fi
  echo "Try $try of $tries: no machine took $(echo "$waiting" | paste -sd, -)."
  act run rerun "$run" --failed
  [ "$dry" = --dry-run ] && exit 0
  sleep "$pause"
  until [ "$(gh run view "$run" --json status --jq .status || true)" = completed ]; do sleep 60; done
done
echo "::error::No macOS machine after $tries tries. \"Re-run failed jobs\" on run $run finishes the release."
exit 1
