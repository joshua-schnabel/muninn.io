#!/usr/bin/env bash
#
# Fail only on RustSec advisories that this tree introduces.
#
# `cargo deny check advisories` judges the whole graph, so once an advisory
# lands on a crate that `dev` already carries, every pull request into `dev`
# fails — the ones that have nothing to do with it, and the update that would
# fix it if the fix is a transitive crate Dependabot does not propose. That
# held every update off `dev` for weeks more than once: `h2`
# (RUSTSEC-2026-0258) in the autumn of 2026, `chrono` and `url` in November.
#
# This script runs the same check on two trees — the one under test and a base
# — and fails only on findings the base does not have. What is already on the
# base is printed as a warning; advisories.yml reports it every day until it is
# gone, and that is where a human picks it up.
#
# A finding is keyed by its advisory ID, so moving a crate from one affected
# version to another is not "new". A finding without an advisory (a yanked
# crate) is keyed by crate and version.
#
# Fail-closed: a run that does not complete — no summary line, which is what an
# advisory-DB fetch failure or a resolution error looks like — fails the
# script, whichever tree it was for.
#
# Usage: scripts/deny-new-advisories.sh <base-manifest-path> [<check option>...]
#   Run from the root of the tree under test. Both trees are judged by this
#   tree's deny.toml, so a suppression added here applies to both sides. Extra
#   options go to `cargo deny check` on both runs, e.g. `-D yanked`.
# Needs: cargo-deny, jq, and cargo-deny-retry.sh next to this script.

set -euo pipefail

base_manifest="${1:?usage: $0 <base-manifest-path> [<check option>...]}"
shift
config="$PWD/deny.toml"
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Writes the keys of every error-level finding to $2.keys. cargo-deny writes
# its JSON lines to stderr; its exit code is non-zero both for findings and for
# failures, so completion is read from the summary line instead.
findings() {
  local manifest=$1 out=$2
  shift 2
  # Through the retry wrapper, which starts a hung attempt again; its notices
  # go to stdout, so $out.json holds cargo-deny's JSON alone.
  bash "$here/cargo-deny-retry.sh" --format json --locked --config "$config" \
    --manifest-path "$manifest" check "$@" advisories 2> "$out.json" || true
  if ! jq -e 'select(.type == "summary")' "$out.json" > /dev/null 2>&1; then
    echo "::error::cargo deny did not complete for $manifest"
    grep -v '^{' "$out.json" >&2 || true
    exit 1
  fi
  jq -r 'select(.type == "diagnostic" and .fields.severity == "error")
         | .fields
         | if .advisory then .advisory.id
           else "\(.code) \(.graphs[0].Krate.name)@\(.graphs[0].Krate.version)" end' \
    "$out.json" | sort -u > "$out.keys"
}

findings Cargo.toml "$work/head" "$@"
findings "$base_manifest" "$work/base" "$@"

new=$(comm -23 "$work/head.keys" "$work/base.keys")
old=$(comm -12 "$work/head.keys" "$work/base.keys")

while read -r key; do
  [ -n "$key" ] || continue
  echo "::warning::$key is already on the base; not introduced here (advisories.yml reports it)"
done <<< "$old"

if [ -n "$new" ]; then
  while read -r key; do
    echo "::error::$key is introduced by this change"
  done <<< "$new"
  # The full report, for the reasoning cargo-deny attaches to each finding.
  cargo deny --locked --config "$config" check "$@" advisories || true
  exit 1
fi

echo "No advisory introduced: $(wc -l < "$work/head.keys") on this tree, all also on the base."
