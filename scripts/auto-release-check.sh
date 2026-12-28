#!/usr/bin/env bash
#
# Decide whether `dev` gets an automatic release, and write its
# changelog entry if it does.
#
# Updates that reach `dev` reach nobody until a release ships them, and until
# 2026-12 every release needed the maintainer. release-dispatch.yml's weekly
# schedule calls this; a release happens only when all of these hold:
#
#   1. Since the newest `v*` tag, `Cargo.lock`, `binary-pins.env` or the
#      `Dockerfile` changed —
#      something users would actually receive.
#   2. Nothing else that ships changed. An allowlist, not a denylist: besides
#      `Cargo.lock` and `binary-pins.env`, only files that never reach the image or its behaviour —
#      the changelog, docs, Markdown, `.github/`, `.claude/`, `scripts/` — and
#      in the Dockerfile only `FROM` lines. Source, any `Cargo.toml` (the MSRV
#      floor included), `config/`, `.cargo/`, `deny.toml`, `.trivyignore.yaml`
#      or a Dockerfile instruction wait for a release the maintainer starts.
#      Renames count as a deletion plus an addition, so a file moved out of a
#      held path still holds the release.
#   3. No release is already in flight: no open PR from `release/*` into
#      `main`, and `main` is the newest tag's commit.
#   4. The newest push or dispatch run of `ci.yml` and of `security.yml` on
#      `dev` succeeded, for `dev`'s current head commit.
#
# If they hold, a "Dependencies updated" entry listing what moved is added
# under `## [Unreleased]` / `### Changed` in CHANGELOG.md, and `due=true` is
# written to $GITHUB_OUTPUT with `bump=patch`, or `bump=minor` if Telegraf moved.
# Otherwise the reason is printed and `due=false`.
# Not releasing is the normal outcome, not an error. If 2. is the reason,
# `held=true` is written as well: security-release.yml reports that.
#
# Usage: scripts/auto-release-check.sh
#   Run in a checkout of `dev` with tags and history (fetch-depth 0).
#   Needs git, gh (GH_TOKEN, GH_REPO, with actions: read) and jq.

set -euo pipefail
# `sort` and `join` must agree on the order, whatever the runner's locale.
export LC_ALL=C

out=${GITHUB_OUTPUT:-/dev/stdout}
skip() { echo "No automatic release: $*"; echo "due=false" >> "$out"; exit 0; }
# As opposed to a skip that resolves itself: only the maintainer can go on.
hold() { echo "held=true" >> "$out"; skip "$@"; }

# Use the same ordering as the release gate, including prerelease precedence.
tags=$(git tag -l 'v*')
version=$(python3 scripts/release-version.py <<< "$tags")
last=${version:+v$version}
[ -n "$last" ] || skip "no release tag to compare with"
echo "Comparing dev with $last."

changed=$(git diff --no-renames --name-only "$last" HEAD)
grep -qxE 'Cargo\.lock|binary-pins\.env|Dockerfile' <<< "$changed" \
  || skip "no dependency changed since $last"
held=$(grep -vxE 'Cargo\.lock|binary-pins\.env|Dockerfile|CHANGELOG\.md|[^/]*\.md|docs/.*|\.github/.*|\.claude/.*|scripts/.*' \
         <<< "$changed" || true)
if [ -n "$held" ]; then
  hold "these wait for the maintainer: $(tr '\n' ' ' <<< "$held")"
fi
# In the Dockerfile, only base images may move. Headers are `--- a/` and
# `+++ b/`; every other changed line has to be a FROM line.
dockerfile_other=$(git diff --no-renames "$last" HEAD -- Dockerfile \
                     | grep -E '^[-+]' | grep -vE '^(\+\+\+ b/|--- a/)' | grep -cvE '^[-+]FROM ' || true)
[ "$dockerfile_other" = 0 ] \
  || hold "the Dockerfile changed beyond its FROM lines since $last"

# A release already under way is not started twice: the same version would
# be computed again, and its branch and PR already exist.
open_release=$(gh pr list --base main --state open --json headRefName \
                 --jq '[.[] | select(.headRefName | startswith("release/"))] | length')
[ "$open_release" = 0 ] || skip "a release PR into main is still open"
git fetch -q --no-tags origin main
[ "$(git rev-parse FETCH_HEAD)" = "$(git rev-list -n1 "$last")" ] \
  || skip "main has moved past $last without a tag; a release is under way or its tag failed"

head_sha=$(git rev-parse HEAD)
for workflow in ci.yml security.yml; do
  run=$(gh run list --workflow "$workflow" --branch dev --limit 20 \
          --json headSha,status,conclusion,event \
        | jq -r --arg sha "$head_sha" \
            'map(select(.event == "push" or .event == "workflow_dispatch"))[0] // {}
             | "\(.headSha) \(.status) \(.conclusion)"')
  [ "$run" = "$head_sha completed success" ] \
    || skip "$workflow on dev is not green for $head_sha (newest run: $run)"
done

# ── What moved ──────────────────────────────────────────────────────────────
# Cargo.lock as "name version" pairs; a crate whose versions differ is listed
# old → new, one that appeared or left as new or removed. The workspace's own
# crates are left out: their version is the release's, stamped later.
# Only inside [[package]] — the lockfile's own `version = N` header is not a
# crate. Tab-separated throughout, so an empty side stays an empty field.
pairs() {
  git show "$1:Cargo.lock" 2>/dev/null \
    | awk '/^\[\[package\]\]/{n=""} /^name = /{n=$3; gsub(/"/,"",n)}
           /^version = / && n != "" {v=$3; gsub(/"/,"",v); print n "\t" v; n=""}' \
    | grep -vE "^muninn(-[a-z]+)?"$'\t' | sort -u \
    | awk -F'\t' '{a[$1]=a[$1] (a[$1]?",":"") $2} END{for(k in a) print k "\t" a[k]}' | sort
}
crates=$(join -t $'\t' -a1 -a2 -e '-' -o 0,1.2,2.2 <(pairs "$last") <(pairs HEAD) \
         | awk -F'\t' '$2 != $3 {
                  if ($2 == "-") printf "%s %s (new), ", $1, $3
                  else if ($3 == "-") printf "%s (removed), ", $1
                  else printf "%s %s → %s, ", $1, $2, $3 }' \
         | sed 's/, $//')
# The image is the first FROM argument that is not a flag (`--platform=…`).
images=$(git diff --no-renames "$last" HEAD -- Dockerfile \
           | grep -E '^\+FROM ' \
           | awk '{for (i = 2; i <= NF; i++) if ($i !~ /^--/) {r=$i; break}
                   sub(/@sha256:.*/, "", r); print r}' \
           | sort -u | paste -sd ',' | sed 's/,/, /g' || true)

telegraf_pin() { git show "$1:binary-pins.env" 2>/dev/null | sed -n 's/^TELEGRAF_VERSION=//p'; }
telegraf_old=$(telegraf_pin "$last" || true)
telegraf_new=$(telegraf_pin HEAD || true)
telegraf=
# A Telegraf update can change metrics, so it is a minor release
# (docs/versioning.md); everything else here is a patch.
bump="patch"
if [ "$telegraf_old" != "$telegraf_new" ]; then
  telegraf="${telegraf_old:-?} → $telegraf_new"
  bump="minor"
fi

entry="- **Dependencies updated.** An automatic $bump release: since $last only dependencies or base images moved on \`dev\`, and every gate passed."
[ -n "$telegraf" ] && entry+=" Telegraf: ${telegraf}; its [changelog](https://github.com/influxdata/telegraf/blob/master/CHANGELOG.md) lists changed metrics."
[ -n "$crates" ] && entry+=" Crates: ${crates}."
[ -n "$images" ] && entry+=" Base images rebuilt or bumped: \`${images}\`."

# Into ## [Unreleased] / ### Changed, creating the subsection if it is
# missing. Substring comparison, not a regex: gawk
# mis-compiles a dynamic one holding `\[`.
awk -v entry="$entry" '
  function flush() { if (!done) { print "### Changed"; print ""; print entry; print ""; done = 1 } }
  $0 == "## [Unreleased]"          { inrel = 1; print; next }
  inrel && $0 == "### Changed"     { print; getline; print; print entry; done = 1; next }
  inrel && (substr($0,1,4) == "## [" || $0 == "### Fixed" || $0 == "### Security" \
            || $0 == "### Deprecated" || $0 == "### Removed") { flush(); inrel = 0 }
  { print }
  END { if (inrel) flush() }
' CHANGELOG.md > CHANGELOG.new
mv CHANGELOG.new CHANGELOG.md
grep -qF -- "$entry" CHANGELOG.md || { echo "::error::the changelog entry was not written"; exit 1; }

echo "Due: $entry"
{ echo "due=true"; echo "bump=$bump"; } >> "$out"
