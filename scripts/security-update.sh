#!/usr/bin/env bash
#
# Update what a known vulnerability affects, and nothing else.
#
# Called every 12 hours by security-updates.yml in a checkout of `dev`. It
# changes Cargo.lock, the Dockerfile's base image and binary-pins.env in place; the workflow
# turns that into a pull request.
#
# ── Crates ────────────────────────────────────────────────────────────────
# For each affected crate, two attempts:
#   1. the newest release that is at least 48 hours old;
#   2. only if that leaves the finding and the finding is critical: the newest
#      release of any age.
# In that order also for a critical one: if a settled release fixes it, there
# is no reason to take a fresh one. An attempt counts only if it clears a
# finding and brings no new one, and the second only if a finding it clears is
# critical; otherwise the lockfile goes back.
#
# ── Base image ────────────────────────────────────────────────────────────
# If the image has a finding in an operating-system package, and the same tag,
# rebuilt, no longer has it: the new digest, once it is 48 hours old, or at once
# if a finding it clears is critical. Docker Hub reports the last tag push.
# GCR reports when the manifest was uploaded, which can predate a tag move.
# Without a tag push time only a critical fix can move a Distroless pin.
# The compiler image does not ship. muninn's base comes from Docker Hub; the
# Distroless branch is the standard's.
#
# ── Telegraf ──────────────────────────────────────────────────────────────
# If the image has a finding in Telegraf: the same two attempts as for a crate,
# with releases of the same major version. Each candidate is downloaded, checked
# (binary-pins.sh) and scanned before it is taken.
#
# What it cannot fix — no release, or one that needs a manifest change — it
# leaves. advisories.yml and image-scan.yml stay
# red then, and the watchdog reports them the same day.
#
# Crates and versions are printed, never which vulnerability is meant.
#
# Usage: scripts/security-update.sh <trivy report of the dev image> <moved file>
#   <moved file> receives one line per change.
# Needs: cargo 1.100 or newer, cargo-deny, trivy, curl, jq, gh.

set -euo pipefail

report=${1:?usage: security-update.sh <trivy.json> <moved file>}
moved=${2:?usage: security-update.sh <trivy.json> <moved file>}
script_dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/security-findings.sh
source "$script_dir/security-findings.sh"

export CARGO_TERM_COLOR=never
# Never above `rust-version`; see lockfile-maintenance.yml.
export CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS=fallback
version=$(cargo --version)
if ! [[ $version =~ ^cargo\ ([0-9]+)\.([0-9]+)\. ]] \
   || [ "$(( BASH_REMATCH[1] * 1000 + BASH_REMATCH[2] ))" -lt 1100 ]; then
  echo "::error::this needs Cargo 1.100 or newer for the minimum release age, found: $version" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
: > "$moved"

# ── Crates ──────────────────────────────────────────────────────────────────
crate_findings Cargo.toml deny.toml > "$work/now"
# A finding is an advisory against a crate, whatever its version: moving to
# another affected release clears nothing.
keys() { cut -f1,2 "$1" | sort -u; }

# attempt <minimum age> <crate>
attempt() {
  local age=$1 crate=$2 specs ids rc=0
  mapfile -t specs < <(awk -F'\t' -v c="$crate" '$2 == c { print $2 "@" $3 }' "$work/now" | sort -u)
  # A previous update may already have fixed this transitive dependency.
  # With no package arguments Cargo would update the entire workspace.
  [ "${#specs[@]}" -gt 0 ] || return 0
  cp Cargo.lock "$work/lock"
  if CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE=$age cargo update "${specs[@]}" > "$work/log" 2>&1; then
    # `|| exit`: the caller's `||` switches `set -e` off in here.
    crate_findings Cargo.toml deny.toml > "$work/then" || exit 1
    keys "$work/now" > "$work/a"
    keys "$work/then" > "$work/b"
    comm -23 "$work/a" "$work/b" > "$work/gone"
    if [ "$age" = 0 ]; then
      # That a critical finding is left does not say this release fixes it.
      ids=$(awk -F'\t' 'NR == FNR { gone[$1 FS $2]; next } ($1 FS $2) in gone { print $4 }' \
              "$work/gone" "$work/now" | tr ',' '\n' | sort -u)
      # shellcheck disable=SC2086 # one identifier per word
      is_critical $ids || rc=$?
      if [ "$rc" -gt 1 ]; then exit 1; fi
    fi
    if [ "$rc" = 0 ] && [ -z "$(comm -13 "$work/a" "$work/b")" ] && [ -s "$work/gone" ]; then
      cp "$work/then" "$work/now"
      { grep -E '^ +(Updating|Adding|Removing|Downgrading) [^ ]+ v[0-9]' "$work/log" || true; } \
        | sed 's/^ *//' | tee -a "$moved"
      return 0
    fi
  else
    # Not an error of this script: a crate can be unable to move.
    echo "Cargo could not update $crate at a minimum age of $age."
  fi
  cp "$work/lock" Cargo.lock
  return 1
}

affected=$(cut -f2 "$work/now" | sort -u)
echo "Affected crates: $(wc -w <<< "$affected")"
for crate in $affected; do
  attempt "48 hours" "$crate" || true
  # Whatever is left for this crate, one finding cleared or none.
  ids=$(awk -F'\t' -v c="$crate" '$2 == c { print $4 }' "$work/now" | tr ',' '\n' | sort -u)
  if [ -z "$ids" ]; then continue; fi
  rc=0
  # shellcheck disable=SC2086 # one identifier per word
  is_critical $ids || rc=$?
  case $rc in
    0) attempt 0 "$crate" || echo "$crate: no release Cargo can take fixes what is left." ;;
    1) echo "$crate: no settled release fixes everything; not critical, so it waits." ;;
    *) exit 1 ;;
  esac
done

# ── Base image ──────────────────────────────────────────────────────────────
image_findings "$report" os-pkgs | sort -u > "$work/os"
if [ -s "$work/os" ]; then
  from=$(grep -E '^FROM ' Dockerfile | tail -n 1 | awk '{ print $2 }')
  if [[ $from =~ ^(gcr\.io/distroless/[a-z0-9][a-z0-9_-]*)(:([A-Za-z0-9_][A-Za-z0-9_.-]*))?@(sha256:[0-9a-f]{64})$ ]]; then
    image=${BASH_REMATCH[1]}
    tag=${BASH_REMATCH[3]:-${DISTROLESS_TAG:-}}
    old=${BASH_REMATCH[4]}
    [[ $tag =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || { echo "::error::set DISTROLESS_TAG for a digest-only pin"; exit 1; }
    curl -fsS --retry 3 "https://gcr.io/v2/${image#gcr.io/}/tags/list" > "$work/tags.json"
    # GCR lists tags by manifest. Require exactly one index for the tag.
    new=$(jq -er --arg tag "$tag" '
      [.manifest | to_entries[] | select(.value.tag | index($tag))]
      | select(length == 1) | .[0]
      | select(.value.mediaType == "application/vnd.oci.image.index.v1+json"
            or .value.mediaType == "application/vnd.docker.distribution.manifest.list.v2+json")
      | .key' "$work/tags.json")
    published=
  elif [[ $from =~ ^([a-z0-9][a-z0-9_/-]*):([A-Za-z0-9_][A-Za-z0-9_.-]*)@(sha256:[0-9a-f]{64})$ ]]; then
    image=${BASH_REMATCH[1]}
    tag=${BASH_REMATCH[2]}
    old=${BASH_REMATCH[3]}
    case $image in */*) path=$image ;; *) path=library/$image ;; esac
    curl -fsS --retry 3 "https://hub.docker.com/v2/repositories/$path/tags/$tag" > "$work/tag.json"
    new=$(jq -r .digest "$work/tag.json")
    pushed=$(jq -r .tag_last_pushed "$work/tag.json")
    [[ $pushed =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z$ ]] || { echo "::error::missing tag push time"; exit 1; }
    published=$(date -u -d "$pushed" +%s)
  else
    echo "::error::unsupported base image reference in the last FROM line"
    exit 1
  fi
  ref=${from%@*}
  if ! [[ $new =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "::error::invalid registry digest for $ref"
    exit 1
  fi
  if [ "$new" = "$old" ]; then
    echo "$ref has not been rebuilt; nothing to take."
  else
    scan() {
      trivy image --quiet --format json --severity CRITICAL,HIGH --ignore-unfixed \
        --ignorefile .trivyignore.yaml --output "$2" "$ref@$1"
    }
    scan "$old" "$work/old.json"
    scan "$new" "$work/new.json"
    image_findings "$work/old.json" os-pkgs > "$work/oldbase"
    image_findings "$work/new.json" os-pkgs > "$work/newbase"
    # In the shipped image and the old base, and gone from the new one. The
    # severity is part of the line; the same package keeps it across builds.
    comm -12 "$work/os" "$work/oldbase" | comm -23 - "$work/newbase" > "$work/cleared"
    take=false
    if [ ! -s "$work/cleared" ]; then
      echo "$ref was rebuilt, but the new build does not help."
    elif [ -n "$published" ] && [ "$(( $(date -u +%s) - published ))" -ge 172800 ]; then
      take=true
    else
      rc=0
      any_critical "$work/cleared" || rc=$?
      case $rc in
        0) take=true ;;
        1) echo "$ref has no confirmed 48-hour tag age and clears no critical finding." ;;
        *) exit 1 ;;
      esac
    fi
    if [ "$take" = true ]; then
      # Every stage on the same tag, so that they stay on one build.
      sed -i "s|^\(FROM ${ref//./\\.}\)@${old}|\1@${new}|" Dockerfile
      echo "Rebuilt base image $ref" | tee -a "$moved"
    fi
  fi
fi

# ── Telegraf ────────────────────────────────────────────────────────────────
# Trivy sees the Go modules a Go binary was built from, and Telegraf is the only
# one in the image.
image_findings "$report" gobinary | sort -u > "$work/telegraf"

# try_telegraf <hours>
try_telegraf() {
  local new old rc=0
  new=$(bash "$script_dir/binary-pins.sh" newest "$1") || exit 1
  if [ -z "$new" ]; then
    echo "Telegraf: no newer release that is $1 hours old."
    return 1
  fi
  old=$(bash "$script_dir/binary-pins.sh" get TELEGRAF_VERSION) || exit 1
  cp binary-pins.env "$work/pins"
  bash "$script_dir/binary-pins.sh" set "$new" || exit 1
  rm -rf "$work/rootfs"
  bash "$script_dir/fetch-telegraf.sh" "$work/rootfs" amd64 --scan-only > /dev/null || exit 1
  trivy rootfs --quiet --scanners vuln --format json --severity CRITICAL,HIGH --ignore-unfixed \
    --ignorefile .trivyignore.yaml --output "$work/telegraf.json" "$work/rootfs" || exit 1
  # A binary without readable modules would look clean.
  if ! jq -e 'any(.Results[]?; .Type == "gobinary")' "$work/telegraf.json" > /dev/null; then
    echo "::error::Trivy did not recognise the Telegraf binary" >&2
    exit 1
  fi
  image_findings "$work/telegraf.json" gobinary > "$work/new" || exit 1
  comm -23 "$work/telegraf" "$work/new" > "$work/gone"
  if [ "$1" = 0 ]; then
    any_critical "$work/gone" || rc=$?
    if [ "$rc" -gt 1 ]; then exit 1; fi
  fi
  if [ "$rc" = 0 ] && [ -z "$(comm -13 "$work/telegraf" "$work/new")" ] && [ -s "$work/gone" ]; then
    cp "$work/new" "$work/telegraf"
    echo "Updating telegraf $old -> $new" | tee -a "$moved"
    return 0
  fi
  echo "Telegraf $new does not help."
  cp "$work/pins" binary-pins.env
  return 1
}

if [ -s "$work/telegraf" ]; then
  try_telegraf 48 || true
  rc=0
  any_critical "$work/telegraf" || rc=$?
  case $rc in
    0) try_telegraf 0 || true ;;
    1) ;;
    *) exit 1 ;;
  esac
fi

if [ ! -s "$moved" ]; then echo "Nothing to propose."; fi
