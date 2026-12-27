# Releasing

The runbook. Why the pipeline is shaped this way is [`ci-cd.md`](ci-cd.md); what
each workflow does is [`workflows.md`](workflows.md).

**You pick a version number. That is the whole manual part.** Everything
downstream — the image, the tag, the GitHub Release, the SBOM and reopening the
changelog — is automated. You never edit `main` or a tag by hand, and no bot ever
pushes to `main` or `dev`.

**Never edit the version in `Cargo.toml`.** The post-release housekeeping PR sets
it, together with `Cargo.lock`, through `scripts/set-workspace-version.sh`. Every
CI job runs `--locked`, and a manifest whose version the lock file does not know
fails with *"cannot update the lock file"* before a single test runs. That is how
the housekeeping PR arrived red the first time it ran.

## One-click release (recommended)

Actions → **Release (dispatch)** → *Run workflow* on **`main`** → pick `patch`,
`minor` or `major`.

It computes the next version from the higher of the last `v*` tag and the topmost
released changelog version, stamps `## [Unreleased]` as `## [X.Y.Z] - <today>`,
fixes the compare links, bumps the workspace version, and opens an auto-merging
PR into `main`. Owner-only — the first step refuses anyone else.

It refuses to run when:

- `## [Unreleased]` is **empty**. A version documenting nothing is worse than no
  release, because the changelog is what tells an operator whether to upgrade.
- the computed tag **already exists**.

Two things about the button look like bugs and are not:

- **It is only listed once the workflow file is on the default branch.** That is
  how `workflow_dispatch` works; a release workflow living only on `dev` has no
  button anywhere.
- **It only works on `main`.** The `release` environment holds the app's key and
  admits no other branch. The run uses `main`'s copy of the workflow, so a change
  to it takes effect one release later.

**On Fridays it may release a patch by itself**, when only dependencies or base
images moved: [`ci-cd.md`](ci-cd.md#automatic-patch-releases).

## Manual release (`dev → main`)

The same three steps by hand, and what you fall back to if the dispatch cannot
open its PR.

### 1. Pick the version and update the changelog, on `dev`

Rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`; the accumulated entries
stay under it. Pick `X.Y.Z` per SemVer — [`versioning.md`](versioning.md) says
what the number promises.

Then run `scripts/set-workspace-version.sh X.Y.Z`. It stamps `Cargo.toml`,
`Cargo.lock` and the three pages that name the current release in prose —
`README.md`, `AGENTS.md` and [`CONTRIBUTING.md`](CONTRIBUTING.md) — in one go,
so none of them is yours to edit by hand. The one-click path above already calls
it for you.

Two gates catch a skipped stamp rather than letting it ship: the **version gate**
compares `CHANGELOG.md` against `[workspace.package].version`, and check 8 of
`scripts/verify-design-package.sh` compares it against the three prose pages,
naming the file, the line and both versions.

### 2. Open the release PR `dev → main`

The **version gate** validates `X.Y.Z` before the merge is allowed: valid SemVer,
and strictly greater than the latest `v*` tag. A typo or a non-increasing version
fails the PR here rather than after the image is built.

### 3. Merge

A **merge commit**, not a squash — `dev → main` is the one place this repository
keeps history. That needs "Allow merge commits" enabled;
[`ci-cd.md`](ci-cd.md#repository-settings--maintainer-by-hand) has the full
settings checklist.

## What happens after the merge

```text
merge dev → main
      │
      ▼
ci.yml (main push)                          → Docker Hub  :latest  :0.2.0
      ├─ builds nothing new — tags the already-scanned digests
      ├─ mirrors the exact image to ghcr.io → ghcr.io/.../muninn.io :latest :0.2.0
      ├─ signs build provenance for the manifest digest
      └─ creates the git tag (release app)  → v0.2.0
                                                 │
                                                 ▼ (tag push)
release.yml
      ├─ re-runs the full suite with coverage at the tag
      ├─ GitHub Release v0.2.0
      │    • notes: CHANGELOG section + pull commands + manifest digest
      │      + the pinned Telegraf version + test summary
      │    • attaches test-report.md and muninn-0.2.0.cdx.json (SBOM)
      └─ opens a PR into dev that:
           • reopens a fresh ## [Unreleased]
           • fixes the compare links
           • bumps the workspace version (Cargo.toml AND Cargo.lock)
```

- The published image is **byte-identical** to the one that was scanned and
  system-tested. It is never rebuilt for publishing.
- `0.x` and any pre-release (`-rc.1`, `-beta`, …) are flagged **pre-release** on
  GitHub.
- The housekeeping PR **auto-merges** once its checks pass.
- The Release stops if the registry no longer serves the digest the tag records.
  A missing test report does not stop it — the notes stay silent rather than
  claim a verdict they cannot show.

## Verify a release

```bash
# Image on both registries, multi-arch (two entries), same digests:
docker buildx imagetools inspect docker.io/jschnabel/muninn:0.2.0
docker buildx imagetools inspect ghcr.io/joshua-schnabel/muninn.io:0.2.0

# The image was built by this repository's pipeline (releases after 1.0.0):
gh attestation verify oci://docker.io/jschnabel/muninn:0.2.0 \
  --repo joshua-schnabel/muninn.io

# Tag and GitHub Release exist:
git ls-remote --tags origin v0.2.0
gh release view v0.2.0

# The test report and the SBOM are attached:
gh release view v0.2.0 --json assets --jq '.assets[].name'

# dev was reopened for the next cycle:
gh pr list --base dev --search "prepare next cycle"

# The staging tags were cleaned up (needs Delete scope on DOCKERHUB_TOKEN):
docker buildx imagetools inspect docker.io/jschnabel/muninn:staging-linux-amd64
```

## When a release goes half-way

`release.yml` has a `workflow_dispatch` entry point taking an existing tag. It
does the same work the tag push would have done and creates nothing twice: a
draft left by a failed run is refreshed and published, a published Release is
left alone, and every step reads the tag rather than the branch the button was
pressed on.

Use it when a run failed part-way through and can no longer be rerun. If the
`tag` job itself failed, the image is out and only the tag is missing: rerun that
job.

**If `prepare-dev` failed**, `dev` lacks `main`'s release commits and the next
release PR will conflict. Branch from `dev`, `git merge origin/main`, resolve,
run `scripts/reopen-changelog.sh`, and merge that PR with a **merge commit**.

Do **not** cut a new version to fix a broken release run. The tag is fine; only
the work that happens after it is missing.

## Rules and gotchas

- **Never hand-push a `v*` tag.** Tags are created only by the pipeline, after
  every gate has passed. `refs/tags/v*` is not covered by branch protection, so
  three things stand in the way of a hand-pushed one: `ci.yml` does not trigger
  on tags at all, so no image is built or published; `release.yml` refuses a tag
  that does not point at a commit on `main`; and it refuses one that does not
  carry the `image-digest:` annotation the `tag` job writes, because a
  Release has to name the bytes it describes.
- **The version lives in `CHANGELOG.md` and nowhere else you touch.**
- **First release ever:** with no existing tag, the gate only checks that the
  version is valid SemVer — there is nothing to be greater than.
- **A `main` push without a version bump is safe.** The tag already exists, so
  the tag and release steps skip. Nothing breaks and nothing new is released.
- **Re-running a release run is safe** for the same reason.

## Related

- [`ci-cd.md`](ci-cd.md) — the pipeline and the secrets a release depends on
- [`workflows.md`](workflows.md) — `release.yml` and `release-dispatch.yml` job by job
- [`versioning.md`](versioning.md) — what the number you pick promises
