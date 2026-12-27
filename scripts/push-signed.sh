#!/usr/bin/env bash
#
# Publish the local commits on HEAD to a branch on GitHub as commits GitHub
# signs, then point the branch at them.
#
#   push-signed.sh <branch>
#
# Needs GH_TOKEN (a GitHub App installation token with contents:write) and
# GITHUB_REPOSITORY. git itself never sees the token.
#
# Why: `dev` and `main` carry a `required_signatures` rule. The release jobs
# used to satisfy it by signing with a GPG key registered on the maintainer's
# account, which put a credential that acts as the maintainer into the
# pipeline. GitHub signs a commit an app creates through the Git database API
# when the commit carries no author, committer or signature of its own — so the
# jobs commit locally, unsigned, and this script recreates those commits
# through the API, where they come out signed and verified as the app.
# lockfile-maintenance.yml does the same for its single file.
#
# Which commits: everything reachable from HEAD that no remote-tracking ref
# reaches (`git rev-list HEAD --not --remotes`), oldest first. A merge commit
# keeps both parents; a parent that is already on the remote is used as is, a
# parent that was recreated here is replaced by its new SHA. That is what lets
# prepare-dev's back-merge of main into dev keep its ancestry.
#
# Trees are content-addressed, so each recreated tree must come back with the
# SHA git computed locally. The script checks that instead of assuming it: a
# mismatch means a mode or path was carried wrong, and it stops before any
# branch moves. Signatures are checked the same way — every commit is created
# and verified first, and only then is the branch moved, in one update.
set -euo pipefail

branch="${1:?usage: push-signed.sh <branch>}"
: "${GH_TOKEN:?GH_TOKEN must hold an app installation token}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"

api="repos/${GITHUB_REPOSITORY}/git"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mapfile -t commits < <(git rev-list --reverse --topo-order HEAD --not --remotes)
if [ "${#commits[@]}" -eq 0 ]; then
  echo "::error::no local commits to publish on ${branch}"
  exit 1
fi

declare -A recreated=()
unverified=""

for c in "${commits[@]}"; do
  read -r -a parents <<< "$(git rev-list --parents -n 1 "$c" | cut -d' ' -f2-)"
  first="${parents[0]}"

  # Changes against the first parent: for a merge, that is everything main
  # brought into dev; for an ordinary commit, its own diff. `--no-renames` so
  # a rename arrives as a deletion plus an addition, which the tree API takes
  # as they are.
  entries="$work/entries.jsonl"
  : > "$entries"
  while IFS=$'\t' read -r meta path; do
    read -r _ newmode _ newsha status <<< "$meta"
    if [ "$status" = "D" ]; then
      jq -cn --arg p "$path" '{path: $p, mode: "100644", type: "blob", sha: null}' >> "$entries"
      continue
    fi
    if [ "$newmode" = "160000" ]; then
      echo "::error::${path} is a submodule; this script does not carry those"
      exit 1
    fi
    git cat-file blob "$newsha" > "$work/blob"
    blob=$(jq -n --rawfile b "$work/blob" '{content: ($b | @base64), encoding: "base64"}' \
      | gh api -X POST "$api/blobs" --input - --jq .sha)
    if [ "$blob" != "$newsha" ]; then
      echo "::error::blob for ${path} came back as ${blob}, expected ${newsha}"
      exit 1
    fi
    jq -cn --arg p "$path" --arg m "$newmode" --arg s "$blob" \
      '{path: $p, mode: $m, type: "blob", sha: $s}' >> "$entries"
  done < <(git diff-tree -r --no-renames --no-commit-id "$first" "$c")

  # The base tree is the first parent's tree on the remote. If that parent was
  # recreated here its tree SHA is the same as the local one — checked below.
  # A merge that brings nothing new has no entries, and the tree API refuses
  # an empty list — the first parent's tree is then the answer as it stands.
  base_tree=$(git rev-parse "${first}^{tree}")
  if [ -s "$entries" ]; then
    tree=$(jq -s --arg base "$base_tree" '{base_tree: $base, tree: .}' "$entries" \
      | gh api -X POST "$api/trees" --input - --jq .sha)
  else
    tree="$base_tree"
  fi
  want_tree=$(git rev-parse "${c}^{tree}")
  if [ "$tree" != "$want_tree" ]; then
    echo "::error::tree for ${c} came back as ${tree}, expected ${want_tree}"
    exit 1
  fi

  remote_parents=()
  for p in "${parents[@]}"; do
    remote_parents+=("${recreated[$p]:-$p}")
  done

  # No author, no committer, no signature: that is the condition under which
  # GitHub signs the commit as the app.
  git log -1 --format=%B "$c" > "$work/message"
  jq -n --rawfile msg "$work/message" --arg tree "$tree" \
    --args '{message: $msg, tree: $tree, parents: $ARGS.positional}' "${remote_parents[@]}" \
    | gh api -X POST "$api/commits" --input - > "$work/commit.json"
  new=$(jq -r .sha "$work/commit.json")
  recreated[$c]="$new"
  if [ "$(jq -r .verification.verified "$work/commit.json")" != "true" ]; then
    unverified="${unverified} ${new} ($(jq -r .verification.reason "$work/commit.json"))"
  fi
  echo "recreated ${c} as ${new}"
done

# Checked rather than assumed. An unsigned commit opens a PR whose checks all
# pass and whose merge button stays blocked, with nothing failing anywhere.
if [ -n "$unverified" ]; then
  echo "::error::GitHub did not sign:${unverified}. Both branch rulesets require signatures, so the PR could never merge; the branch was not moved."
  exit 1
fi

head="${recreated[$(git rev-parse HEAD)]}"
if gh api "$api/ref/heads/${branch}" --silent 2>/dev/null; then
  gh api -X PATCH "$api/refs/heads/${branch}" -f sha="$head" -F force=true --silent
else
  gh api -X POST "$api/refs" -f ref="refs/heads/${branch}" -f sha="$head" --silent
fi
echo "${branch} -> ${head}, signed by GitHub"
