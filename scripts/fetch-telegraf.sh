#!/usr/bin/env bash
# Fetch the pinned Telegraf binary, verified against the checksum in
# binary-pins.env.
#
#   bash scripts/fetch-telegraf.sh <destination-directory> [arch] [--scan-only]
#
# Prints the path to the extracted binary on stdout. `arch` defaults to the
# host's, as Docker names it (amd64 / arm64). For a scan, pass the architecture
# and --scan-only so the candidate never runs on the update runner.
#
# # Why this exists
#
# CI needs the Telegraf binary to run muninn's unix-only tests — the ones that
# are silently absent on the maintainer's Windows machine. It used to get it
# with `docker create telegraf:1.39.2 && docker cp`, which pulls a *mutable
# tag*: whoever controls that tag controls the binary the whole test suite runs
# against, and neither Dependabot nor any gate here would notice it move
# (dependabot-core#5819 — the same limitation security.yml records for its
# pinned Semgrep image).
#
# The fix is not a second pin to keep current by hand. ADR-0011 pins this exact
# tarball by SHA-256, per architecture, in binary-pins.env — so this reads the
# same file the Dockerfile reads, through scripts/binary-pins.sh.

set -euo pipefail

DEST="${1:-}"
if [ -z "$DEST" ]; then
    echo "usage: $0 <destination-directory> [arch] [--scan-only]" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pin() { bash "$ROOT/scripts/binary-pins.sh" get "$1"; }

VERSION="$(pin TELEGRAF_VERSION)"

ARCH="${2:-}"
if [ -z "$ARCH" ]; then
    case "$(uname -m)" in
        x86_64|amd64)  ARCH=amd64 ;;
        aarch64|arm64) ARCH=arm64 ;;
        *) echo "::error::unsupported architecture $(uname -m)" >&2; exit 1 ;;
    esac
fi

case "$ARCH" in
    amd64) SHA="$(pin TELEGRAF_SHA256_AMD64)" ;;
    arm64) SHA="$(pin TELEGRAF_SHA256_ARM64)" ;;
    # Exactly the Dockerfile's own rule: a new architecture fails loudly rather
    # than proceeding with an unverified binary.
    *) echo "::error::no pinned Telegraf checksum for arch=$ARCH" >&2; exit 1 ;;
esac

mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

FILE="telegraf-${VERSION}_linux_${ARCH}.tar.gz"
URL="https://dl.influxdata.com/telegraf/releases/${FILE}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "fetching Telegraf ${VERSION} (${ARCH})" >&2
curl -fsSL --retry 3 --retry-delay 2 -o "${WORK}/${FILE}" "$URL"

# The whole point of the script. `sha256sum -c` exits non-zero on a mismatch and
# `set -e` turns that into a failed job — an unverified binary must never reach
# the tests, because a test suite that passes against the wrong binary is worse
# than one that does not run.
echo "${SHA}  ${WORK}/${FILE}" | sha256sum -c - >&2

tar -xzf "${WORK}/${FILE}" -C "$WORK"
# The tarball lays out ./telegraf-<version>/usr/bin/telegraf.
install -m 0755 "${WORK}/telegraf-${VERSION}/usr/bin/telegraf" "${DEST}/telegraf"

if [ "${3:-}" != --scan-only ]; then
    "${DEST}/telegraf" version >&2
fi
printf '%s\n' "${DEST}/telegraf"
