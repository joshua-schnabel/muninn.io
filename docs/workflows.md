# Workflows

A map of every workflow in `.github/workflows/`, written for both humans and AI
agents. Each entry says **when it runs**, **what it does**, and the **gotchas**.
The pipeline's rationale and the repository settings it needs are
[`ci-cd.md`](ci-cd.md); cutting a release is [`releasing.md`](releasing.md).

## Overview

| Workflow | Trigger | Purpose |
|---|---|---|
| `ci.yml` | every PR · push to `dev`/`main` · manual | Quality gates, build-once image, publish to Docker Hub + ghcr, provenance, release tag |
| `security.yml` | every PR · every push | ShellCheck, actionlint, Semgrep SAST |
| `auto-pr.yml` | push to any non-protected branch | Delete mis-named branches |
| `dependabot-auto-merge.yml` | Dependabot PRs | Retarget security updates onto `dev`; auto-merge patch and minor bumps; assign the rest to the maintainer |
| `dev-catchup.yml` | hourly · manual | Start CI and Security on `dev` for a commit no push started them for; look again at a crate or action update that was too young; start `security-release.yml` |
| `release.yml` | `v*.*.*` tag push · manual | GitHub Release, SBOM, test report, housekeeping PR |
| `release-dispatch.yml` | manual, owner-only · Fridays | One-click release: pick patch/minor/major; automatic when only dependencies moved |
| `lockfile-maintenance.yml` | Mondays · manual | A full `cargo update` to releases at least 48 hours old, as one auto-merging PR |
| `security-updates.yml` | every 12 hours · manual | An auto-merging PR that moves only what a known vulnerability affects |
| `security-release.yml` | from `dev-catchup.yml` · every 12 hours · manual | A patch release as soon as `dev` fixes a vulnerability the published release has |
| `binary-pins.yml` | daily · manual | An auto-merging PR that moves Telegraf to a release at least 48 hours old |
| `tool-pins.yml` | Wednesdays · manual | A PR that moves the tool pins Dependabot cannot see |
| `advisories.yml` | daily · manual | `cargo deny check advisories` against `dev` and `main` |
| `image-scan.yml` | daily · manual | Trivy against the published `:latest` and `:dev` |
| `watchdog.yml` | daily · manual | One issue that lists everything needing the maintainer |

Dependency updates are configured in `.github/dependabot.yml` — one grouped PR
each for cargo and docker, two for github-actions (GitHub's own actions, and
everyone else's), all targeting `dev`. That is
Dependabot config, not a workflow.

## `ci.yml` — quality gates and publish

**Runs on** every pull request, pushes to `dev`/`main`, and by hand. A manual run
on `dev` publishes like a push to `dev`; on any other ref it only runs the gates.

Each job has one responsibility, and the pipeline runs in three stages —
**Source**, **Image**, **Release** — separated by the two fan-in gates below.
Job display names carry the stage as a prefix; the gates themselves do not, and
must not (they are the required checks). `needs` orders everything.

1. **`check`** — the tests of `scripts/release-version.py`, `cargo fmt --check`,
   `cargo clippy -D warnings -W deprecated`, and `cargo lint-code`, which denies
   `unwrap()`, `expect()`, `panic!` and `unsafe` outside the tests.
2. **`test`** — `cargo test --workspace --locked` on stable **and** beta. Beta is
   a non-blocking canary. It fetches the pinned Telegraf binary first, without
   which the unix-only tests skip loudly.
3. **`msrv`** — `cargo check --workspace --all-targets --locked` on the floor
   declared by `rust-version` in `Cargo.toml`, read from the manifest rather
   than repeated in the workflow. Neither the stable/beta matrix nor the Docker
   builder was ever compiling it. Resolver 3 is MSRV-aware and holds a
   dependency back rather than demand a newer compiler, so a broken floor does
   not announce itself — it quietly keeps the project on an older crate.
4. **`supply-chain`** — `cargo deny check`: licences, banned crates and registry
   sources always block. Advisories block by
   [gate mode](ci-cd.md#the-two-gate-modes): into `dev` only those the change
   introduces, everywhere else all of them.
5. **`coverage`** — `cargo llvm-cov --fail-under-lines 80`, workspace-aggregate
   line coverage. Uploads `lcov.info` and writes the percentage into the job
   summary, computed from the file's `LF`/`LH` records. Depends on `check`,
   **not** on `test`, so it runs alongside the two toolchain legs: it runs the
   whole suite itself under instrumentation, so waiting for `test` added no
   confidence — only a full suite's duration on the critical path, part of it
   spent on the beta leg, which cannot block anything.
6. **`reference`** — muninn's own gate, and the one that catches what no Rust
   test can see. It verifies that the pinned Telegraf still accepts
   `docs/reference/telegraf.reference.conf` (the anchor every snapshot is
   measured against — if it drifts, the snapshots still pass and the artefact is
   wrong), re-checks the ordering fixtures behind
   [ADR-0007](adr/0007-tagdrop-and-render-order.md), cross-checks every
   `plugin.option` in [`modules.md`](modules.md) against the pinned
   `sample.conf` ([R5](risks.md)), and compares the pinned checksums with
   upstream's.
7. **`version-gate`** — the top `CHANGELOG.md` version must be valid SemVer and
   strictly greater than every `v*` tag by SemVer precedence
   (`scripts/release-version.py`). Enforces **only** in a release
   context and is a no-op pass otherwise. It must always *run* rather than skip:
   `source-gate` counts anything that is not `success` as a failure, so a skip
   here would fail the gate and take `build` with it. Being in that gate is also
   what makes an invalid release version fail before the expensive image build.
8. **`build`** (matrix, per architecture, **native** runner) — builds the image
   exactly once into `image.tar` and uploads it as an artefact.
9. **`scan`** (matrix) — Trivy against that artefact: a full SARIF pass to the
   Security tab, a pass on fixable CRITICAL/HIGH reading
   `.trivyignore.yaml` that blocks by the same gate mode — into `dev` it is
   compared with the published `:dev` image — and a CycloneDX SBOM kept for 90 days.
10. **`integration`** (matrix, native runner) — the whole stack against a real
    database, plus the container suite that proves the image runs under the full
    hardening.
11. **`updates`** (matrix) — the updates and image-updates modules against real
    host trees. Separate from `integration` because building the Debian and
    Ubuntu fixture trees is minutes of apt work that should not sit in front of
    the stack test.
12. **`source-gate`** and **`image-gate`** — the two jobs the branch ruleset
    actually names, and the boundaries between the stages. Each depends on a
    group of the jobs above and fails if any of them did not report `success`;
    neither runs a build or a test of its own. Each also writes its members and
    their results as a table to the run summary, before deciding — so a failing
    stage still says which member failed, on the page somebody actually reads.
    They exist because a check that is not in the required set is only an
    *indicator*: it goes visibly red and blocks nobody, which is the state
    `MSRV`, `Version gate`, `Telegraf reference & docs` and both `Updates
    module` legs were in. Requiring a fan-in job instead makes coverage follow
    `needs`, which this file has to maintain anyway to order itself — and since
    `build` and `push` depend on their gate rather than re-listing its members,
    each stage's membership is written down exactly once. Both carry
    `if: always()`, and that is load-bearing twice over: without it a gate whose
    dependency failed would be *skipped*, a skipped required check counts as
    satisfied — green in exactly the case it exists for — and a gate that can be
    skipped would be an unreliable thing for `build` to depend on. `push` and
    `publish` are deliberately not in either gate, because a `push`-only job
    reports `skipped` on a pull request.
13. **`push`** (matrix, push or a dispatch on `dev`) — needs `image-gate`, so it sees the
    scanned, integration-tested and updates-tested bytes and nothing else;
    skopeo copies the tarball to a staging tag by digest. Skipped on PRs, so
    registry credentials are never reachable there. Its `if:` narrows the job to
    those events without loosening the dependency — an `if:` carrying no status
    function leaves the implicit `success()` on `needs` in place.
14. **`publish`** (same condition) — checks that it was handed exactly two
    digests, assembles the multi-arch manifest from them, mirrors it to ghcr with
    `skopeo copy --all`, and deletes the staging tags. It publishes **no new
    bytes**.
15. **`attest`** — has GitHub sign build provenance for the manifest digest. Its
    own job, so no third-party action shares the token that signs.
16. **`tag`** (`main`, new version only) — pushes `vX.Y.Z` with the release app's
    token, annotated with the manifest digest. Last, so no tag exists for an
    image that failed any step before it.

**Gotchas**

- **No checkout in this file keeps its credentials** except the one in `tag`,
  which exists to push. See [`ci-cd.md`](ci-cd.md#what-can-reach-a-credential).
- The tag is pushed by the release app. With `GITHUB_TOKEN`, GitHub's recursion
  guard means `release.yml` never fires — which is exactly what happened to
  v0.1.0.
- `updates` cell S11, a real host through WSL, **skips** on a runner and says so.
  A skip is counted and printed separately from a pass, because a skip that
  reads like a pass is worse than no cell at all.
- The staging-tag cleanup needs the Docker Hub token to carry the **Delete**
  scope. Without it the step reports HTTP 403 and the `staging-*` tags survive
  every run.

## `security.yml` — ShellCheck, actionlint, Semgrep

**Runs on** every PR and every push. It needs no build, so feedback arrives on
feature branches before a PR exists.

- **`shellcheck`** — `scripts/*.sh` and `scripts/fixtures/*.sh` at severity
  `warning`. The shell here is not glue: those scripts are the three system test
  suites and the fixture builders, and a quoting bug in one of them is a test
  that passes without testing. Semgrep has no registry ruleset for shell
  (`p/bash` and `p/shell` are both 404).
- **`actionlint`** — the workflows: unknown `uses:` inputs, bad `needs`, and
  shell errors inside `run:` blocks — the half ShellCheck above does not cover.
- **`semgrep`** — a full pass to SARIF that never blocks, then a blocking pass on
  ERROR severity. Rulesets `p/rust` and `p/secrets`.
- **`security-gate`** — the fan-in job the ruleset names, failing if any of the
  three above did not report `success` and writing their results to the run
  summary either way. Same `if: always()` reasoning as `ci.yml`'s two gates,
  though unlike those it orders nothing — nothing follows it in this file, so it
  exists purely to be the required check. This file is where the omission was
  real: all three scanners went red without blocking a merge, and requiring one
  job covers them and whatever is added next.

**Gotchas**

- `security-events: write` is scoped to the `semgrep` job. ShellCheck and
  actionlint only read the tree, and actionlint additionally mounts it into a
  container.
- Findings suppressed by a reviewed in-code `// nosemgrep: <rule>` comment are
  stripped before the SARIF upload. GitHub ignores SARIF's `suppressions`
  property, so they would otherwise stay open in the Security tab forever.
- Both the Semgrep and actionlint images are pinned by digest in
  `.github/tool-pins.env`, because Dependabot does not update `docker run`
  references (dependabot-core#5819). See [`ci-cd.md`](ci-cd.md#tool-pins).
- Trivy is **not** here. It lives in `ci.yml`'s `scan` job so it scans the exact
  image that ships.

## `auto-pr.yml` — the branch janitor

**Runs on** a push to any branch except `main`, `dev`, `dependabot/**`,
`release/**` and `maintenance/**`.

A branch that does not match `feature|fix|chore|docs|test/…` is **deleted**, and
that is the whole workflow. The local branch is untouched, so nothing is lost —
but the push is undone.

The ignored prefixes belong to something that manages its own branches, and the
naming rule would delete them on sight. `maintenance/**` belongs to
`lockfile-maintenance.yml` and `tool-pins.yml`.

**Gotchas**

- The deletion is immediate and asks for no confirmation.
- It opens no pull request. It used to, and a pull request authored by
  `github-actions` parks its checks until somebody approves the run. Open yours
  with `gh pr create --base dev`.
- `contents: write` is all it holds, and it checks nothing out. The branch name
  is chosen by whoever pushes, so it arrives through `env:` and never as an
  inline `${{ }}`.

## `dependabot-auto-merge.yml` — Dependabot policy

**Runs on** `pull_request`, but acts only when the author is `dependabot[bot]`.
Three things in one job on purpose: they act on the same event and each depends
on what the one before did, so separate workflows would race. Only the newest run
of a PR counts, and its first step takes back an auto-merge enabled for an earlier
commit.

### 1. Retarget a security update onto `dev`

`target-branch: dev` in `dependabot.yml` covers **version** updates only.
Security updates ignore it and always open against the **default branch**, and
no setting changes that — the only supported lever is which branch is the
default. That is why this job exists.

Left alone, such a PR merges a lockfile into `main` that `dev` has never seen,
and the next `dev → main` release merge reverts it — silently, because a
reverted dependency bump looks like any other diff. huginn.io#51 was exactly
that.

The job moves the PR's base to `dev` and then asks Dependabot to **recreate**
it. The recreate is the part that matters: Dependabot resolved the manifest
against `main`, so the branch carries `main`'s idea of the lockfile, and against
a `dev` that has moved on that can be a **downgrade** — #51 proposed
`rustls-webpki` 0.103.10 while `dev` already carried 0.103.13. Rebuilding
against the new base fixes that, and if the advisory is already fixed on `dev`
Dependabot closes the PR itself.

A security update is recognised by its **base branch**: every ecosystem in
`dependabot.yml` sets `target-branch: dev`, so a Dependabot PR against `main` is
one by construction. It used to be recognised by `ghsa-id` in the
`fetch-metadata` output, which stays empty without a token that may read
Dependabot alerts — so the step always skipped.

### 2. Auto-merge, once the PR is on the right branch

- **Patch and minor** get `gh pr merge --auto --squash`; the merge completes once
  the required checks are green.
- **Crates** also have to be at least 48 hours old, every one the PR adds to
  `Cargo.lock`, by the date in the crates.io index. Dependabot's cooldown covers
  only the version it picks, not the one Cargo then locks
  (dependabot-core#16428). A PR that is too young is looked at again 48 hours
  later, through `dev-catchup.yml`.
- **Major** bumps are left for review. Each gets a PR of its own, so it does not
  hold back the patch and minor updates of its ecosystem.
- **Third-party GitHub Actions** are left for review, whatever their semver step.
  An action runs inside the jobs that hold credentials, and pinning by SHA does
  not help against a malicious new release whose SHA Dependabot proposes itself.
  The exception is a patch or minor that fixes a known vulnerability: queued once
  it is 48 hours old, at any severity.
- `actions/*` and `github/*` are queued like crates, 48 hours old, or at once for
  a critical fix.
- `scripts/action-update.sh` decides both, from the diff and GitHub's API: the
  Advisory Database lists something for the old version and nothing for the new
  one, the release's tag points at the proposed SHA, and nothing but `uses:` lines
  changed. A tag that is not part of an immutable release can be moved, so for a
  third party the 48 hours then also count from the pull request. The script is
  read from the base commit, so a PR cannot bring its own.
- An action that was too young is looked at again like a crate, but
  `dev-catchup.yml` starts the PR's CI again first. Once every check is green
  there is nothing to queue for; `gh` would merge directly, and GitHub does not
  let `GITHUB_TOKEN` merge a changed workflow that way. An auto-merge that GitHub
  completes itself is allowed.
- A **base image** is classified from the Dockerfile's diff, because
  `fetch-metadata` misreads a `FROM` with tag and digest. Only the digest
  changed: patch. Same image, first number and suffix: minor. Anything else
  waits for review.
- The merge is requested for the exact commit that was classified
  (`--match-head-commit`), so a later push cannot ride along.
- A **just-retargeted** PR is deliberately *not* queued in the same run. The
  guard is `base.ref == 'dev'`, which the event payload still reports as `main`
  at that point; the run that follows the recreate picks it up normally. Seeing
  the rebuilt diff before it merges is the point.

### 3. Assign what is left

A PR that was not queued is assigned to you, with a comment that says why: an
action update that needs a decision, a major, a security update younger than 48 hours, or a run
that failed. GitHub notifies an assignee, by mail if your notification settings
say so. A routine crate bump or an action that is only too young is not
assigned.

**Gotchas**

- `--auto` only *queues* the merge, and does nothing at all unless "Allow
  auto-merge" is enabled on the repository.
- The merge counts as `GITHUB_TOKEN`'s, so the push to `dev` starts no
  workflow. `dev-catchup.yml` starts the missing runs.
- The retarget cannot loop: the `base.ref == 'main'` condition makes it a no-op
  once the PR has been moved.
- This is a workaround for a platform behaviour, not a fix. Making the
  integration branch the default branch would remove the need for it entirely —
  that trade is in [`ci-cd.md`](ci-cd.md).

## `dev-catchup.yml` — runs for commits that started none

**Runs** hourly, or by hand. If `dev`'s head commit is older than 15 minutes and
has no push or dispatch run of `ci.yml` or `security.yml`, it starts the missing
one. A failed run counts as a run; it is not restarted.

**Gotchas**

- Schedules run the default branch's copy, so it does nothing until a release
  has carried it to `main`.
- Its token may start workflows, so it must stay free of checkouts, repository
  scripts and third-party actions.

## `release.yml` — Release, SBOM, and next-cycle prep

**Runs on** a `v*.*.*` tag push (created by `ci.yml`'s `tag` job), or manually
via `workflow_dispatch` with an existing tag.

1. **`resolve`** — validates the tag and splits it into `tag` and `version`.
   Both triggers land here, so no later job has to know which one fired, and the
   dispatch input is validated once before it reaches a shell, a checkout and a
   registry reference.
2. **`test-report`** (`contents: read`) — re-runs the full suite with coverage at
   the tag and uploads `test-report.md` and `test-summary.md`. It is a separate
   job because it runs cargo, and the job that attaches the report can write to
   the repository. Report generation is best-effort: a formatting bug must not
   withhold a Release whose tests passed.
3. **`image`** (`contents: read`) — reads the manifest digest from the tag's
   annotation, stops unless the registry still serves exactly that digest, and
   generates the SBOM from it. Separate because Trivy is third-party code.
4. **`github-release`** (`contents: write`) — refuses a tag that is not on
   `main`, then creates the Release as a **draft**: notes from the version's
   `CHANGELOG.md` section, pull commands, digest, the Telegraf version from the
   Dockerfile, and the test summary if there is one. It attaches the report and
   the SBOM and publishes last, because a published Release can be immutable. A
   re-run refreshes a draft and leaves a published Release alone.
5. **`prepare-dev`** — merges `main` back into `dev` so the release commits enter
   its ancestry, then opens an **auto-merging PR into `dev`** that reopens a
   fresh `## [Unreleased]`, repoints the compare links, and bumps the workspace
   version through `scripts/set-workspace-version.sh`. It pushes only to a
   `release/*` branch, which `auto-pr.yml` ignores. The PR is merged with a
   **merge commit**, not a squash — a squash would flatten the back-merge to one
   parent and undo the reason it is there.

**Gotchas**

- Never hand-push a `v*` tag; it would produce a Release around every gate.
- Steps read `needs.resolve.outputs.tag`, not `github.ref_name` or `github.sha`.
  On a dispatch the latter two describe the branch the button was pressed on,
  which would make "refuse tags that are not on main" vacuous and the test report
  describe code the release does not contain.
- The version bump writes `Cargo.toml` **and** `Cargo.lock`. Bumping only the
  manifest makes every `--locked` job fail before a test runs — which is how the
  housekeeping PR arrived red the first time.
- `prepare-dev` does nothing for a tag that is not the tip of `main`, so
  repairing an old Release cannot stamp `dev` with an old version.
- If it fails, the release is complete but `dev` lacks `main`'s commits, and the
  **next** release PR conflicts. That happened after v1.0.0. Finish the
  back-merge by hand, with a merge commit.

## `release-dispatch.yml` — one-click release, owner-only

**Runs on** manual `workflow_dispatch` with a `bump` input
(`patch`/`minor`/`major`), started on `main`, and on Fridays by schedule. The
scheduled run releases a patch only if
[nothing but dependencies moved](ci-cd.md#automatic-releases).

- On a manual run the first step asserts
  `github.actor == github.repository_owner`; anyone else gets a hard error.
- Computes the next version from the higher of the last `v*` tag and the top
  changelog version, read through the validating
  `scripts/changelog-version.sh`.
- Refuses an **empty** `## [Unreleased]` and an already-existing tag. A version
  that documents nothing is worse than no release: the changelog is what tells an
  operator whether to upgrade.
- Stamps the changelog and the workspace version, then opens an auto-merging PR
  into `main` with `--merge` — `dev → main` is the one place this repository
  keeps history.

It is an entry point, not a second release path: it produces the same PR the
manual flow does, and every gate still runs on it.

## The scheduled workflows

These workflows keep the project current and say when something is wrong without
anybody pushing. What they have in common:

- **A schedule runs the default branch's copy.** A change to one of them does
  nothing until a release has carried it to `main`. Start it by hand there
  (`workflow_dispatch`) to try it.
- **None is a required check, and none may become one.** They can turn red
  without a commit, which would block every pull request.
- **GitHub disables schedules** in a public repository after 60 days without
  activity. The watchdog reports that, unless it is the one that was disabled.

### `lockfile-maintenance.yml` — the crates Dependabot cannot reach

Dependabot proposes direct dependencies only. On Mondays this runs a full
`cargo update` on `dev`, held to `rust-version`, and opens or refreshes one PR
from `maintenance/lockfile`. The PR lists every crate the floor held back, because
[`AGENTS.md`](../AGENTS.md) §7 says to raise the floor rather than keep such a crate.

Cargo itself passes over releases younger than 48 hours, so the PR does not wait:
auto-merge is on as soon as it is open. `scripts/update-lockfile.sh` leaves out a
locked crate that is younger than that, because Cargo would downgrade it.

- The job that resolves has no key, and the job that holds the key checks nothing
  out and runs no third-party action. It signs only on top of the current `dev`; if
  `dev` moved in the meantime the run fails. The next scheduled run tries again, or
  start a new one: *Re-run failed jobs* reuses the old commit and fails too. The same
  holds for `security-updates.yml`, `binary-pins.yml` and `tool-pins.yml`.
- The branch is moved by force. A commit pushed to it by hand is lost.

### `security-updates.yml` — repairing what a scan reports

Every 12 hours it checks `dev`: `Cargo.lock` against RustSec, the `:dev` image
against Trivy's fixable critical and high findings. If a fixed release exists,
`scripts/security-update.sh` moves the affected crates, the base image to the
rebuilt digest of the same tag, or Telegraf, and nothing else. A Telegraf
release is scanned before it is taken. The PR comes from
`maintenance/security` and merges by itself.

- **A fix waits 48 hours, a critical one does not.** Critical is what Trivy or the
  GitHub Advisory Database calls critical. An unknown severity counts as not
  critical; a lookup that fails, fails the run.
- **A fresh release is the second choice.** Also for a critical finding, a release
  older than 48 hours is taken if it fixes it.
- **What it cannot fix it leaves:** no release yet, or one that needs a change in
  `Cargo.toml` or a newer Rust. The daily scans stay red then, and the watchdog
  reports them.

### `security-release.yml` — not waiting for Friday

Compares the published release with `dev`. If `dev` no longer has a finding the
release still has, it calls `release-dispatch.yml` for a patch release, with the
same rules and gates as on Friday. `dev-catchup.yml` starts it within the hour
once a `dev` commit with changed dependencies is green.

**A finished feature on `dev` that is not released yet holds it.** The run then
fails and the watchdog reports it: releasing is your decision. There is no way
around `dev` on purpose, `main` changes only through it. That is why a feature
stays on its branch until it is finished.

### `binary-pins.yml` — Telegraf

Looks every day for a Telegraf release that is newer than
[`binary-pins.env`](../binary-pins.env) and at least 48 hours old.
`scripts/binary-pins.sh` takes it only if the checksum beside the download, the
one in the release notes and the bytes agree.

- **Patch and minor merge by themselves**, and the next automatic release carries
  them. **A major is assigned to you.**
- **A PR that stays red** means the new Telegraf does not fit: a documented option
  is gone, or the reference configuration is refused. The watchdog reports it after
  ten days.

### `tool-pins.yml` — the versions in `.github/tool-pins.env`

On Wednesdays it looks for new releases of cargo-llvm-cov, actionlint and Semgrep,
takes one once it has been out for 48 hours, and opens a PR from
`maintenance/tool-pins`, assigned to you. It is **never merged automatically**: these tools run in
CI as third-party code.

### `advisories.yml` — findings against a tree nobody touched

An advisory becomes true about a lockfile that has not changed, so the gate in
`ci.yml` cannot report it. This checks `dev` (what the next release ships) and
`main` (what users run) every day. A red run's summary lists the steps to take.

### `image-scan.yml` — the same for the published images

Trivy on `:latest` and `:dev`, both platforms, read from ghcr, with the blocking
scan's rules and the `.trivyignore.yaml` of the branch each image came from.

### `watchdog.yml` — one issue instead of a mail per failure

`scripts/watchdog.sh` collects what needs you into one issue labelled `watchdog`:
updated in place, commented on when something new appears, closed when all is clear.
It reports update PRs open for more than ten days, a security update open for more
than one, stuck release PRs, red runs on
`dev` and `main`, failed scheduled and release runs, disabled schedules, and
suppressions that expire within 21 days.

- It names runs and pull requests, never a vulnerability: the repository is public.
- It fails closed. An API error fails the run, and a failed run says so in the issue.
- `bash scripts/watchdog.sh --dry-run` prints the issue and changes nothing. It
  needs `GH_REPO`, `gh`, `jq` and GNU `date`.

## Related

- [`ci-cd.md`](ci-cd.md) — why the pipeline is shaped this way, and the repository settings it needs
- [`releasing.md`](releasing.md) — the release runbook, both paths
- [`CONTRIBUTING.md`](CONTRIBUTING.md) — branching and commit conventions
