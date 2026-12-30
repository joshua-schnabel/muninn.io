#!/usr/bin/env bash
#
# May a Dependabot update of GitHub Actions merge by itself?
#
# Called by dependabot-auto-merge.yml with the pull request's diff. The answer
# comes from the diff and from GitHub's API, not from the pull request's title
# or text:
#
#   queue    every action in it may move unattended:
#            - GitHub's own (`actions/*`, `github/*`), patch or minor, 48 hours
#              old, or at once if it fixes a critical vulnerability;
#            - anybody else's only if it fixes a known vulnerability, patch or
#              minor, 48 hours old whatever the severity.
#   wait     the same, but a release is younger than that. dev-catchup.yml has
#            the workflow look again after 48 hours.
#   review   everything else is the maintainer's: an action runs beside
#            credentials, and a pinned SHA does not help against a malicious
#            release, because Dependabot proposes that SHA itself.
#
# "Fixes a vulnerability" means: the GitHub Advisory Database lists one for the
# old version and none for the new one.
#
# The age is the release's publication date, if GitHub marks the release as
# immutable. If not, its tag can be moved to other code long after that date
# (tj-actions/changed-files, March 2025), so for anybody but GitHub the 48 hours
# also count from the commit of this pull request, and the tag has to point at
# the proposed SHA still when they are over.
#
# Which vulnerability is meant is never printed.
#
# Usage: scripts/action-update.sh <diff> <date of the PR's head commit>
#   Writes verdict=queue|wait|review to $GITHUB_OUTPUT. A lookup that fails
#   fails the script. Needs gh with any token, and jq.

set -euo pipefail

diff=${1:?usage: action-update.sh <diff> <head commit date>}
seen=${2:?usage: action-update.sh <diff> <head commit date>}
out=${GITHUB_OUTPUT:-/dev/stdout}
date_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z$'
if ! [[ $seen =~ $date_re ]]; then
  echo "::error::not a date: '$seen'"; exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
finish() { echo "verdict=$1" >> "$out"; exit 0; }
: > "$work/pins"
review() { echo "Left for review: $*"; finish review; }

# ── What the diff changes ───────────────────────────────────────────────────
# Only `uses:` lines with a full SHA and a full version, in workflow files, each
# replaced in its place by another version of the same action. Every line of the
# diff has to be of a known kind: a rename, a mode change, a new or a binary file
# shows in no `+` or `-` line, and is not Dependabot's bump.
file_re='^diff --git a/(\.github/(workflows|actions)/[A-Za-z0-9._/-]+\.ya?ml) b/(.+)$'
line_re='^( *(- )?uses: )([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/[A-Za-z0-9_./-]+)?@([0-9a-f]{40}) # v([0-9]+\.[0-9]+\.[0-9]+)$'

# pin <- or +> <line>: the place it is in goes to $place, the rest to the list.
pin() {
  [[ $2 =~ $line_re ]] || review "a changed line is not a pinned action with a full version"
  place="${BASH_REMATCH[1]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]:--}" \
    "${BASH_REMATCH[5]}" "${BASH_REMATCH[6]}" >> "$work/pins"
}
# At the end of each block of changed lines: as many came as went, in order.
removed=()
added=()
settle_block() {
  local n place before
  [ "${#removed[@]}" = "${#added[@]}" ] || review "it does more than move actions to another version"
  for n in "${!removed[@]}"; do
    pin - "${removed[$n]}"
    before=$place
    pin + "${added[$n]}"
    [ "$before" = "$place" ] || review "it does more than move actions to another version"
  done
  removed=()
  added=()
}

expect="file"
path=
while IFS= read -r text || [ -n "$text" ]; do
  text=${text%$'\r'}
  case $expect in
    index)
      [[ $text =~ ^index\ [0-9a-f]+\.\.[0-9a-f]+\ 100644$ ]] || review "it does more to a file than change lines"
      expect=old; continue ;;
    old)
      [ "$text" = "--- a/$path" ] || review "it does more to a file than change lines"
      expect=new; continue ;;
    new)
      [ "$text" = "+++ b/$path" ] || review "it does more to a file than change lines"
      expect=hunk; continue ;;
    hunk)
      [[ $text == "@@ "* ]] || review "a file in the diff has no changed line"
      expect=lines; continue ;;
    lines)
      case $text in
        -*) if [ "${#added[@]}" -gt 0 ]; then settle_block; fi
            removed+=("${text#-}"); continue ;;
        +*) added+=("${text#+}"); continue ;;
        " "*|"") settle_block; continue ;;
        "@@ "*) settle_block; continue ;;
        "\\ No newline at end of file") continue ;;
      esac
      settle_block ;;
  esac
  # Only the start of the next file is left.
  if ! [[ $text =~ $file_re ]] || [ "${BASH_REMATCH[1]}" != "${BASH_REMATCH[3]}" ]; then
    review "it changes something besides workflows"
  fi
  path=${BASH_REMATCH[1]}
  expect=index
done < "$diff"
[ "$expect" = lines ] || review "the diff is empty or incomplete"
settle_block
[ -s "$work/pins" ] || review "it changes nothing"

# ── What the API says about each action ─────────────────────────────────────
now=$(date -u +%s)
settled() {
  local since
  # `exit`, not `return`: a date that cannot be read is not an old one.
  since=$(date -u -d "$1" +%s) || exit 1
  [ $(( now - since )) -ge 172800 ]
}

# severities <action> <version>: one per advisory that affects the version. An
# advisory can name an action below the repository, so those used are asked for too.
severities() {
  local name names
  names=$(awk -F'\t' -v a="$1" '$2 == a { print a; if ($3 != "-") print a $3 }' "$work/pins" | sort -u) || return 1
  for name in $names; do
    gh api "advisories?ecosystem=actions&affects=$name@$2&per_page=100" \
      --jq '.[] | select(.withdrawn_at == null) | .severity' || return 1
  done
}

# release <action> <version>: publication date and immutability; nothing if
# there is no such release.
release() {
  local answer
  if answer=$(gh api "repos/$1/releases/tags/v$2" --jq '[.published_at, (.immutable // false)] | @tsv' 2>&1); then
    echo "$answer"
  elif [[ $answer != *"HTTP 404"* ]]; then
    echo "::error::could not look up the release of $1 $2" >&2
    return 1
  fi
}

# tag_commit <action> <version>: the commit the tag points at now.
tag_commit() {
  local type sha answer
  answer=$(gh api "repos/$1/git/ref/tags/v$2" --jq '[.object.type, .object.sha] | @tsv') || return 1
  IFS=$'\t' read -r type sha <<< "$answer"
  if [ "$type" = tag ]; then
    sha=$(gh api "repos/$1/git/tags/$sha" --jq .object.sha) || return 1
  fi
  echo "$sha"
}

verdict=queue
# shellcheck disable=SC2013 # neither names nor versions hold a space
for action in $(cut -f2 "$work/pins" | sort -u); do
  new=$(awk -F'\t' -v a="$action" '$1 == "+" && $2 == a { print $4 "\t" $5 }' "$work/pins" | sort -u)
  [ "$(wc -l <<< "$new")" = 1 ] || review "$action moves to more than one version"
  IFS=$'\t' read -r sha version <<< "$new"

  fixes=false
  critical=false
  after=$(severities "$action" "$version")
  # shellcheck disable=SC2013
  for old in $(awk -F'\t' -v a="$action" '$1 == "-" && $2 == a { print $5 }' "$work/pins" | sort -u); do
    if [ "${old%%.*}" != "${version%%.*}" ]; then review "$action moves to another major version"; fi
    if [ "$old" = "$version" ] || [ "$(printf '%s\n' "$old" "$version" | sort -V | tail -n 1)" != "$version" ]; then
      review "$action does not move to a newer version"
    fi
    before=$(severities "$action" "$old")
    if [ -z "$before" ] && [ -n "$after" ]; then
      review "$action would move to a version with a known vulnerability"
    fi
    if [ -n "$before" ] && [ -z "$after" ]; then
      fixes=true
      if grep -qx critical <<< "$before"; then critical=true; fi
    fi
  done

  case $action in
    actions/*|github/*) own=true ;;
    *) own=false ;;
  esac
  if [ "$own" = false ] && [ "$fixes" = false ]; then
    review "$action is a third party's, and this is no security update"
  fi

  published=$(release "$action" "$version")
  IFS=$'\t' read -r date immutable <<< "$published"
  [[ $date =~ $date_re ]] || review "$action $version has no release with a date"
  commit=$(tag_commit "$action" "$version")
  [ "$commit" = "$sha" ] || review "the tag of $action $version is not the proposed commit"

  if [ "$own" = true ] && [ "$critical" = true ]; then
    echo "$action $version: may merge at once."
  elif ! settled "$date"; then
    echo "$action $version: published less than 48 hours ago."
    verdict="wait"
  elif [ "$own" = false ] && [ "$immutable" != true ] && ! settled "$seen"; then
    echo "$action $version: its tag can still be moved, so 48 hours from this pull request."
    verdict="wait"
  else
    echo "$action $version: 48 hours old."
  fi
done
finish "$verdict"
