#!/usr/bin/env bash
#
# Fail only on Trivy findings that the image under test introduces.
#
# The blocking scan in ci.yml judges the whole image, so a fixable CVE in the
# distroless runtime that upstream has not rebuilt yet fails every pull request
# into `dev` — each crate bump included — until someone writes a suppression.
# This compares the blocking scan of the new image with the same scan of the
# image it replaces and fails only on what is new. What both carry is printed
# as a warning; the scheduled image scan reports it until it is gone.
#
# A finding is keyed by vulnerability ID and package, so the same CVE in a
# second package counts as new.
#
# Fail-closed: a head report that is not a Trivy report fails the script, and
# without a usable base report — the base scan failed, or there is no base to
# compare with — every finding is new, which is the strict gate.
#
# Usage: scripts/trivy-new-findings.sh <head.json> [<base.json>]
#   Both are `trivy --format json` reports. Needs: jq.

set -euo pipefail

head_report="${1:?usage: $0 <head.json> [<base.json>]}"
base_report="${2:-}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

keys() {
  jq -r '.Results[]?.Vulnerabilities[]?
         | "\(.VulnerabilityID) \(.PkgName) \(.InstalledVersion) \(.Severity) \(.FixedVersion)"' "$1" \
    | sort -u -k1,2
}

# Every Trivy JSON report carries SchemaVersion; an empty or truncated file
# would otherwise read as "no findings".
is_report() { jq -e 'has("SchemaVersion")' "$1" > /dev/null 2>&1; }

if ! is_report "$head_report"; then
  echo "::error::$head_report is not a Trivy JSON report"
  exit 1
fi
keys "$head_report" > "$work/head"
if [ -n "$base_report" ] && is_report "$base_report"; then
  keys "$base_report" > "$work/base"
else
  echo "::warning::no base report; every finding counts as introduced"
  : > "$work/base"
fi

# Compared on the first two fields only; the rest is for the message.
cut -d' ' -f1,2 "$work/base" > "$work/base.ids"
new=0
while read -r id pkg installed severity fixed; do
  [ -n "$id" ] || continue
  if grep -qxF "$id $pkg" "$work/base.ids"; then
    echo "::warning::$severity $id in $pkg $installed (fixed in $fixed) is already in the base image; not introduced here"
  else
    echo "::error::$severity $id in $pkg $installed (fixed in $fixed) is introduced by this change"
    new=1
  fi
done < "$work/head"

if [ "$new" -eq 0 ]; then
  echo "No fixable CRITICAL/HIGH finding introduced: $(wc -l < "$work/head") in this image, all also in the base."
fi
exit "$new"
