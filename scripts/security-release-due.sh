#!/usr/bin/env bash
#
# Does `dev` fix a known vulnerability that the published release still has?
#
# Called by security-release.yml. If so, the patch release starts now instead
# of on Friday; scripts/auto-release-check.sh still decides whether `dev` may be
# released at all.
#
# Both sides are judged by the suppressions of `dev`: a finding accepted there
# is no reason to hurry.
#
# Usage: scripts/security-release-due.sh <checkout of main> <latest.json> <dev.json>
#   Run in a checkout of `dev`. The two reports are Trivy's, of `:latest` and
#   `:dev`, both with dev's .trivyignore.yaml. Writes due=true or due=false to
#   $GITHUB_OUTPUT.
# Needs: cargo-deny, jq.

set -euo pipefail

main=${1:?usage: security-release-due.sh <main> <latest.json> <dev.json>}
latest_report=${2:?usage: security-release-due.sh <main> <latest.json> <dev.json>}
dev_report=${3:?usage: security-release-due.sh <main> <latest.json> <dev.json>}
# shellcheck source=scripts/security-findings.sh
source "$(dirname "$0")/security-findings.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

crate_findings "$main/Cargo.toml" "$PWD/deny.toml" > "$work/a"
crate_findings Cargo.toml "$PWD/deny.toml" > "$work/b"
cut -f1,2 "$work/a" | sort -u > "$work/main.crates"
cut -f1,2 "$work/b" | sort -u > "$work/dev.crates"
image_findings "$latest_report" > "$work/c"
image_findings "$dev_report" > "$work/d"
cut -f1,2 "$work/c" | sort -u > "$work/latest.image"
cut -f1,2 "$work/d" | sort -u > "$work/dev.image"

fixed=$(( $(comm -23 "$work/main.crates" "$work/dev.crates" | wc -l) \
        + $(comm -23 "$work/latest.image" "$work/dev.image" | wc -l) ))
if [ "$fixed" -gt 0 ]; then due=true; else due=false; fi
echo "Findings in the release that dev no longer has: $fixed"
echo "due=$due" >> "${GITHUB_OUTPUT:-/dev/stdout}"
