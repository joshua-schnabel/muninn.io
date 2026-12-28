#!/usr/bin/env bash
#
# Collect what needs the maintainer, and keep one issue saying so.
#
# The project is meant to keep itself current and to involve a person only
# when something is wrong. GitHub's own signal is a mail per failed scheduled
# run, sent to whoever last edited that cron line. In huginn.io that let
# advisories.yml stay red for 24 days running, 2026-11-18 to 2026-12-11, without
# an issue ever existing. This turns every such state into one issue, assigned to the
# repository owner, updated in place, commented on when a new problem appears,
# and closed when everything is clear.
#
# Checked, each a line in the issue:
#   - an update PR (Dependabot, the lockfile, the tool pins) open longer
#     than STALE_DAYS
#   - the newest push or dispatch run of CI or Security on `dev` or `main` not
#     green
#   - the newest run of a scheduled or release workflow failed — among them
#     advisories.yml (an advisory without a fix), image-scan.yml, release.yml —
#     and the newest run of the weekly lockfile update, which the daily
#     cooldown run of the same workflow would otherwise hide
#   - a release PR into `main`, or the housekeeping PR a release opens into
#     `dev`, open longer than two days
#   - a workflow GitHub disabled for inactivity, which it does to schedules in
#     a public repository after 60 days without activity
#   - a suppression in deny.toml or .trivyignore.yaml on `dev` that expires
#     within EXPIRY_DAYS
#
# The issue names runs and pull requests, never a vulnerability: the repository
# is public, and an unfixed finding is not announced there. The run log has the
# detail.
#
# Usage: scripts/watchdog.sh [--dry-run]
#   Needs gh (GH_TOKEN, GH_REPO) and jq. --dry-run prints the issue body and
#   touches nothing.

set -euo pipefail

STALE_DAYS=${STALE_DAYS:-10}
EXPIRY_DAYS=${EXPIRY_DAYS:-21}
LABEL=watchdog
TITLE="Watchdog: the pipeline needs attention"
repo=${GH_REPO:?GH_REPO must name the repository}
dry=false
[ "${1:-}" = --dry-run ] && dry=true

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
found="$work/found"   # one problem per line: <key>\t<markdown>
: > "$found"
add() { printf '%s\t%s\n' "$1" "$2" >> "$found"; }

now=$(date -u +%s)
days_ago() { date -u -d "@$(( now - $1 * 86400 ))" +%Y-%m-%dT%H:%M:%SZ; }

# ── Update and release PRs open too long ────────────────────────────────────
# Only the number: GitHub renders the title, and a title is text others wrote.
# Branches of this repository only — a fork can name its branch anything.
# A release PR into `main` should merge within the hour, and so should the
# housekeeping PR a release opens into `dev`, which carries auto-merge; two days
# means their checks failed. The housekeeping PR after v1.1.7 (huginn.io#183) sat
# blocked for three days on a hung advisory fetch before anyone looked.
gh pr list --repo "$repo" --state open --limit 100 \
    --json number,headRefName,baseRefName,createdAt,isCrossRepository \
  | jq -r --arg stale "$(days_ago "$STALE_DAYS")" --arg release "$(days_ago 2)" '
      .[] | select(.isCrossRepository | not)
          | if (.headRefName | startswith("release/")) and .baseRefName == "main"
              then select(.createdAt < $release) | "release\t\(.number)\t\(.createdAt[:10])"
            elif (.headRefName | startswith("release/")) and .baseRefName == "dev"
              then select(.createdAt < $release) | "housekeeping\t\(.number)\t\(.createdAt[:10])"
            elif (.headRefName | startswith("dependabot/")) or .headRefName == "maintenance/lockfile"
                 or .headRefName == "maintenance/tool-pins"
              then select(.createdAt < $stale) | "update\t\(.number)\t\(.createdAt[:10])"
            else empty end' \
  | while IFS=$'\t' read -r kind number since; do
      if [ "$kind" = release ]; then
        add "pr-$number" "Release PR #$number has been open since $since — its checks probably failed."
      elif [ "$kind" = housekeeping ]; then
        add "pr-$number" "Housekeeping PR #$number into dev has been open since $since — its checks probably failed."
      else
        add "pr-$number" "Update PR #$number has been open since $since."
      fi
    done

# Every workflow GitHub knows, with its state. Read first and without a
# fallback: a failing API call must fail the run, not read as "all clear".
gh api "repos/$repo/actions/workflows" --paginate \
    --jq '.workflows[] | "\(.path)\t\(.state)"' > "$work/workflow-states"
cut -f1 "$work/workflow-states" > "$work/workflows"

# ── Newest run of a workflow ────────────────────────────────────────────────
# Prints "<conclusion>\t<url>\t<date>" for the newest completed run matching
# the jq filter, or nothing if there is none. A workflow GitHub does not know
# yet — one not on `main` — is skipped rather than an error.
newest() {
  local workflow=$1 filter=$2; shift 2
  grep -qxF ".github/workflows/$workflow" "$work/workflows" || return 0
  gh run list --repo "$repo" --workflow "$workflow" --limit 30 "$@" \
      --json status,conclusion,event,url,createdAt \
    | jq -r "map(select(.status == \"completed\") | select($filter))[0]
             // empty | \"\(.conclusion)\t\(.url)\t\(.createdAt[:10])\""
}

# CI and Security on the two protected branches. A pull request run is not the
# branch's state, so only push and dispatch count.
for branch in dev main; do
  for workflow in ci.yml security.yml; do
    newest "$workflow" '.event == "push" or .event == "workflow_dispatch"' --branch "$branch" \
      | while IFS=$'\t' read -r conclusion url date; do
          case $conclusion in
            # A cancelled push run was superseded by a newer push.
            success|skipped|neutral|cancelled) ;;
            *) add "red-$branch-$workflow" "\`$workflow\` on \`$branch\` is **$conclusion** — [run from $date]($url)." ;;
          esac
        done
  done
done

# Scheduled and release workflows: their newest run, whatever started it.
for workflow in advisories.yml image-scan.yml lockfile-maintenance.yml tool-pins.yml dev-catchup.yml \
                release.yml release-dispatch.yml; do
  newest "$workflow" 'true' \
    | while IFS=$'\t' read -r conclusion url date; do
        case $conclusion in
          failure|timed_out|startup_failure)
            add "failed-$workflow" "\`$workflow\` failed — [run from $date]($url)." ;;
        esac
      done
done

# A workflow with two schedules hides one behind the other. On Mondays the
# lockfile update runs at 04:41 and the daily cooldown run at 06:17, so a
# failed update is no longer the newest run when this script looks at 07:37 —
# the cooldown run is green, and the lockfile stops moving without a report.
# So for that workflow the newest run in which the update job actually ran
# counts too — with the run's conclusion, which also covers the proposal job
# that follows the update. Jobs are read per run, newest first, until one did
# not skip.
newest_job() {
  local workflow=$1 job=$2 runs id run_conclusion job_conclusion
  grep -qxF ".github/workflows/$workflow" "$work/workflows" || return 0
  runs=$(gh run list --repo "$repo" --workflow "$workflow" --limit 20 \
           --json databaseId,status,conclusion \
           --jq '.[] | select(.status == "completed") | "\(.databaseId) \(.conclusion)"')
  while read -r id run_conclusion; do
    [ -n "$id" ] || continue
    job_conclusion=$(gh api "repos/$repo/actions/runs/$id/jobs" \
                       --jq ".jobs[] | select(.name == \"$job\") | .conclusion")
    case $job_conclusion in
      # Cancelled by hand says nothing about the update; look further back.
      ''|skipped|cancelled) continue ;;
    esac
    printf '%s\t%s\n' "$run_conclusion" "https://github.com/$repo/actions/runs/$id"
    return 0
  done <<< "$runs"
  # None of them ran the job: it was renamed, or the weekly schedule stopped.
  # Either way the lockfile is not moving, and silence would hide it.
  printf 'missing\t%s\n' "https://github.com/$repo/actions/workflows/$workflow"
}
newest_job lockfile-maintenance.yml "cargo update" \
  | while IFS=$'\t' read -r conclusion url; do
      # The same run may already be reported as the workflow's newest.
      grep -qF "($url)" "$found" && continue
      case $conclusion in
        failure|timed_out|startup_failure)
          add "failed-lockfile-update" "The weekly lockfile run (\`cargo update\` and its proposal) failed — [run]($url)." ;;
        missing)
          add "missing-lockfile-update" "None of the last 20 runs of [\`lockfile-maintenance.yml\`]($url) ran \`cargo update\` — the job was renamed or its schedule stopped." ;;
      esac
    done

# ── Workflows GitHub switched off ───────────────────────────────────────────
# For inactivity only: a workflow disabled by hand was disabled on purpose.
awk -F'\t' '$2 == "disabled_inactivity"' "$work/workflow-states" \
  | while IFS=$'\t' read -r path state; do
      add "disabled-$path" "\`$path\` is **$state** — re-enable it on the Actions tab."
    done

# ── Suppressions close to their expiry, on `dev` ────────────────────────────
limit=$(date -u -d "@$(( now + EXPIRY_DAYS * 86400 ))" +%Y%m%d)
for file in deny.toml .trivyignore.yaml; do
  gh api "repos/$repo/contents/$file?ref=dev" -H 'Accept: application/vnd.github.raw' \
    > "$work/$file" 2>/dev/null || { add "unreadable-$file" "\`$file\` on \`dev\` could not be read."; continue; }
  # No dated entry left is the goal, not an error: grep's "no match" (1)
  # passes, a real failure (2) still stops the script. `sed` takes the date out
  # because a second grep would answer 1 again, on empty input, and under
  # pipefail that stopped the script as soon as one of the files was empty.
  { grep -oE '(expires|expired_at:) *[0-9]{4}-[0-9]{2}-[0-9]{2}' "$work/$file" || [ $? -eq 1 ]; } \
    | sed -E 's/^.*([0-9]{4}-[0-9]{2}-[0-9]{2})$/\1/' | sort -u \
    | while read -r date; do
        if [ "${date//-/}" -le "$limit" ]; then
          add "expiry-$file-$date" "A suppression in \`$file\` expires on **$date** — recheck it, then delete it or argue for a new date."
        fi
      done
done

# ── The issue ───────────────────────────────────────────────────────────────
sort -u -o "$found" "$found"
keys=$(cut -f1 "$found" | tr '\n' ' ')
{
  echo "Kept by \`.github/workflows/watchdog.yml\`, which runs daily: updated in place, commented on when something new appears, and closed when everything is clear."
  echo
  cut -f2- "$found" | sed 's/^/- [ ] /'
  echo
  echo "Checked $(date -u +%Y-%m-%d). Details are in the linked runs, not here — the repository is public."
  echo
  echo "<!-- watchdog-keys: $keys-->"
} > "$work/body.md"

if $dry; then
  cat "$work/body.md"
  exit 0
fi

issue=$(gh issue list --repo "$repo" --label "$LABEL" --state open --json number --jq '.[0].number // empty')

if [ ! -s "$found" ]; then
  if [ -n "$issue" ]; then
    gh issue close "$issue" --repo "$repo" --comment "All clear on $(date -u +%Y-%m-%d)."
  fi
  echo "All clear."
  exit 0
fi

if [ -z "$issue" ]; then
  gh label create "$LABEL" --repo "$repo" --force --color B60205 \
    --description "Opened and closed by watchdog.yml" > /dev/null
  gh issue create --repo "$repo" --title "$TITLE" --label "$LABEL" \
    --assignee "${GITHUB_REPOSITORY_OWNER:?}" --body-file "$work/body.md"
  exit 0
fi

# An edit notifies nobody, so a problem that was not there yesterday gets a
# comment as well.
# A failed read stops the script rather than making every key look new.
body=$(gh issue view "$issue" --repo "$repo" --json body --jq .body)
old=$(grep -oE 'watchdog-keys: [^>]*' <<< "$body" | cut -d' ' -f2- | tr ' ' '\n' | sed '/^-*$/d' || true)
new=$(comm -13 <(printf '%s\n' "$old" | sort -u) <(cut -f1 "$found") | sed '/^$/d')
gh issue edit "$issue" --repo "$repo" --body-file "$work/body.md" > /dev/null
if [ -n "$new" ]; then
  {
    echo "New since the last check:"
    echo
    awk -F'\t' 'NR == FNR { k[$0]; next } ($1 in k) { print "- " $2 }' <(printf '%s\n' "$new") "$found"
  } > "$work/comment.md"
  gh issue comment "$issue" --repo "$repo" --body-file "$work/comment.md"
fi
echo "Issue #$issue updated."
