#!/usr/bin/env bash
#
# After main has been merged back into dev, give CHANGELOG.md a fresh
# `## [Unreleased]` holding exactly what dev added that the release did not
# ship, above a `## [x.y.z]` section identical to main's.
#
# Why this cannot be left to `git merge`: the release renames dev's
# `## [Unreleased]` heading to `## [x.y.z] - <date>`. Anything merged into dev
# while the release was in flight adds lines under the old heading, and git
# applies both sides without a conflict — so the new entries land *inside* the
# released section, and the release notes on dev silently claim a change the
# release never shipped. That is what happened after v1.1.0. A conflict would
# at least have stopped the job; a clean merge says nothing.
#
# The rule is therefore content-based, not position-based: main's section for
# the version is the record of what shipped, copied verbatim. Every non-blank
# line in dev's copy of that section, or in an `## [Unreleased]` section dev
# may still carry, that main's section does not contain is unreleased, and
# moves up under the `###` heading it sat under. Headings come out in Keep a
# Changelog's order, then any others in the order met.
#
# One case it cannot tell apart: an edit on dev, during the release, to a line
# that shipped. The edited line differs from main's, so it moves up as if new,
# and the housekeeping PR shows it twice — visibly, in review, which is the
# right failure for a changelog. Dropping it silently would not be.
#
# Every comparison is `substr`/`index`/`==`, never a regex built from the
# version: gawk mis-compiles a dynamic regex containing `\[` and `\]`
#
# Usage: reopen-changelog.sh <x.y.z> <main's CHANGELOG.md> [<CHANGELOG.md>]
# Rewrites the last argument in place. Exits non-zero, changing nothing, if
# main's changelog has no section for the version.

set -euo pipefail

VERSION="${1:-}"
RELEASED="${2:-}"
CHANGELOG="${3:-CHANGELOG.md}"

if [ -z "$VERSION" ] || [ -z "$RELEASED" ]; then
  echo "usage: $0 <x.y.z> <main's CHANGELOG.md> [<CHANGELOG.md>]" >&2
  exit 2
fi

HEAD="## [${VERSION}]"
if ! awk -v head="$HEAD" 'index($0, head) == 1 { found = 1 } END { exit !found }' "$RELEASED"; then
  echo "::error::$RELEASED has no '$HEAD' section — nothing to reconcile against" >&2
  exit 1
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

awk -v head="$HEAD" '
  # Pass 1 (first file): main'"'"'s section for the version, verbatim and as a set.
  FNR == NR {
    if (index($0, head) == 1) { inrel = 1 }
    else if (inrel && substr($0, 1, 4) == "## [") { inrel = 0 }
    if (inrel) { rel[++nrel] = $0; shipped[$0] = 1 }
    next
  }

  # Pass 2 (second file): split dev'"'"'s merged changelog.
  substr($0, 1, 4) == "## [" {
    if ($0 == "## [Unreleased]" || index($0, head) == 1) { part = "collect"; heading = ""; next }
    if (part == "collect" || part == "") { part = "rest" }
  }
  part == "" { pre[++npre] = $0; next }
  part == "rest" { rest[++nrest] = $0; next }
  part == "collect" {
    if (substr($0, 1, 4) == "### ") { heading = $0; gap = 0; next }
    if ($0 == "") { gap = 1; next }
    if ($0 in shipped) { gap = 0; next }
    if (!(heading in seen)) { seen[heading] = 1; order[++norder] = heading }
    # An entry here may run over several paragraphs, indented under its bullet.
    # Without the blank line between them they would read as one.
    if (gap && substr($0, 1, 1) == " ") { lines[heading] = lines[heading] "\n" }
    gap = 0
    lines[heading] = lines[heading] $0 "\n"
    next
  }

  END {
    for (i = 1; i <= npre; i++) print pre[i]
    print "## [Unreleased]"
    print ""
    split("### Added|### Changed|### Deprecated|### Removed|### Fixed|### Security", kac, "|")
    for (i = 1; i <= 6; i++) { known[kac[i]] = 1; emit(kac[i]) }
    for (i = 1; i <= norder; i++) if (!(order[i] in known)) emit(order[i])
    for (i = 1; i <= nrel; i++) print rel[i]
    for (i = 1; i <= nrest; i++) print rest[i]
  }

  function emit(h) {
    if (!(h in lines)) return
    if (h != "") { print h; print "" }
    printf "%s", lines[h]
    print ""
  }
' "$RELEASED" "$CHANGELOG" > "$tmp"

cat "$tmp" > "$CHANGELOG"
