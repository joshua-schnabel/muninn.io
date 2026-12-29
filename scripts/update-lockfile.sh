#!/usr/bin/env bash
#
# The weekly full `cargo update`: every crate in the graph to its newest
# release that is at least 48 hours old and builds on `rust-version`.
#
# The wait is Cargo's own. `registry.global-min-publish-age`, stable since
# Rust 1.100, makes the resolver pass over younger releases, which is what
# Dependabot's `cooldown` does for its updates. Until 2026-12 the pull request
# waited in the project instead, for three days.
#
# It is set here and not in .cargo/config.toml, because a developer's build
# and an update that must not wait should not inherit it.
#
# ── A crate locked early stays ────────────────────────────────────────────
# With a minimum age set, `cargo update` DOWNGRADES a locked crate that is
# younger: `syn` 3.0.12, out for 21 hours, went back to 3.0.10 in the first
# trial (2026-12-28, Cargo 1.100.1). A release is locked that early only on
# purpose — a fix for a critical vulnerability — and the weekly run would
# quietly take it out again. So every locked crate younger than the minimum
# age is left out of the update.
#
# Its age comes from the crates.io index, not from Cargo's log: with two
# versions of a crate locked, the log says "Removing" and "Adding" where it
# would otherwise say "Downgrading". A yanked release is not protected, so
# Cargo can still go back from one.
#
# Usage: scripts/update-lockfile.sh <log file>
#   Run at the workspace root. Rewrites Cargo.lock; the log file receives
#   Cargo's output for the result.

set -euo pipefail

log=${1:?usage: update-lockfile.sh <log file>}

export CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE="48 hours"
# The newest release that builds on `rust-version`, not the newest outright;
# see the MSRV note in lockfile-maintenance.yml.
export CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS=fallback
# The toolchain action sets `always`, and colour codes would hide the lines
# the pull request takes out of the log.
export CARGO_TERM_COLOR=never

# An older Cargo ignores the setting without a word, and the wait with it.
version=$(cargo --version)
if ! [[ $version =~ ^cargo\ ([0-9]+)\.([0-9]+)\. ]] \
   || [ "$(( BASH_REMATCH[1] * 1000 + BASH_REMATCH[2] ))" -lt 1100 ]; then
  echo "::error::this needs Cargo 1.100 or newer for the minimum release age, found: $version" >&2
  exit 1
fi

# Every crate from a registry, as "name<tab>version". Workspace members have no
# `source` line and are not Cargo's to update.
crates() {
  awk '/^\[\[package\]\]/ { name = ""; version = "" }
       /^name = /    { name = $3;    gsub(/"/, "", name) }
       /^version = / { version = $3; gsub(/"/, "", version) }
       /^source = "(registry|sparse)\+/ { print name "\t" version }' Cargo.lock
}

# A crate's file in the index: 1/a, 2/ab, 3/a/abc, ab/cd/abcd…
index() {
  local n=${1,,} path
  case ${#n} in
    1) path=1/$n ;;
    2) path=2/$n ;;
    3) path=3/${n:0:1}/$n ;;
    *) path=${n:0:2}/${n:2:2}/$n ;;
  esac
  curl -fsS --max-time 30 --retry 3 "https://index.crates.io/$path"
}

limit=$(date -u -d '48 hours ago' +%Y-%m-%dT%H:%M:%SZ)
locked=$(crates)
update=()
held=()
while IFS=$'\t' read -r name version; do
  entry=$(index "$name")
  young=$(jq -r --arg v "$version" --arg limit "$limit" \
            'select(.vers == $v and (.yanked | not) and (.pubtime // "") > $limit) | .vers' <<< "$entry")
  if [ -n "$young" ]; then held+=("$name@$version"); else update+=("$name@$version"); fi
done <<< "$locked"

# --verbose for the crates that did not move: without it Cargo reports them as
# a count, and the ones the floor holds back stay invisible.
status=0
if [ "${#held[@]}" -eq 0 ]; then
  cargo update --verbose > "$log" 2>&1 || status=$?
else
  echo "Locked and younger than 48 hours, left alone: ${held[*]}"
  if [ "${#update[@]}" -eq 0 ]; then
    echo "Nothing else to update." | tee "$log"
    exit 0
  fi
  cargo update --verbose "${update[@]}" > "$log" 2>&1 || status=$?
fi
cat "$log"
exit "$status"
