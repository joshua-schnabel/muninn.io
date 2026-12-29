#!/usr/bin/env bash
#
# Shared by security-update.sh and security-release-due.sh; sourced, not run.
#
# What counts as a finding is decided here, once: a RustSec advisory that
# reports a vulnerability in the lockfile (not "unmaintained", not a yanked
# crate), and a fixable critical or high finding of Trivy in the image. What
# deny.toml or .trivyignore.yaml suppresses never gets this far.
#
# Needs cargo-deny, jq, and gh with any token.

findings_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# crate_findings <Cargo.toml> <deny.toml>
# One line per finding: advisory, crate, version, and every identifier of the
# advisory joined by commas. Tab-separated and sorted.
#
# cargo-deny exits non-zero for findings and for failures alike, so completion
# is read from its summary line; a run without one stops the caller.
crate_findings() {
  local json
  json=$(mktemp)
  bash "$findings_dir/cargo-deny-retry.sh" --format json --locked --config "$2" \
    --manifest-path "$1" check advisories 2> "$json" >&2 || true
  if ! jq -e 'select(.type == "summary")' "$json" > /dev/null 2>&1; then
    echo "::error::cargo deny did not complete for $1" >&2
    rm -f "$json"
    return 1
  fi
  jq -r 'select(.type == "diagnostic" and .fields.code == "vulnerability" and .fields.severity == "error")
         | .fields | .advisory as $a | .graphs[].Krate
         | [$a.id, .name, .version, ([$a.id] + $a.aliases | join(","))] | @tsv' "$json" | sort -u \
    || { rm -f "$json"; return 1; }
  rm -f "$json"
}

# image_findings <trivy.json> [<class or type>]
# One line per finding: identifier, package, severity. An image in which Trivy
# recognised no operating system was not looked at, and that is not "clean".
image_findings() {
  if ! jq -e 'has("SchemaVersion")' "$1" > /dev/null 2>&1; then
    echo "::error::$1 is not a Trivy JSON report" >&2
    return 1
  fi
  if ! jq -e '.ArtifactType != "container_image" or (.Metadata.OS.Family // "") != ""' "$1" > /dev/null; then
    echo "::error::Trivy recognised no operating system in $1" >&2
    return 1
  fi
  jq -r --arg class "${2:-}" '.Results[]? | select($class == "" or .Class == $class or .Type == $class)
         | .Vulnerabilities[]? | [.VulnerabilityID, .PkgName, .Severity] | @tsv' "$1" | sort -u
}

# is_critical <identifier>...
# True if the GitHub Advisory Database calls one of them critical. An
# identifier it does not know is not critical; a lookup that fails stops the
# caller (exit code 2), because "could not ask" is not "not critical".
is_critical() {
  local id path answer
  for id in "$@"; do
    case $id in
      GHSA-*) path="advisories/$id" ;;
      CVE-*)  path="advisories?cve_id=$id" ;;
      *) continue ;;
    esac
    if ! [[ $id =~ ^[A-Za-z0-9-]+$ ]]; then continue; fi
    if ! answer=$(gh api "$path" --jq 'if type == "array" then .[].severity else .severity end' 2>&1); then
      if [[ $answer == *"HTTP 404"* ]]; then continue; fi
      echo "::error::could not look up the severity of a finding" >&2
      return 2
    fi
    if grep -qx critical <<< "$answer"; then return 0; fi
  done
  return 1
}

# any_critical <file>
# The same question for lines of image_findings, where Trivy's own severity
# counts too. Same exit codes.
any_critical() {
  local id severity rc
  while IFS=$'\t' read -r id _ severity; do
    [ -n "$id" ] || continue
    if [ "$severity" = CRITICAL ]; then return 0; fi
    rc=0
    is_critical "$id" || rc=$?
    if [ "$rc" != 1 ]; then return "$rc"; fi
  done < "$1"
  return 1
}
