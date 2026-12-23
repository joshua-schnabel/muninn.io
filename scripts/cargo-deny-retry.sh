#!/usr/bin/env bash
#
# Run `cargo deny` and, if it hangs, run it again.
#
# Every `cargo deny check advisories` fetches the RustSec advisory database
# first, and there is no option that skips only that fetch (`--offline` also
# stops crate resolution). Twice in three days the fetch hung until cargo-deny
# gave up after five minutes: in `ci.yml` on `main` during the v1.1.7 release
# (2026-12-18), and in the base-tree comparison of the housekeeping PR
# huginn.io#183 that same evening, which then sat blocked for three days.
# Both times a rerun passed. A normal run finishes in seconds, so an attempt
# that runs past the limit is taken for a hung fetch, stopped and started
# again.
#
# Only a time-out is retried. Any other exit — findings, a broken config, a
# resolution error — is returned at once, so a real failure is never hidden
# behind a second attempt.
#
# A git killed mid-fetch can leave its lock files behind. Reproduced on a
# workstation where cargo-deny fetched with the git CLI: `.git/shallow.lock`
# stayed, and every later fetch of that clone failed at once with "File
# exists" — a retry that could only fail again. So after a time-out, and only
# then, lock files inside the advisory-database clones are removed; nothing
# runs against them at that point.
#
# Each attempt's stderr goes to its own file, and only the attempt that counts
# is passed on: a killed attempt can stop mid-line, and a caller that parses
# cargo-deny's JSON from stderr (deny-new-advisories.sh) must not see that.
#
# Usage: scripts/cargo-deny-retry.sh <cargo deny arguments>...
#   DENY_ATTEMPTS (default 3) and DENY_ATTEMPT_SECONDS (default 120) tune it.
#   Notices go to stdout. cargo-deny's stdout passes through; its stderr is
#   printed once the attempt that counts has ended, so `2> file` still
#   captures its JSON and nothing else.

set -uo pipefail

attempts=${DENY_ATTEMPTS:-3}
limit=${DENY_ATTEMPT_SECONDS:-120}
dbs="${CARGO_HOME:-$HOME/.cargo}/advisory-dbs"
err=$(mktemp)
trap 'rm -f "$err"' EXIT

for attempt in $(seq 1 "$attempts"); do
  # -k: a process that ignores TERM is killed ten seconds later, rather than
  # holding the step until the job's own time limit cancels it.
  timeout -k 10 "$limit" cargo deny "$@" 2> "$err"
  rc=$?
  if [ "$rc" -ne 124 ] && [ "$rc" -ne 137 ]; then
    cat "$err" >&2
    exit "$rc"
  fi
  echo "::warning::cargo deny did not finish within ${limit}s (attempt $attempt of $attempts) — usually a hung advisory-database fetch"
  find "$dbs" -path '*/.git/*' -name '*.lock' -type f -delete 2>/dev/null || true
  [ "$attempt" -lt "$attempts" ] && sleep 10
done

cat "$err" >&2
echo "::error::cargo deny did not finish in $attempts attempts of ${limit}s each"
exit 124
