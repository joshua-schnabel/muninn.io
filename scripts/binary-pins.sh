#!/usr/bin/env bash
#
# Read and move the pins in binary-pins.env, the programs the image downloads.
#
#   binary-pins.sh get <NAME>            print one value, checked against its
#                                        pattern
#   binary-pins.sh newest <hours> [any]  print the newest Telegraf release that
#                                        is higher than the pin and at least
#                                        <hours> old, or nothing. Same major
#                                        version only, unless `any`
#   binary-pins.sh set <version>         pin that Telegraf release
#
# `set` takes a release only if three sources agree on each tarball's SHA-256:
# the `.DIGESTS` file beside the download, the project's release notes on
# GitHub, and the bytes themselves. The first and the third come from the same
# server, so whoever controls only that one still fails on the second.
#
# Every answer from outside is matched against a strict pattern before it is
# used. Anything missing or unexpected fails; the file is written last, in one
# go.
#
# Needs curl, sha256sum; `newest` and `set` also gh with any token.

set -euo pipefail

file=${BINARY_PINS_FILE:-$(cd "$(dirname "$0")/.." && pwd)/binary-pins.env}
version_re='^[0-9]+\.[0-9]+\.[0-9]+$'
sha_re='^[0-9a-f]{64}$'
die() { echo "::error::$*" >&2; exit 1; }

get() {
  local re value
  case $1 in
    *_VERSION) re=$version_re ;;
    *_SHA256_AMD64 | *_SHA256_ARM64) re=$sha_re ;;
    *) die "unknown pin: $1" ;;
  esac
  # Exactly one line may name the pin: a second would make the answer depend on
  # which one a reader takes.
  value=$(grep -E "^$1=" "$file" || true)
  [ "$(grep -c . <<< "$value")" = 1 ] || die "$1 must appear exactly once in $file"
  value=${value#*=}
  [[ $value =~ $re ]] || die "$1 in $file does not match $re"
  printf '%s\n' "$value"
}

newest() {
  local hours=$1 scope=${2:-same} pin limit releases best
  [[ $hours =~ ^[0-9]+$ ]] || die "not a number of hours: $hours"
  pin=$(get TELEGRAF_VERSION)
  limit=$(date -u -d "@$(( $(date -u +%s) - hours * 3600 ))" +%Y-%m-%dT%H:%M:%SZ)
  releases=$(gh api 'repos/influxdata/telegraf/releases?per_page=50' \
    --jq '.[] | select((.draft or .prerelease) | not) | "\(.tag_name)\t\(.published_at)"')
  [ -n "$releases" ] || die "GitHub returned no Telegraf release"
  best=$(awk -F'\t' -v limit="$limit" -v major="${pin%%.*}" -v scope="$scope" '
           { sub(/^v/, "", $1); split($1, v, ".") }
           $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ && $2 ~ /^[0-9-]+T[0-9:]+Z$/ && $2 <= limit \
             && (scope == "any" || v[1] == major) { print $1 }' <<< "$releases" \
         | sort -V | tail -n 1)
  if [ -n "$best" ] && [ "$best" != "$pin" ] \
     && [ "$(printf '%s\n%s\n' "$pin" "$best" | sort -V | tail -n 1)" = "$best" ]; then
    printf '%s\n' "$best"
  fi
}

set_version() {
  local version=$1 notes arch name url beside noted real
  local -A sha
  [[ $version =~ $version_re ]] || die "not a version: $version"
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  notes=$(gh api "repos/influxdata/telegraf/releases/tags/v$version" --jq .body)
  for arch in amd64 arm64; do
    name="telegraf-${version}_linux_${arch}.tar.gz"
    url="https://dl.influxdata.com/telegraf/releases/$name"
    beside=$(curl -fsSL --retry 3 "$url.DIGESTS" | awk -v n="$name" '$2 == n { print $1 }')
    # A table row: … | [name](url) | sha256
    noted=$(tr -d '\r' <<< "$notes" | grep -F "[$name]($url)" | grep -oE '[0-9a-f]{64}' || true)
    [[ $beside =~ $sha_re ]] || die "no single checksum for $name beside the download"
    [[ $noted =~ $sha_re ]] || die "no single checksum for $name in the release notes"
    [ "$beside" = "$noted" ] || die "the two published checksums of $name differ"
    curl -fsSL --retry 3 -o "$work/$name" "$url"
    real=$(sha256sum "$work/$name" | cut -c1-64)
    [ "$real" = "$beside" ] || die "$name does not have its published checksum"
    sha[$arch]=$real
  done
  sed -e "s/^TELEGRAF_VERSION=.*/TELEGRAF_VERSION=$version/" \
      -e "s/^TELEGRAF_SHA256_AMD64=.*/TELEGRAF_SHA256_AMD64=${sha[amd64]}/" \
      -e "s/^TELEGRAF_SHA256_ARM64=.*/TELEGRAF_SHA256_ARM64=${sha[arm64]}/" "$file" > "$work/new"
  cat "$work/new" > "$file"
}

case ${1:-} in
  get)    get "${2:?usage: binary-pins.sh get <NAME>}" ;;
  newest) newest "${2:?usage: binary-pins.sh newest <hours> [any]}" "${3:-}" ;;
  set)    set_version "${2:?usage: binary-pins.sh set <version>}" ;;
  *) echo "usage: binary-pins.sh get <NAME> | newest <hours> [any] | set <version>" >&2; exit 2 ;;
esac
