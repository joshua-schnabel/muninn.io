# Changelog

All notable changes to this project are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The release pipeline reads the version from this file — see
[`docs/ci-cd.md`](docs/ci-cd.md). Never hand-push a `v*` tag.

## [Unreleased]

## [1.1.5] - 2026-12-30

### Security

- **A private key file is checked like any other secret.** One that is empty or unreadable stops the start with an error that names it, and one that others can read causes a warning.
- **A password in `outputs.influxdb.url` causes a warning** and is masked in messages. Use `token_file` instead.
- **Text from Telegraf, apt, the Docker daemon or a registry can no longer control the terminal or forge a log line.** Control characters are shown as escapes.

### Changed

- **CI now rejects code that could abort muninn on an expected failure.** The rule existed, but nothing checked it. Behaviour is unchanged.

## [1.1.4] - 2026-12-30

### Security

- **The automatic merge of workflow action updates is stricter and now works after the 48-hour wait.** An update that changes anything beyond the version of an action goes to the maintainer. The image itself is unchanged.

## [1.1.3] - 2026-12-30

### Security

- **A security fix for a third-party workflow action no longer waits for the maintainer.** It merges once it is 48 hours old and every gate passes. Any other update of such an action is still read by a person.

## [1.1.2] - 2026-12-29

### Changed

- **Dependencies updated.** The weekly lockfile update, with releases at least 48 hours old.

### Security

- **The automatic update pull requests are checked before they are signed.** The pipeline now accepts only what such an update may change, lifts the 48-hour wait only for a release that fixes a critical vulnerability, and ignores pull requests from forks when it looks for its own.

## [1.1.1] - 2026-12-29

### Changed

- **Dependency updates wait 48 hours, once, and what needs a decision is assigned to the maintainer.** Cargo applies the minimum age itself in the weekly lockfile update, so that pull request no longer sits for three days. A major version gets a pull request of its own instead of holding back its group.
- **Telegraf keeps itself current.** A patch or minor release of Telegraf is taken 48 hours after its publication if every gate passes, and ships in a patch release of muninn. Version and checksums are in one file, `binary-pins.env`.

### Security

- **A known vulnerability is fixed and released without waiting for the week.** Every 12 hours the pipeline looks for one with a fix, updates only what is affected, and starts a patch release once `dev` is green. A fix waits 48 hours; one for a critical vulnerability does not wait.

### Fixed

- **No crate younger than 48 hours merges unattended.** Dependabot's cooldown covers the version it picks, not the one Cargo writes into `Cargo.lock` (dependabot-core#16428), so one pull request locked a release that was nine hours old. Every new lock entry is now checked against the crates.io index.
- **The weekly lockfile pull request lists its changes again.** Colour codes in Cargo's output kept the list of updated crates, and of those held back by `rust-version`, empty.

## [1.1.0] - 2026-12-28

### Security

- **The CI/CD pipeline was audited for the first time, and four of its five findings are closed here.** `docs/security-audit.md`'s 2026-08-08 pass excluded "the CI pipeline (covered in `ci-cd.md`)" from its scope, and that exclusion had never been lifted — `ci-cd.md` describes what the pipeline does, which is not a review of what it exposes. The same pass asked to be re-run "after any change to the renderer, the Docker client, or the secret path", and since then all three moved. The document now carries both passes, newest first, with the older one unchanged.

  **M-02 — a registry password was outside the redactor.** `Config::redactor()` scrubs Telegraf's output of the secrets the configuration holds, and `registry_auth` passwords were not among them — not through an oversight in a list, but because the normalised model holds a `password_file` *path* and the value is read much later, by the code that builds the header. There was nothing in `redactor()`'s reach to add. `image_updates` runs through `inputs.exec`, so `muninn image-check`'s stderr is a Telegraf log line, which is exactly the text this redactor exists to scrub. Not a live leak — `Secret` renders `***` and errors name paths — so this is defence in depth, the same shape as M-01. Sharper is that the test written to prevent it could not have caught it: a credential stored as a path never appears in a configuration `every_resolved_secret_is_redactable` can build, while the doc comment above the redactor claimed it "walks a configuration with every credential set". The redactor is now assembled where the whole credential set is known, both doc comments say what they can and cannot cover, and the new test fails against the old code — checked both ways rather than assumed.

  **M-03 — nothing checked that the published bytes were the built bytes.** The property this pipeline is built around, restated in `AGENTS.md`, `ci-cd.md` and `ci.yml`'s own header, is that the image is built once per architecture and every later job consumes that same artefact. No checksum was recorded on the way out and none compared on the way in, so a load-bearing claim of identity rested entirely on GitHub's artefact store behaving. `build` now records the tarball's SHA-256 and all four consumers verify it — not only `push`, because "scanned, tested and published are identical" is several claims and checking once at the end would leave the rest assumed.

  **M-05 — write permissions were granted to a whole workflow.** `dependabot-auto-merge.yml` declared `contents: write` and `pull-requests: write` at workflow scope. One job today, and a second one added later would have inherited both without anyone deciding it. `release-dispatch.yml` already states the rule in a comment on its own job-scoped block; one file did not follow it.

  **M-06 — the push credential passed through an external process's argv.** `ci.yml`'s tag-push step explains at length that the token is kept out of the remote URL because "a URL is argv, and argv is readable by anything else on the machine", and then handed it to `git config` as an argument and left it in `.git/config` until a trap removed it. The exposure is ambient — `actions/checkout` does the same — but this is the one occurrence the repository controls, in the step that argues against it. It goes through `GIT_CONFIG_COUNT` on the `git push` itself now: environment rather than argv, nothing written to disk, and one fewer cleanup path that has to run.

  **M-04 was published wrong, and the correction is the most useful part of the pass.** It asserted that an unattended `semver-minor` merge could carry a version published an hour ago into `dev` and from there into a `:dev` image. It cannot: `.github/dependabot.yml` has carried `cooldown: default-days: 3` on all three ecosystems since 2026-08-03, security updates exempt — a stronger control than the review could have recommended, because a pull request Dependabot never opens is also a dependency CI never compiles. The review read the six workflow files and not the Dependabot configuration, which is where the control lives, and `docs/ci-cd.md` states it in plain text. What survives is much narrower and stays open under its own name: the cooldown gates the dependency Dependabot *proposes*, and with the scope deliberately at direct dependencies, a three-day-old crate resolves its own requirements, so a transitive version published yesterday can in principle enter `Cargo.lock` behind it. *In principle* is the whole claim, and it is stated that way deliberately: whether the cooldown considers transitive resolution was inferred rather than read or measured, and the example first cited does not support it — on #62 the lock file gained `clap_builder` alongside `clap`, but both were published in the same minute, which shows transitives moving rather than one escaping the wait. A merge-time check over every new lock entry was written and discarded: it duplicated the native cooldown for almost every case, protected less than it does, and cost a scheduled sweep, a label and a wider token scope for a residual that narrow. The original finding is kept in full beneath the corrected one.

  Also recorded: **a candidate that was withdrawn** — the GPG passphrase file is written under `umask 077`, not at the default — and a "checked and found sound" section covering expression handling, action pinning, fork isolation, the absence of `pull_request_target`, credential passing, the signing material, and why `prepare-dev` may keep its checkout credential when `publish` may not.

### Added

- **The project watches itself between pushes.** `advisories.yml` and `image-scan.yml` check `dev`, `main` and the published images every day, because an advisory or CVE becomes true without a commit. `lockfile-maintenance.yml` proposes a weekly `cargo update` for the crates Dependabot does not reach and merges it after a three-day wait and a recheck; `tool-pins.yml` proposes new CI tool versions and leaves the merge to a human. `watchdog.yml` collects everything that needs the maintainer in one issue. All five start working with the first release that contains them.

- **Three fan-in gates, so that everything CI runs is also something CI blocks on.** A status check that is not in the branch ruleset's required set is an *indicator*: it runs, it goes visibly red, and it stops nobody. Keeping that set in step with `ci.yml` by hand is a step that is easy to skip and silent when skipped — and it had already been skipped here, four times over. `MSRV` ran on every pull request for a whole release without blocking one, and so did `Telegraf reference & docs` and both `Updates module` legs. `Version gate` was the one that mattered: the one-click release opens an **auto-merging** pull request, and auto-merge waits only for *required* checks, so the gate written to fail a bad release version was being bypassed by the very path it exists for. The ruleset now names `Source gate`, `Image gate` and `Security gate` instead, each deriving its verdict from its own `needs` — the same list the pipeline must maintain anyway to order itself, so a job is covered the moment it is wired in rather than the moment somebody remembers a repository setting invisible from the code. Each carries `if: always()`, which is load-bearing rather than defensive: without it a gate whose dependency failed is *skipped* rather than failed, and a skipped required check counts as satisfied — green by absence in exactly the case it exists for. `Tests (beta)` keeps its `continue-on-error`, so it reports success to `needs` and stays a canary, and `push`/`publish` are in no gate because a `push`-only job reports `skipped` on a pull request, which the gates treat as failure. Mirrors [huginn.io#89](https://github.com/joshua-schnabel/huginn.io/pull/89); the two projects are kept aligned deliberately.

### Changed

- **Telegraf is now 1.41.0.** The six expired `.trivyignore.yaml` entries (five for rclone, one for gRPC-Go) are deleted, because this release carries the fixes. One new entry, valid until 2027-01-31, covers a finding whose fix no Telegraf release carries yet; the file says why muninn does not reach the affected code. None of the breaking changes in Telegraf 1.40 and 1.41 touches the twelve plugins muninn renders; the one changed agent default, `skip_processors_after_aggregators`, was always written out explicitly. `serde_json` and `tokio` move past five RustSec advisories, and the base images are current. `unsafe-libyaml` and `humantime` are unmaintained with no version to move to and no known vulnerability; both only read the operator's own configuration file, and `deny.toml` accepts them until 2027-03-28.
- **Two CI checks retry a failed download instead of failing on the first one.** The plugin-option check reported existing options as missing when GitHub answered 503, and the `updates` fixtures failed without saying why. Both now try again, name the reason, and still fail if nothing works.

- **Releases no longer act as the maintainer, and a published image can be checked.** The release tag, commits and pull requests come from a GitHub App's one-hour token instead of `RELEASE_PAT`, and GitHub signs the commits instead of a GPG key. Every secret moved from the repository, where a run on any branch could read it, into environments that admit `dev`, `main` or release tags only. The image carries signed build provenance: `gh attestation verify oci://docker.io/jschnabel/muninn:<version> --repo joshua-schnabel/muninn.io`. The tag is pushed last, by a job of its own, and a Release is published only once its assets are attached. The release commit now includes the pages that name the current version; it left them out, so the next one-click release would have failed the project's own check.
- **A patch release can go out by itself.** On Fridays, if only `Cargo.lock` or the base images moved since the last release and `dev` is green, the pipeline releases a patch. Source, configuration or a Telegraf bump waits for the maintainer. The risk this accepts is written down in `docs/ci-cd.md`.
- **Which dependency updates merge without a human changed, and security updates now reach `dev`.** The step that moves a Dependabot security update from `main` to `dev` was keyed to an output that is always empty for this workflow's token, so it never ran; it goes by the base branch now. Third-party GitHub Actions no longer merge themselves, because an action runs inside the jobs that hold credentials; `actions/*` and `github/*` still do, in a group of their own, and actions are proposed monthly. A base-image bump is classified from the Dockerfile's diff, and a merge is requested only for the commit that was classified. `dev-catchup.yml` starts CI for a merge that started none, once a release has carried it to `main`. `auto-pr.yml` only deletes mis-named branches; it opens no pull request any more.
- **The gates follow the shared pipeline standard, and a change into `dev` is judged by what it adds.** An advisory or a fixable image finding published against something `dev` already carried failed every pull request, the update that would fix it included; every open pull request sat red that way through the autumn of 2026. Into `dev`, `Supply-Chain Security` now compares the advisories with the base commit and the Trivy scan compares with the published `:dev` image, and only what is new blocks. Into `main` both stay strict, expired suppressions included, so a release still cannot ship a finding nobody argued for. If the image base cannot be scanned, every finding counts as new. A deprecation no longer fails clippy, for the same reason. **The cost:** until the standard's daily scans are added, a finding already on `dev` is a warning in a run and an entry in the Security tab, and nothing more. The release stage is unchanged.
- **Release versions are ordered by SemVer precedence, and a hung advisory-database fetch is retried.** The version gate used `sort -V`, which places a final release *before* its own release candidate and would have refused it. The versions of cargo-llvm-cov, actionlint and Semgrep moved into `.github/tool-pins.env`, one validated file for the pins Dependabot cannot see.
- **The fan-in gates are the stage boundaries, not a verdict standing beside them.** `build` re-listed the source jobs in its own `needs`, so the membership of the source stage existed twice — once to order the pipeline and once for `Source gate` to judge it — and two copies of one list is a list that drifts. It already had: `msrv` was in neither copy. `build` now depends on `source-gate` and `push` on `image-gate`, so each stage is written down once, in the gate's `needs`. This is safe precisely because of the `if: always()` the gates already carried: a job that can never be *skipped* always resolves to a real verdict, so the jobs behind it are skipped exactly when their stage did not pass — and `push` keeps its `if: github.event_name == 'push'`, which narrows the job without loosening the dependency, since an `if:` carrying no status function leaves the implicit `success()` on `needs` in place. The three gate names are now a fixed surface in two places that cannot see each other, the ruleset and the workflow, and the workflows say so where somebody would be tempted to rename them.
- **The run page groups by stage.** GitHub has no stages of its own and draws the run graph from `needs` alone, so fourteen peer jobs read as fourteen peer jobs. Chaining through the gates gives the graph its columns; job display names carry a `Source ·` / `Image ·` / `Release ·` / `Security ·` prefix so the job list groups too; and each gate writes its members and their results as a table to the run summary — before deciding, so a *failing* stage still names the member that failed, on the page somebody actually reads it on. The three gate jobs deliberately keep their bare names: they are the required checks, and a renamed required check never reports again, which blocks every pull request indefinitely.
- **Coverage runs alongside the toolchain legs rather than behind them.** `coverage` depended on `test`, which meant it also waited for the beta leg — a canary that `continue-on-error` forbids from blocking anything. It buys nothing, either: `cargo llvm-cov --workspace` runs the whole suite itself under instrumentation, so the dependency was never about confidence, only about not spending a coverage run on a red push. It depends on `check` now, which takes a full workspace suite's duration off the critical path of every pull request. Both jobs remain in `Source gate`, so neither stops blocking.
- **`modules.image_updates.registry_auth` — and with it, private registries working at all.** ADR-0013 recorded that muninn needed no credential handling of its own, because asking the Docker daemon meant the daemon "already knows any registry credentials the host is configured with". That sentence was false and it was load-bearing. `docker login` never speaks to the daemon: it authenticates against the registry and writes the result into the **client's** `~/.docker/config.json`, and the Docker CLI then forwards the credential to the daemon in an `X-Registry-Auth` header on every request that needs one. The daemon stores none of its own — daemon-side credential storage has been requested upstream twice ([moby/moby#41706](https://github.com/moby/moby/issues/41706), [moby/moby#11820](https://github.com/moby/moby/issues/11820)) and implemented neither time. So the socket gave muninn the ability to ask, not the credentials to ask with, and **no authenticated registry worked** — not partially, not with a caveat.

  **Nothing had ever executed that claim.** Cells I1–I10 of `scripts/image-updates-test.sh` all use a public registry, where an anonymous distribution query succeeds, so it was never load-bearing in a test; and every unit test passed throughout, because they script the daemon's answers and a hand-written fake agrees with whoever wrote it. This is the same shape as the chunked-encoding bug, and it was found the same way: a new cell against a real daemon. I11 stands up a local `registry:2` behind htpasswd, pushes an image and logs the host in — and got `distribution_query_failed`, on both architectures.

  A registry host, a username and a `password_file` now go in the configuration, and muninn sends the header itself, **base64url**-encoded (RFC 4648 §5) as the daemon's decoder requires and as the API documentation still does not say ([moby/moby#33434](https://github.com/moby/moby/issues/33434)). Public registries need no entry and get no header, which is what keeps an anonymous lookup working.

  **The credential is not a flag.** The rendered `inputs.exec` command line is what Telegraf executes, so a credential there would sit in the generated configuration *and* in the process table. It is resolved inside the process that uses it — the agent, or `muninn image-check` reading its own `--config` — which is what this project's "secrets are file paths only" rule requires here. An entry whose file cannot be read is dropped with a message naming the registry and the path, never the contents, and only the containers on that registry are affected.

### Removed

- **`docs/release-1.0.md`, the 1.0 release gate.** It was a frozen snapshot of two review passes — twenty-three findings, every one of them still reading `**Status:** Open` — and 1.0.0 shipped twenty-two of them. Anyone opening the page read twenty-three blockers standing in front of a release that had already happened. It is deleted rather than annotated: the 1.0.0 changelog entry already names each finding it closed and says what the change was, which makes a second record of the same facts a thing to keep in step rather than a thing to read. The four pages that pointed at it — `AGENTS.md`'s doc map, `roadmap.md`'s *Before 1.0* section, `risks.md`'s related list and two citations in `security-audit.md` — no longer do.

  **The twenty-third finding was F-14**, authenticated-registry evidence for `image_updates`, and nothing recorded that it had been deferred rather than closed. It is closed above, in the same release: the evidence turned out to contradict the claim it was meant to confirm, and [R9](docs/risks.md) now records the measurement rather than the intention.

### Fixed

- **The system suites can no longer pass or fail by chance on a closed pipe.** They checked output with `echo … | grep -q` under `pipefail`. `grep -q` stops at the first match, so `echo` could fail on the closed pipe and turn a match into a non-match; in the checks that assert something is *absent*, that reads as a pass. They no longer pipe into a reader that stops early.

- **The secret-file documentation now says who has to own the file, not only what mode it should carry.** `0600` was prescribed and checked; ownership was neither, and it is the half that decides whether the file can be opened at all. A bind mount carries the host's uid straight through and the container runs as uid 10001, so a `0600` token owned by `root` or by the operator's own account is unreadable inside — muninn stops with exit code 11 naming a path whose permissions look exactly right. Found by the first CI run of cell I11: it wrote its password file `0600` as the runner user, muninn could not read it, the credential was dropped and the daemon was asked without a header — reporting `distribution_query_failed`, which is precisely the symptom the cell exists to detect. The fixture measured itself rather than the module. `docs/configuration.md` now gives the `chown 10001:10001` beside the `chmod`, and the suite records why its own fixtures are `0644`.

  **The invariant held throughout.** Every one of these failures reported `check_success=0` with a reason and no verdict. The module never claimed an image it could not resolve was up to date, which is the one thing that had to stay true while the rest of it did not. Cells I11–I13 are the acceptance test: a judged image, a rejected credential, an absent repository. Finding F-14; [R9](docs/risks.md) closes, and ADR-0013 carries a dated amendment.

- **The pages that named the current release no longer do.** `README.md`, `AGENTS.md` and `docs/CONTRIBUTING.md` still said `0.1.0` the morning after 1.0.0 shipped, and the README called it "a `0.x` release" while `versioning.md` already promised 1.x semantics. They link to the latest release now, so there is no number left to go stale.

- **The release's signing key is removed after the commit that needs it, not before.** The F-13 cleanup that deletes the private key and its passphrase from the runner was written as an `if: always()` step and placed above the step it was meant to follow, on the reasoning that it "cannot move to after the commit — the commit happens inside the step below". That reasoning was wrong about what `always()` does: it decides whether a step runs when an earlier one *failed*, and does not defer the step to the end of the job. Steps still run in file order, so every release imported the key, deleted it, and then asked git to sign — with `commit.gpgsign` and `user.signingkey` still configured. **v1.0.0 hit it**: the back-merge failed with `gpg: skipped "…": No secret key`, `dev` never received the release commits, and no housekeeping PR was opened. The release itself was complete and unaffected — the tag, the image, the SBOM and the notes all come from earlier jobs. The step is now last in the job, which is what `always()` was reaching for and could not express by itself.

- **A failed back-merge is no longer reported as a conflict when there is none.** Any non-zero exit from `git merge` printed "merging main into dev conflicts — dev moved during the release", so the one failure this job has actually had described a cause that did not exist and sent the reader to resolve a conflict that was not there. The handler now asks `git ls-files --unmerged` and only calls it a conflict when there are unmerged paths; anything else says so and points at git's own output. Both messages still state that the release is complete, which was the useful half.

## [1.0.0] - 2026-08-11

### Changed

- **A release is built and published once, and the Release names the bytes it describes.** `ci.yml` triggered on `v*.*.*` tags as well as branches, and `publish` creates the release tag as its last step — so a release built and published the image **twice**: once from the `main` push, once from the tag that push created. Two builds, two manifests, and one moving `:x.y.z` tag pointing at whichever run finished last, while `release.yml` — fired by the same tag — assembled the SBOM and the release notes from whatever the tag resolved to at that moment. Every gate stayed green, because nothing compared the two. **v0.3.0 shipped that way.** Found in huginn.io, which has the same pipeline shape and the same bug (joshua-schnabel/huginn.io#69).

  The tag trigger is removed, so the tag is this pipeline's output rather than a second entry into it — a hand-pushed tag now publishes nothing, which is what `CHANGELOG.md` and `docs/ci-cd.md` have always told operators anyway. To make the guarantee checkable rather than merely likely, `publish` annotates the tag with the digest of the manifest it created, and `release.yml` refuses to go on unless the registry still resolves `:x.y.z` to exactly that digest. The SBOM is generated **from the digest** rather than from the mutable tag, so the file attached to a release documents the bytes that shipped. `workflow_dispatch` takes an optional digest for a tag that predates the annotation, because the recovery path has to stay usable and guessing is what this change removes.

- **Two release-path fallbacks now fail instead of inventing something.** `release.yml` wrote generic `Release vX.Y.Z` notes when `CHANGELOG.md` had no matching section — so a release whose section was missing, misspelt or still under `## [Unreleased]` shipped with notes that said nothing, and nothing reported a problem. And the version gate checked SemVer and succession but never that `CHANGELOG.md` and `[workspace.package].version` agree, so a branch where one of the two stamps landed and the other did not would publish an image whose `--version` disagrees with its tag, its notes and its SBOM. Both fail closed now; `scripts/changelog-version.sh` remains the one extraction, and its `substr()` comparisons are untouched.

- **The design-package gate checks every option the renderer can emit, not the ones one example happens to switch on.** It read `docs/reference/telegraf.reference.conf`, which is rendered from the shipped example — and that example enables neither the docker module nor either `inputs.exec` block, and leaves every TLS and basic-auth key null. So the whole `inputs.docker` block, both exec blocks and all six credential and TLS options were never checked against upstream at all, which is the drift the gate exists to catch walking past it. It now reads the options out of the renderer's own source: 40 options across 9 plugins, up from what one configuration produced. Verified by running it against the pinned release's `sample.conf` files, which turned up `inputs.exec.interval` — valid, but a Telegraf-wide plugin option rather than a plugin-specific one, so the checker now knows about those, taken from that version's own `CONFIGURATION.md`. Finding N-03.
- **The documentation link gate checks heading fragments, not just paths.** `#anchor` was dropped before the check, so a link to a heading that had been renamed — or never existed — reported success. Two such links were in the tree, and the new check found both: `ci-cd.md` pointed at a hardening heading that had been reworded, and `security-audit.md` used `{#id}` syntax, which GitHub-flavoured Markdown does not read as a custom heading ID at all. Neither had ever resolved. Finding F-16.
- **Counts that had drifted**: AGENTS.md and `architecture.md` said eleven modules against twelve; `.trivyignore.yaml` and `ci-cd.md` said two suppressions against six. The example versions pinned in README, hardening, host-mount and troubleshooting prose are a documented `<version>` placeholder now, per the rule against repeating a version outside the file that owns it. `roadmap.md` no longer names the first release as current, and says plainly that the staging-tag cleanup is best-effort — so a green pipeline is not evidence it was fixed. Finding F-15.
- **AGENTS.md no longer claims muninn "never touches a metric".** It never touches a *host* metric; `updates` and `image_updates` generate influx line protocol themselves, because Telegraf has no plugin for either.
- **CI compiles the declared MSRV.** `rust-version` in `Cargo.toml` is the supported floor and nothing built with it: the Docker builder sits above it deliberately, and the test matrix runs floating stable and beta, which are the *current* and *forward* compatibility questions. The floor was neither. Resolver 3 is MSRV-aware and holds a dependency back rather than requiring a newer compiler, so a broken floor never announces itself — it silently keeps the project on an older crate, which is how a project stays on the release before a CVE fix. The new job reads the version out of the manifest rather than repeating it, and runs `cargo check --workspace --all-targets --locked`. **It has to be added to the required-check set by hand**, like every other entry. Finding F-12 of `docs/release-1.0.md`.
- **The release token is no longer held across third-party actions.** `publish`'s checkout kept `RELEASE_PAT` in `.git/config` on the argument that "nothing between here and there executes third-party code" — which was not true of that job: `download-artifact`, two `docker/login-action` steps, skopeo and this repository's own scripts all ran with it sitting there. The checkout is now `persist-credentials: false`, and the credential is supplied to the one step that pushes the tag, through git's `extraheader` rather than a token in the remote URL — a URL is argv, and argv is readable by anything else on the machine. It is removed on the way out, including when the push fails. Finding F-13.
- **Both release workflows push with a lease instead of forcing unconditionally.** The reusable release branches were pushed with `git push -f`, on the reasoning that they belong to the workflow alone. That is a convention rather than a guarantee, and a maintainer repairing a stalled release by hand is exactly the person whose work an unconditional force would discard — silently. Now the remote's current tip is read and used as the lease, so a branch that moved in between rejects the push and fails the job loudly. Finding F-13.
- **The signing key and its passphrase are removed when the release job ends**, including when it fails halfway — which was the case worth covering, since it otherwise left a private key in the agent and a passphrase in a file on a runner about to be returned to the pool.
- **`deny.toml` denies unknown git sources** instead of warning, matching `unknown-registry` and the crates.io-only policy the section states. A git dependency — no registry, no yanking, no advisory coverage — would have entered the tree with a log line and a green gate. `allow-git` is where an exception gets recorded, one entry at a time.
- **The licence allow-list is trimmed to what the tree carries.** `BSD-2-Clause`, `ISC`, `Zlib`, `CC0-1.0` and `MPL-2.0` were allowed and never encountered. An allowance nobody has weighed is a decision made in advance about a dependency nobody has looked at — MPL-2.0 in particular is weak copyleft and deserves a deliberate yes at the moment something wants it. The duplicate `syn` versions stay a warning rather than becoming a `skip`: a skip pins the version it was written against and goes stale the morning Dependabot moves it.
- **The six Trivy suppressions were rechecked and their expiry dates deliberately not extended.** Telegraf 1.39.2, published 2026-07-20, is still the newest upstream release, so there is no version carrying the fixes and every reachability argument is unchanged. Moving the dates because the answer was "no change" would turn an expiry into a formality; when 2026-11-03 passes the scan blocks and the question is asked again, with a newer Telegraf to ask it about.

- **`muninn_module_check_success{module="image_updates"}` now requires every selected container to have a verdict.** It reported the daemon's own success — "the socket answered and the container list was readable" — so it said `1` while every selected container carried `distribution_query_failed`, `image_inspect_failed` or `budget_exceeded`. The per-container series were honest throughout; the aggregate was not, and its name reads as "the module is working". It now means what the `updates` module's aggregate means: the check produced the answer it exists to produce. Telegraf's own `muninn_image_updates_check_success`, which is about daemon reachability, is unchanged — the two questions have different fixes and stay separate.

  **Deliberately loud.** One container from a registry muninn cannot reach holds the module at `check_success=0`, and muninn at `degraded`, until it is fixed or excluded. That is the honest report, and `modules.image_updates.container_exclude` is how an operator says they know: an excluded container is not selected, so it cannot hold the aggregate down. Finding F-11 of `docs/release-1.0.md`.

- **The security subset is classified by every origin the candidate is available from, not the one apt printed.** The `Inst` line names exactly one origin — whichever pocket apt resolved the candidate through. On Debian that is accurate; on Ubuntu it is a lower bound, because Ubuntu publishes a security update to `<release>-security` *and* copies it into `<release>-updates`. The same Ubuntu 24.04 fixture reported 66 pending / 34 security when it was first built and 66 pending / **0** security when rebuilt against a later archive — identical packages, and only the pocket holding the candidate had moved. A security count of zero was therefore not evidence that nothing security-relevant was pending, which is the one thing that number has to be.

  muninn now runs a second pass with `apt-cache policy`, which prints every origin a version is available from, and asks whether any of them is a security suite — the way Ubuntu's own `apt-check` does it. It costs one more apt invocation per check and is skipped entirely when `modules.updates.security_only_metric` is false, since there is then no security series to publish. **A failure in that pass fails the whole check**: a correct total beside a security count that might be wrong is worse than neither, and a missing series reads as zero on most dashboards, which is the shape of the problem being fixed.

  The numbers this changes were measured, so ADR-0009 carries a dated amendment rather than a quiet edit, and the fixture builders now record both counts — `security` and `security_printed_origin` — because the two differing *is* the finding. Cell S14 of `scripts/updates-test.sh` reports the gap on a real Ubuntu fixture rather than asserting it away. R8 closes; finding F-04 of `docs/release-1.0.md`.

  The new ground truth is a second implementation of the same rule in awk, not an independent authority: it catches a mistake in muninn's parser or its apt invocation, and would not catch the rule itself being wrong. Validating against Ubuntu's `apt-check`, which cannot be installed into a fixture without changing the package state being measured, stays open.

### Added

- **[`docs/self-metrics.md`](docs/self-metrics.md), the canonical list of muninn's own metric families.** `versioning.md` makes the `muninn_*` names, labels and units a stable surface, and the only enumeration of them was ADR-0012 — a decision record rather than a reference, and one that had already drifted: it omitted `muninn_state` and still listed a counter that no longer exists. A test now renders a fully populated state and asserts the set of families it emits is exactly the set the page names, so adding one to the renderer without documenting it fails, and so does the reverse. ADR-0012 carries a dated amendment pointing at it. Finding F-17 of `docs/release-1.0.md`.
- **`outputs.prometheus.tls`, and a warning when basic auth goes without it.** `outputs.influxdb` carried a full TLS surface *and* warned when its URL was plaintext HTTP, because the token goes out with every write. `outputs.prometheus` carried `basic_auth` and no TLS keys at all, warned about nothing, and `docs/configuration.md` actively recommended setting basic auth — so the one place muninn *sends* a credential rather than receiving one was the only one with no confidentiality option, on a port meant to be published. The listener now takes `cert_file`, `key_file` and an optional `client_ca_file` for mutual TLS, and configuring `basic_auth` without them warns that the password crosses the network in the clear on every scrape.

  It is **not** the same struct as `outputs.influxdb.tls`, deliberately. That one configures muninn as a TLS client — whom to trust, what to present, whether to skip verification. This one configures a server, and Telegraf spells the CA option `tls_allowed_cacerts` for exactly that reason: it means "client certificates I will accept", not "who I trust". Reusing the client struct would have given operators three keys whose meaning changed depending on which output they sat under. The option names were checked against the pinned Telegraf release's own `sample.conf` rather than mirrored from the InfluxDB side.

  The `basic_auth` rendering branch also shipped with **no tests at all** — the output tests covered urls, redaction, TLS omission, the listener and ordering, and none of them ever set it, while the shipped example leaves both keys null so it was absent from the reference configuration too. The first execution of that code was an operator's. Both branches are covered now. Finding N-01 of `docs/release-1.0.md`.

### Removed

- **`muninn_telegraf_restarts_total`.** It could only ever be zero: muninn deliberately has no internal restart loop (ADR-0002), so `record_telegraf_restart` had no production caller and the metric's own help text said as much. A counter that cannot move invites an alert rule that cannot fire, and `versioning.md` would have frozen the name at 1.0. If a bounded restart is ever built, the metric returns with it — a minor release rather than a breaking one. Finding F-17.
- **`Requirements::capabilities`.** Declared on every module, populated by none, and — the reason it had to go — read by nothing: `runtime_check` handles host paths, absolute paths, endpoints and the Debian-family constraint and ignored this one silently, so a future module declaring a capability would have been accepted with no check. That is worse than no field, because a declared requirement reads as a guarantee. The rule it stood for still holds and is enforced where it belongs: the hardening baseline drops every capability, and the container tests run in that posture. Finding N-04.
- **Dead public API**: `muninn_health::serve` (bind-and-serve in one call, used only by its own test while production used `bind` plus `serve_on`) and `Telegraf::binary()` (never called). `exit::OK` went the other way and is now *used* — `main` returned `ExitCode::SUCCESS` directly, so the module that calls itself the single source of truth for exit codes was not the source of that one. Finding N-05.
- **The unused `anyhow` and `tracing` dependencies** from the binary and the modules crate.
- **`runtime.telegraf_start_timeout`.** It was documented as how long Telegraf may take to come up before muninn exits 21, and was only ever a cap on a fixed 500 ms settle window — so every value above that did nothing, and a value below it shortened a window that is not the operator's to tune. There is no honest configurable deadline to put in its place: muninn has no measurable readiness signal from Telegraf, because `config check` initialises without starting and the running process announces nothing muninn observes. What muninn *can* measure is whether the child died immediately, which wants a settle window rather than a deadline, so the window is now a constant with its reason beside it. **A configuration that still sets the key fails to load with exit 10**, naming it — `deny_unknown_fields` is the project's rule and a key that does nothing is worse than one that is gone. Finding F-03 of `docs/release-1.0.md`.
- **The `loading_configuration` and `validating_configuration` states.** Neither could ever be observed: `HealthState` is constructed *after* the configuration is loaded and validated, because the address the health listener binds to comes out of it. They appeared in the state diagram, in the enum and as possible `muninn_state` labels — an alert rule could be written against a label that would never arrive. Ten states now, all reachable and all servable; the startup steps they named are still in `docs/architecture.md`, which now also says from which step a listener exists at all. Finding F-05.

### Fixed

- **The generated configuration is written to a fresh name and renamed into place.** The writer opened the target path with `create(true).truncate(true)`, which **follows a symlink** — so anything able to place one where muninn was about to write could have redirected a file containing resolved credentials — and which is not atomic, so a reader could observe an empty or half-written configuration. Neither is reachable in the shipped deployment, where `/run/muninn` is 0700 and nobody else can look in, but `runtime.generated_config_path` is configurable, `render-config --output` writes wherever it is told, and running muninn directly on a host is supported. The contents now go to an `mkstemp` file in the same directory — `O_EXCL`, owner-only from the first byte — and are renamed onto the target, which replaces a link rather than following it. The same finding covered two more predictable paths: `validate --with-telegraf` used `telegraf.check.<pid>.conf` and `check-runtime` a fixed `.muninn-write-probe` that `std::fs::write` would truncate and follow; both are `mkstemp` names now. A scratch file that cannot be removed is reported as an error instead of an ignored result — a credential left on disk was the one case that used to say nothing. Finding F-09.
- **`muninn healthcheck` no longer depends on anything but the address.** The doc comment said it read the configuration only to learn where to look; the code called the full pipeline, validating every rule and reading every secret and TLS file. The container `HEALTHCHECK` runs on a short interval with retries, so a configuration edited after startup or a secret mount that went away marked a **healthy running process** unhealthy — and the orchestrator restarted it into the broken configuration, turning a diagnostic mismatch into an outage. It now takes `health.listen` through a probe that ignores unknown keys and validates nothing else, so only a file that has stopped being YAML at all can affect the answer. Finding F-08.
- **Port 0 is answered rather than quietly broken.** `health.listen: "0.0.0.0:0"` asks the kernel for any free port, which the test harness and the integration stack rely on — but nothing reported which port was actually given, and `muninn healthcheck` reconnected to port 0 and could never reach the running server. `/status` now carries the address actually bound, and `healthcheck` refuses port 0 with a message saying a fixed port is needed rather than blaming the container's health for it. Finding F-18.
- **A saturated health listener no longer delays shutdown, and keep-alive is off.** The connection permit was awaited *before* the `select!` that watches for shutdown, so at the connection limit nothing observed the stop signal until a connection finished — a peer holding every permit could stretch the container's shutdown past its stop timeout while the process looked idle. The permit is now acquired inside that `select!`. Separately, the header deadline bounds one request head and does nothing about a peer sending a complete, small, valid request every few seconds on each of 256 connections; that costs the peer almost nothing and starves genuine probes. Keep-alive is disabled, which is the policy rather than an omission: these endpoints answer three probes and a scrape, each a single short request, so a permit is freed after every one. A scraper pays one extra TCP handshake per scrape interval. Telegraf's `:9273` is a separate listener and is unaffected. Finding F-07.
- **Telegraf's last words are read before its exit is reported.** The stdout and stderr forwarders were spawned with their join handles dropped, so nothing connected the child's output to muninn observing its exit: `wait()` could return, the supervisor could return, and the Tokio runtime could be dropped with the final lines still sitting in a pipe. Those are exactly the lines `docs/troubleshooting.md` tells operators to read after a crash. Both handles are now retained and drained — bounded, so a pipe held open by something that never closes it cannot hold the exit — on every path that observes the child ending, including the one where Telegraf died before it was ever confirmed running, which is the case where its output *is* the whole diagnosis. Finding F-10.
- **A stop signal and a simultaneous Telegraf crash have one answer instead of a coin flip.** Both arms of the supervise `select!` could become ready together, and the two outcomes are opposite — exit 0 with a clean `Stopped`, or exit 22 with `Failed`. `tokio::select!` picks a ready arm at random, so the same event could be reported either way between runs, which is worse than either answer because restart policies are written against the code. The select is now `biased` and the stop signal wins: muninn was asked to stop, and turning an operator's `docker stop` into a crash code would invite a restart into a container that was deliberately being taken down. The crash is not swallowed — the shutdown path reaps the child, records the real exit in `/status`, and warns when it was not clean.
- **The last `expect()` outside test code is gone.** It sat on the health server's semaphore acquisition, which the change above rewrote anyway. `AGENTS.md` §7 forbids panics in non-test code; the workspace now has none.
- **Every startup failure now reaches `Failed`.** It was set on exactly one path — Telegraf exiting after it had been confirmed running — while the version check, the runtime preconditions, writing the configuration, `telegraf config check`, the spawn and the start confirmation each returned an error and left the state where it was. The health listener is bound and serving before all of them, so `/health/live` answered **200** and `muninn_state` reported a startup state right up to the moment the process exited non-zero. The startup sequence is now one function whose every error is turned into `Failed` in one place rather than six. Finding F-05.
- **The health server is supervised rather than merely spawned.** Both its result and its join result were discarded, so a listener that stopped — an unrecoverable accept error, a panic in a handler — left muninn running and serving nothing, while `docs/supervision.md` promised a permanently failed health server exits. Its task is now polled alongside Telegraf and takes muninn down with exit 30 and a message saying which of the three ways it ended. Finding F-05.
- **A stalled host mount can no longer swallow a stop signal.** The startup self-checks ran after readiness but *before* the `select!` that multiplexes signals, and the updates check waited on `apt-get` with no timeout at all. A SIGTERM arriving while apt was blocked on a wedged mount was buffered and not acted on until apt returned, so `docker stop` reached its kill instead of stopping. Two changes, both needed: the self-checks now run *beside* supervision rather than before it, and apt is given a deadline and **killed** if it overruns — stopping the wait alone would not do, because a `spawn_blocking` task cannot be cancelled and dropping the runtime waits for it, which would move the same hang from the signal handler to process exit. A killed apt reports the new reason `apt_timed_out`, distinct from `apt_failed`: one says the host's package state could not be resolved, the other says apt never got that far. Telegraf's `inputs.exec` timeout is now derived from muninn's deadline rather than written out, so the check always runs out of muninn's time first and still has a moment to report the failure — the same asymmetry `image_updates` was already built on, and it renders to the same `30s` as before. Finding F-06.
- **`Degraded` is no longer a one-way door.** A failed self-check set it and nothing ever cleared it, so a registry unreachable for two seconds during startup marked a container degraded for its entire life. A failed check is now retried on its module's own interval until it succeeds, at which point — if no other module is still failing — muninn returns to `Ready`. A *successful* check is not repeated: Telegraf already runs the same check on the same schedule and those results are the ones that reach the outputs, so repeating it here would parse the host's whole package index twice per interval to learn the same thing. The transition back is a compare-and-swap rather than a write, because a retry succeeding as a stop signal arrives must not put readiness back to true while Telegraf is being torn down. Finding N-02.
- **`telegraf config check`'s output no longer reaches an error unredacted.** The running child's stdout and stderr have always gone through `Redactor`; the validator — the same binary, saying the same kind of thing about the same file — had no redactor at all and copied both streams straight into `MuninnError`. The file it is checking holds resolved secrets by design (ADR-0003), so a plugin diagnostic quoting the value it could not use would have put that value in a message muninn prints to stderr and logs. The redactor is now threaded through `check_config` and applied per line, so a value spanning a line break cannot be reassembled by the join and survive there. Finding F-01 of `docs/release-1.0.md`. The 2026-08-08 security review checked this surface and recorded it as sound; it was sound about the child process and silently not about the validator, and that page now says so.
- **A credential shorter than eight bytes is refused rather than silently unprotected.** `Redactor` skipped values that short — a three-character value matches inside ordinary words, and a log line shot through with `***` is both unreadable and less safe — while configuration loading accepted them without a word. The result was a valid but short Basic Auth password or token travelling through Telegraf's output with nothing defending it, and the code comment already called such a value "a configuration mistake the operator should hear about" while nothing made them hear it. Loading now fails with an error naming the configuration key and never the value. This rejects configurations that loaded before, deliberately and before the schema is frozen at 1.0.
- **The secret-file permission warning is now actually emitted.** The check added for M-01 warned through `tracing::warn!`, but secrets are read during validation — which runs *before* the tracing subscriber exists, because the log level to initialise it with comes from the configuration being validated — and the commands that read a configuration without running never initialise a subscriber at all. The event was discarded on every path where an operator was meant to see it, and both the changelog and `docs/security-audit.md` called the finding closed. It now returns through the same channel as every other configuration warning, which the caller prints on stderr, and names the configuration key alongside the path and mode. The two tests asserted only that a loose mode is not fatal; they now assert the diagnostic. Finding F-02 of `docs/release-1.0.md`.

## [0.3.0] - 2026-08-08

### Fixed

- **The health listener caps connections and times out a request head.** 256 concurrent connections, and ten seconds for a peer to send its head — a connection that has sent nothing complete by then is dropped. Port 8080 is meant to be published so an orchestrator can reach `/health/ready`, which makes an unbounded accept loop the normal exposure rather than an unusual one; huginn.io measured the cost as 4 000 idle half-open connections taking its image from 29.5 MiB to 113.3 MiB with nothing refusing them. Notably not a `tower` layer, which wraps the service and is therefore never reached by a request head that never completes. Graceful shutdown is preserved, so a probe in flight when SIGTERM arrives is finished rather than cut. `hyper` and `hyper-util` become direct dependencies and add no crate to the tree — deliberately hyper's HTTP/1 builder rather than hyper-util's `auto` one, which would have negotiated HTTP/2 and pulled in `h2`, `tokio-util`, `fnv` and `futures-sink` for a protocol muninn has never served.
- **A secret file readable beyond its owner is reported.** `Secret::from_file` checked that the file existed, was readable and was not empty, but never looked at its mode — the documentation prescribes `0600` and nothing said when it was not so. A warning rather than a refusal, because a read-only bind mount can carry permissions the operator does not control and a token that works should not stop a deployment. It matters more here than in a distroless image: muninn's runtime carries a shell and a package manager for the updates module, so "readable by anything else in the container" is a larger set than it sounds. Finding M-01 of the 2026-08-08 review.
- **The release workflows sign the commits they create.** Both branch rulesets carry `required_signatures`, and `prepare-dev` and `release-dispatch` committed with the runner's default identity — unsigned. The failure mode gave nothing away: the pull request opened, every required check went green, and the merge button stayed blocked with nothing reported as failing. Both jobs now import a key from `GPG_PRIVATE_KEY` and fail with a message naming the secret when it is absent, because an unsigned commit here produces an unmergeable pull request either way.
- **The signing identity is read from the key rather than hard-coded.** GitHub marks a signature *Verified* only when the commit's author email matches a UID on the key **and** a verified email on the account that owns it, so keeping `github-actions[bot]` beside a real key would have produced a valid signature that GitHub still labelled unverified. The UID's shape is asserted too: `Name <email>` is a convention, not a guarantee, and splitting a bare-string UID yields an "address" that is not one.
- **`prepare-dev` merges `main` back into `dev`, and no longer invents a changelog heading.** The release notes are written on the release branch and reach `main` through the release merge; `dev` never saw them, so the old logic found no `## [X.Y.Z]` section and synthesised an empty one — every release silently lost its notes on `dev`. The merge brings the real section, and with it the commits `dev` had never received, which is why it read "N commits behind main" with the gap growing every release. The housekeeping pull request is merged with a merge commit rather than a squash, or the merge would collapse to a single parent and undo itself. A conflict aborts with instructions instead of being guessed at.

## [0.2.1] - 2026-08-07

A maintenance release. muninn's own code is untouched and the image `0.2.1`
publishes is `0.2.0` rebuilt from the same sources — the reason to cut it is the
repository's history, not the artefact.

### Fixed

- **`main` and `dev` share ancestry again.** They had none beyond `chore: initialise repository`: every release until now was squash-merged into `main`, and a squash creates a commit with no link to the branch it came from, so git computed the merge-base as the first commit and reported an add/add conflict on essentially every file. v0.2.0's release pull request hit that and had to be repaired by hand mid-release, and the repair was then discarded — the branch ruleset allowed nothing but squash at the time. This release carries the repair as a merge commit, so it holds. `Main — merge commits only` now prevents a recurrence.

### Changed

- **`github/codeql-action/upload-sarif` pinned to 4.37.6.** CI only; it does not reach the image.
- **The release runbook loses its one-time reconciliation section**, having been used, and the roadmap loses the corresponding item.

## [0.2.0] - 2026-08-07

### Added

- **Three guides taken from huginn.io**, the ones you reach for when something
  is already wrong. [`docs/troubleshooting.md`](docs/troubleshooting.md) is
  symptom, cause and fix, organised by what you actually see — an exit code, a
  metric reading zero, a fresh time series after every recreate — and it says
  which behaviours are intended rather than broken: `Degraded` staying ready, no
  internal restart loop, and a security count of zero on Ubuntu being a lower
  bound. [`docs/workflows.md`](docs/workflows.md) explains every workflow, its
  triggers and its gotchas. [`docs/releasing.md`](docs/releasing.md) is the
  runbook for both release paths, with the verification commands; the release
  passages stay in `ci-cd.md` only as far as the *why*.
- **A coverage percentage in the Actions job summary**, computed from
  `lcov.info`'s `LF`/`LH` records, plus a coverage-gate badge in the README.
- **`.vscode/extensions.json` and a committed `.claude/settings.json`**, shared
  with huginn.io. The settings file is deliberately read-only — gates,
  inspection and `gh`/`git` queries, nothing that writes, pushes or merges.

### Changed

- **`release-dispatch.yml` merges `dev → main` with a merge commit**, not a
  squash. `AGENTS.md` §8 and `docs/CONTRIBUTING.md` both say that merge keeps
  history, and 0.1.0 and 0.1.1 were squashed anyway because merge commits were
  the only method the repository had not enabled — so the documented branch
  model was false for the two releases that exist. The setting is enabled now
  and recorded with the rest of the by-hand checklist in `docs/ci-cd.md`.
- **The base images moved forward**: the Rust builder and the debian-slim
  runtime, the latter to a new Debian major release. Verified by the full
  pipeline, including the updates module against real Debian and Ubuntu host
  trees.
- **No version number is repeated in prose.** A version lives where it is the
  authority — `rust-version` in `Cargo.toml`, the pins in the `Dockerfile`, a
  fixed-version in `.trivyignore.yaml` — and documentation names the field
  instead, so a Dependabot bump no longer leaves a dozen sentences quietly
  wrong. Measurements and historical incidents keep their numbers and now say
  *when* they were taken: the tables in
  [`docs/updates-evidence.md`](docs/updates-evidence.md), the ADR-0009 cells and
  the base-image comparison in `hardening.md` are records, not claims about
  today. The rule is a convention in `AGENTS.md` §7.
- **Every document ends with a `## Related` footer** — eight did not — and the
  doc map, README shape and `AGENTS.md` layout now match huginn.io's exactly.
  The two projects are kept aligned deliberately, so a change to either has an
  obvious counterpart in the other.
- **`AGENTS.md` §8** records that `auto-pr.yml` deletes a branch whose name does
  not match the prefix list, and §3 that the same prefixes are what a PR branch
  must use.

### Security

- **Four further rclone findings are suppressed** with an expiry and a
  reachability argument: `CVE-2026-54572`, `CVE-2026-59733`, `CVE-2026-71309`
  and `CVE-2026-71312`. Trivy began reporting them on 2026-08-06 against an
  image nothing had changed, and all four are marked fixed upstream — but no
  Telegraf release carries the fixed rclone, so `ignore-unfixed` does not filter
  them and there is no version to move to. Each requires rclone to be
  *executed*, as a sync client, a `serve restic` server or against an SFTP
  backend; muninn never executes rclone, and cannot be made to
  ([ADR-0004](docs/adr/0004-no-raw-toml.md)). All six entries expire together on
  2026-11-03.

## [0.1.1] - 2026-08-06

Fixes the release path itself. muninn's own code is untouched — the image
`0.1.1` publishes is `0.1.0` rebuilt from the same sources.

### Added

- **A one-click release** — `release-dispatch.yml`, taken from huginn.io. Pick
  `patch`, `minor` or `major`; it computes the version from the last release,
  stamps the changelog and `Cargo.toml`, and opens the release PR into `main`.
  Owner-only, and it refuses an empty `## [Unreleased]`: a version that
  documents nothing is worse than no release, because the changelog is what
  tells an operator whether to upgrade. It is an entry point, not a second
  release path — it produces the same PR the manual flow does, and every gate
  still runs on it. Three things differ from huginn.io's copy, each because a
  rule here requires it: the changelog version is read through the validating
  `scripts/changelog-version.sh` rather than a bare `grep`, the `Cargo.toml`
  edit is scoped to `[workspace.package]`, and the merge is a squash because
  that is the only method this repository enables.

### Fixed

- **`release.yml` never fired for `v0.1.0`, and could not have.** `ci.yml`'s
  `publish` pushes the tag with the built-in `GITHUB_TOKEN`, and GitHub does not
  start a workflow from an event that token created — the recursion guard. So
  the image, the ghcr mirror and the tag all shipped, and the GitHub Release,
  the SBOM, the test report and the housekeeping PR did not. The tag push now
  uses `RELEASE_PAT` where it is available, which is the same reason
  `prepare-dev` already needed it, and `release.yml` gains a
  `workflow_dispatch` entry point so an existing tag can be released — or
  re-released — without touching the tag itself.
- The `## [Unreleased]` block and the changelog's compare links, reopened by
  hand here because the workflow that does it never ran.
- **`scripts/test-report.sh` could never have parsed a real CI log.** Cargo
  colours its `Running` status lines even when its output is piped to a file,
  and the escape sequences sit before the word — so the anchored pattern that
  opens a test suite never matched, every `test result:` line was discarded as
  belonging to no suite, and the script exited with *no `test result:` lines
  found in input* against a log holding ten of them. It now strips ANSI before
  parsing, which is the right layer: the input is a captured log, and a parser
  that only works on logs captured one particular way breaks on the next
  caller. Verified against the exact bytes of the failing run — 9 suites, 402
  tests, 91.24 % line coverage.

  This is the second thing v0.1.0 found by being the first release ever cut,
  and both were invisible until then. Nothing before it had run
  `release.yml`.
- **A failing test suite could not fail the release run.** `cargo llvm-cov …
  | tee` takes its exit status from `tee`, and GitHub's default shell has no
  `pipefail` — so a red suite left the step green, and the only thing between
  it and a published Release was the report generator noticing a non-zero
  failure count. That step now runs under `shell: bash`, which brings
  `pipefail`.
- Building the report is now best-effort, and the Release no longer depends on
  it: tests are the gate, the report only describes them. When it cannot be
  built the run says so in a warning and the notes omit the test section
  rather than claiming a verdict they cannot show. This is also what lets an
  older tag be released by dispatch — such a run executes *that tag's* copy of
  the script, bug included.
- **Every automated version bump would have produced a red PR.** Both places
  that raise the version — `release.yml`'s housekeeping and the new dispatch —
  edited `Cargo.toml` and left `Cargo.lock` behind, and every CI job runs
  `--locked`, so the next job to start would have died on *cannot update the
  lock file* before a single test ran. New `scripts/set-workspace-version.sh`
  sets both, and both callers use it. Which packages are the workspace's is
  read from the lock file itself — they are the ones with no `source` line —
  rather than from a hard-coded list of crate names that would need keeping in
  step. Verified byte-identical to `cargo update --workspace`.

  It does the job without invoking cargo on purpose. Both callers hold a write
  token, and "no job runs cargo with a write token" is a security property this
  repository shipped rather than a preference. Dependency resolution executes no
  build script, so the rule would arguably permit it — but an invariant that
  holds except where someone reasoned it away is not an invariant.
- **Dependabot targeted `main`**, because that is the default branch and
  `dependabot.yml` never said otherwise — so every bump landed on `main` without
  passing through `dev`, and the next `dev → main` release PR reverted it.
  Found while opening the 0.1.1 release PR: it would have downgraded
  `codeql-action/upload-sarif` from v4.37.5 back to v4.37.4, the bump that had
  merged into `main` an hour after v0.1.0. Every ecosystem now carries
  `target-branch: dev`, and that bump is carried into `dev` here so the release
  PR no longer reverses it. A silent downgrade of a security-scanning action is
  the kind of change that is only ever noticed by looking for it.

  The recovery itself then made the same mistake in miniature: the bump touched
  two files, `security.yml` and `ci.yml`, and only the first was carried over,
  because it was the one the release diff happened to show first. Every `uses:`
  pin in every workflow is now compared between the two branches rather than
  chased one grep at a time — one difference remained, and it was this one.

## [0.1.0] - 2026-08-06

First release. Everything below is what muninn is on day one.

### Security

Findings from a full audit of the repository and the pipeline. No exploitable
vulnerability was found; these close assumptions about things this repository
does not control, which is the class it closes everywhere else.

- **No CI job runs `cargo` with a write token any more.**
  `actions/checkout` persists its token into `.git/config`, and `cargo`
  compiles and executes `build.rs` and proc-macros from every dependency in the
  tree — so a compromised crate could read a token that a job never needed on
  disk. Every checkout now sets `persist-credentials: false` except the two that
  push, and `release.yml` is split: `test-report` runs the suite with
  `contents: read` and uploads the report; `github-release` downloads it and
  runs no third-party code.
- **Credentials no longer pass through argv**, where `/proc/<pid>/cmdline` makes
  them readable to every process on the runner. `skopeo login --password-stdin`
  with a `0600` `REGISTRY_AUTH_FILE` replaces `--dest-creds`; `curl --data @-`
  and `-K -` replace `-d` and `-H` for the DockerHub session token.
- **`security-events: write` is scoped to the job that uploads SARIF**, instead
  of being granted workflow-wide to ShellCheck and actionlint as well.
- **`cargo-deny` is pinned** (`--version 0.20.2`). It was deliberately unpinned
  for freshness — but the freshness comes from the advisory database, fetched at
  run time, not from the tool binary. Pinning costs no coverage and removes an
  unpinned `cargo install` from every run.
- **Base images are pinned by digest** as well as by tag. Dependabot updates the
  pair together, so this costs no manual upkeep — the same weekly PR as before,
  with the digest in it.
- **CI takes Telegraf from the checksum-pinned tarball, not a mutable image
  tag.** New `scripts/fetch-telegraf.sh` reads the version and the per-arch
  SHA-256 out of the `Dockerfile` and verifies the download, so there is one pin
  — the one [ADR-0011](docs/adr/0011-telegraf-pinning.md) already describes —
  rather than a second one to keep current by hand.
- **Telegraf's output is scrubbed of known secrets before muninn logs it.**
  muninn re-emits the child's stdout and stderr through its own logger, and the
  configuration Telegraf reads holds resolved secrets. `Secret`'s redaction is a
  property of the type and so cannot reach text another process formatted; a new
  `Redactor`, built from the resolved configuration, closes that. Whether
  Telegraf ever quotes a config value in a diagnostic is a property of Telegraf
  — this no longer depends on the answer. See
  [`docs/hardening.md`](docs/hardening.md#secrets).

### Added

- **The `image_updates` module** — per running container, whether a newer
  image is available under the tag it is running. Off by default; needs the
  same Docker socket as `docker` and shares its startup reachability check.
  Rather than adding a TLS stack to speak to registries directly, it asks the
  Docker daemon to resolve each container's tag against the registry
  (`GET /distribution/{name}/json`) — the same resolution `docker pull`
  performs, without pulling — and compares the digest against what the daemon
  recorded when the running image was pulled. `muninn image-check` runs the
  same check `inputs.exec` does, for diagnosis by hand. Like `updates`, a
  failed check degrades that one container's series rather than muninn as a
  whole. See [`docs/modules.md#image_updates`](docs/modules.md#image_updates)
  and [ADR-0013](docs/adr/0013-image-updates-via-docker-api.md). Adds
  `serde_json` as a dependency, in `muninn-modules` only.

  Repository names are normalised before they are compared, so a container
  created as `docker.io/library/nginx` is judged rather than dismissed as a
  different repository; an image ID where a reference belongs gets its own
  reason (`image_id_reference`) instead of a true answer to a nonsense
  question. The registry lookup has its own, longer timeout
  (`registry_timeout`, default `30s`) because it is the one call that leaves
  the host. The run carries a budget of half its interval: containers not
  reached report `budget_exceeded` rather than the whole helper being killed by
  Telegraf holding results it had already found, and the rendered `inputs.exec`
  timeout is derived from that budget so the ordering holds by construction.

  Two guards close the same class of hole in both directions: every request
  path the module's Docker API client builds is checked for a control character
  or a space before it is sent, and control characters in the container name
  and image reference are replaced before they reach influx line protocol —
  request-line injection on one side, a fabricated metric series on the other,
  both from strings muninn did not choose. Found in a security review before
  this module's first release.

  The Docker API client reassembles chunked responses. It first refused them by
  name, on the reasoning that none of these endpoints streams — the daemon
  chunks all three anyway, so the module reported `docker_unreachable` against
  every real daemon. Every unit test passed; `scripts/image-updates-test.sh`,
  which runs the whole path against a live daemon including a deliberately
  stale container, found it on its first run. Recorded in `AGENTS.md` §6 so it
  is not undone.
- CI/CD, completed (WP12) — `.github/workflows/`, built to huginn.io's shape.
  Twelve jobs: format and lint, tests on stable and beta, `cargo deny`,
  coverage, the Telegraf reference check, the version gate, a per-architecture
  image build, Trivy, the system suites, and the push and publish path. Plus
  Semgrep, the release workflow, Dependabot and the branch automation.
- **The image is built once per architecture into an artefact, and every later
  job consumes that same artefact.** The bytes that are scanned, tested and
  published are byte-identical. A pipeline that rebuilds between scanning and
  publishing has not scanned what it published.
- Three jobs huginn.io does not have, each covering something no Rust test can
  see. `reference` re-checks that the pinned Telegraf still accepts
  `telegraf.reference.conf` — the file every snapshot is anchored to, so if it
  stops being valid the suite stays green and the artefact is wrong — plus the
  ordering fixtures and every plugin option the documentation names.
  `integration` runs the stack test and the hardened-image tests. `updates` runs
  the module against real Debian and Ubuntu trees.
- An SBOM per architecture, generated from the same tarball that was scanned,
  and one for the published multi-arch image attached to each GitHub Release.
  An SBOM describing different bytes than the ones that shipped is worse than
  none, because it will be believed.
- Images go to Docker Hub and are mirrored to `ghcr.io` from the finished
  manifest with `skopeo copy --all`, so both registries carry byte-identical
  images with the same digests from one build. This settles O2. Publishing needs
  a `DOCKERHUB_USERNAME` variable and a `DOCKERHUB_TOKEN` secret, which
  `docs/ci-cd.md` lists — creating them is the maintainer's, not the agent's.
- `scripts/changelog-version.sh` — the version, validated as SemVer before it is
  printed, so no consumer can be handed a changelog heading that reaches a shell
  as command substitution. `--allow-unreleased` falls back to the workspace
  version so pushes to `dev` keep producing an image before the first release;
  the version gate deliberately does not use it.
- `scripts/test-report.sh` — every GitHub Release ships a per-suite test report
  and a coverage figure, produced by re-running the suite on the tagged commit.
- ShellCheck and actionlint as their own gates. `scripts/*.sh` are the three
  system test suites, so a quoting bug in one of them is a test that passes
  without testing; Semgrep has no ruleset for shell. actionlint covers the
  workflows and the shell inside them.
- `.trivyignore.yaml` — read only by the *blocking* scan, so a suppressed
  finding still reaches the Security tab. Every entry needs an expiry date and a
  reason the code is unreachable in muninn's generated configuration. Two
  entries today, both Go modules vendored into the Telegraf binary, documented
  in `docs/hardening.md`.

- End-to-end tests, completed (WP11). `scripts/integration-test.sh` brings up
  `docker-compose.integration.yml` — muninn, Telegraf, InfluxDB 2.7 and
  Prometheus 3.5, every hop a real process — and follows one metric the whole
  way: collected from the host, written to a database, queried back with Flux,
  and scraped from both endpoints by a real Prometheus. 24 cells.
- A real Prometheus rather than a `curl` of `/metrics`, because a malformed
  exposition line is still bytes over HTTP: curl proves a string exists and
  nothing about whether Prometheus would accept it. Both endpoints are scraped —
  `:9273` alone cannot tell a dead agent from a dead host.
- `muninn/tests/secrets_and_mounts_test.rs` — twelve failure-path tests on the
  compiled binary. A missing, empty, whitespace-only or directory-shaped secret
  is exit `11` with the path named; no command prints a token whatever goes
  wrong; a host mount that is absent, empty or not a directory is exit `12`
  naming both the path and the module that needs it.

- Updates module, completed (WP10). muninn reports the host's pending package
  updates by mounting its apt and dpkg state read-only and letting real apt
  resolve them — the approach the WP1 spike measured, now implemented in Rust and
  verified against the same hosts: 41/3 on Debian 12, 39/2 on Debian 13, 50/40 on
  Ubuntu 22.04 and 66 pending on Ubuntu 24.04, each identical to the host's own
  answer at the time of the run.
- `muninn update-check` — the command the module runs through `inputs.exec`, and
  the one to run by hand when a count looks wrong. It prints the same influx line
  Telegraf parses, and the detail behind the failure reason on stderr. It always
  exits 0: a failed check is data, not a crash.
- A failed check emits `check_success=0` with a low-cardinality `reason` tag and
  **omits** the counts. It never reports zero — "no updates pending" and "I could
  not look" are opposite conclusions.
- muninn now runs the check once at startup, so an unreadable host shows up in
  the logs, in `/status` and in `muninn_module_check_success{module="updates"}`
  within seconds rather than after the first hourly interval. The result degrades
  muninn rather than stopping it: the failure is visible in the metrics, so
  nothing is being misrepresented and everything else keeps collecting.
- `scripts/updates-test.sh` — 17 system-test cells (brief §18.6) running the
  shipped image against real Debian and Ubuntu host trees, a real host through
  WSL, the failure cells that prove a failed check never reports a count, and the
  module end to end in a container. It caught two bugs a unit test could not: apt
  takes temp files outside `Dir::Cache`, which fails on the read-only root
  filesystem the deployment documents, and Telegraf 1.39 rejects the
  space-separated `commands` form the first rendering used.
- Docker module, completed (WP9). Enabling it with an endpoint that does not
  answer is now a **startup failure** (exit `12`) rather than an empty metric
  set: muninn issues `GET /_ping` against the configured endpoint and requires a
  `200`. A Docker module reporting nothing is indistinguishable from a host
  running no containers, and a monitoring system must not leave that ambiguous.
- `modules.docker.container_states` — which container states to collect,
  defaulting to `[running]`. Add `exited` to keep reporting containers that
  stopped. Values are validated against Docker's own vocabulary, because
  Telegraf accepts an unknown state silently and it then matches no container.
- `docker-compose.docker-module.yml` and `config/muninn.docker-module.yaml` —
  the socket-proxy deployment documented as the recommendation, now shipped and
  exercised by `scripts/container-test.sh` (22 checks, up from 15).
- Startup now runs the runtime preconditions of every enabled module — the step
  `architecture.md` has documented since WP0 and that `muninn run` never
  performed. `muninn check-runtime` reported these problems; nothing stopped a
  start.

- Repository skeleton: ignore rules, LF line-ending policy, MIT licence.
- Cargo workspace of five crates — `muninn`, `muninn-core`, `muninn-telegraf`,
  `muninn-modules`, `muninn-health` — with module contracts documented and no
  implementation yet.
- Stable exit codes in `muninn-core::exit`, with tests. Shipped ahead of the
  implementation because they are an operator-facing contract.
- Schema V1 example configurations: annotated, minimal and integration.
- `docs/reference/telegraf.reference.conf` — the Telegraf configuration the
  renderer must produce, verified against Telegraf 1.39.2 with
  `telegraf config check` (exit 0) before any renderer code exists.
- `docs/reference/ordering-{correct,broken}.conf` — fixtures for the sub-table
  ordering rule.
- Twelve architecture decision records.
- Reference documentation: architecture, configuration, modules, rendering,
  supervision, host mounts, hardening, testing, versioning, CI/CD, risks and
  roadmap.

- `docs/updates-evidence.md` — the measured basis for the updates module, with
  `scripts/fixtures/build-host.sh` and `build-host-native.sh` building the
  fixtures behind it. All thirteen cells reproduce, including the one that
  checks a container's answer against a real host with a non-zero result.

- WP2 configuration model: `muninn-core` gains typed errors with exit-code
  mapping, a `Secret` type whose `Debug`/`Display` render `***`, duration
  parsing, `ConfigV1` with `deny_unknown_fields` throughout, CLI/ENV overrides,
  semantic validation and a resolved `Config`. 99 tests, 89 % line coverage.

- WP3 Telegraf model and renderer: a typed `PluginInstance`/`TelegrafConfig`
  model and a deterministic TOML renderer. Scalars and sub-tables are separate
  fields, so the ordering rule Telegraf requires is enforced by the type rather
  than by convention. 29 tests, 95 % line coverage.

- WP4 and WP5: the `MonitoringModule` trait, eleven input modules, the `[agent]`
  section, InfluxDB v2 and Prometheus outputs, and the `muninn` CLI with
  `validate`, `render-config` and `version`. Rendering the shipped example now
  produces `docs/reference/telegraf.reference.conf` byte for byte, and that file
  is accepted by Telegraf 1.39.2. 165 tests.

- WP6 Telegraf process management: version check against the build-time pin,
  `telegraf config check` before start, Telegraf as a supervised child with its
  output re-emitted through muninn's logger, SIGTERM/SIGINT forwarding with a
  grace period and SIGKILL fallback, and the twelve-state machine. `muninn run`,
  `muninn validate --with-telegraf` and `muninn version` now work.
- `scripts/test-linux.sh` runs the suite in a Linux container against the pinned
  Telegraf, so the `#[cfg(unix)]` tests — signals, permissions, reaping — are
  actually executed rather than silently skipped on a Windows development
  machine.

- WP7 health server: `/health/live`, `/health/ready`, `/status` and `/metrics`,
  served alongside the supervisor. `muninn healthcheck` queries the local
  endpoint and maps it to an exit code Docker's `HEALTHCHECK` understands.
  The state machine moved from the binary into `muninn-health` as `HealthState`,
  next to the endpoints that read it. 223 tests.

- WP8 container image: a three-stage `Dockerfile` that fetches Telegraf by
  version and verifies its checksum per architecture, builds muninn, and
  assembles a `debian:12-slim` runtime carrying only the two binaries. Runs
  non-root (uid 10001) with a `HEALTHCHECK`. `docker-compose.yml` shows the
  hardened deployment, and `scripts/container-test.sh` verifies it — 15 checks.
- `muninn check-runtime`: reports every unmet runtime precondition rather than
  stopping at the first — missing mounts, an occupied port, an unwritable
  runtime directory, a non-Debian host for the updates module. Exits 12.

### Changed

- The repository no longer carries the scaffolding it was built with. The
  work-package roadmap is replaced by a short forward-looking one — what shipped
  is this file and the git history. `docs/spikes/updates-spike.md` becomes
  `docs/updates-evidence.md`, because it is the measured basis the updates module
  still rests on rather than a discarded experiment. `spikes/` is dissolved: the
  two fixture builders CI depends on move to `scripts/fixtures/`, the two scripts
  nothing runs are removed, and the fixture scratch directory moves to
  `.fixtures/`. `docs/analysis/huginn-review.md`, a one-time design-intake
  record, is removed.
- The README leads with the product rather than with project status: logo,
  badges, and the quick start at the top instead of behind a work-package
  report. The two-job Prometheus scrape configuration moves to
  `configuration.md`, which is where the endpoints are documented — the two
  pages had been pointing at each other.
- The README's badge row is the one huginn.io uses, adapted: CI and security
  status, licence, open issues, last change, and the published image's version,
  size and pull count. All eight resolve against live data.

### Fixed

- The README, `AGENTS.md`, the roadmap and this file all said no image was
  published. Pushes to `dev` have been publishing `0.1.0-dev` and `dev` to
  `jschnabel/muninn` and to `ghcr.io/joshua-schnabel/muninn.io` since the CI/CD
  work landed, and the quick start named `ghcr.io/…:0.1.0`, a tag that did not
  exist. The quick start pinned `0.1.0-dev` until this release cut the tag it
  had been naming; it now pins `0.1.0`.

- `muninn validate --with-telegraf` failed inside the shipped image. It rendered
  its scratch file through `tempfile`, which writes to `/tmp`, and the hardened
  container has a read-only root filesystem — so the one command an operator
  would run *in the container* to check a configuration exited `30` with
  `Read-only file system`. It now writes into the tmpfs that
  `runtime.generated_config_path` names, and falls back to the system temp
  directory when that directory does not exist, so the command still works on a
  developer's machine. It does not create the directory: that would be muninn
  making a directory outside a container to hold a resolved credential.
- `render-config --output` wrote a world-readable file. With
  `--unsafe-show-secrets` that file holds a real token. The supervisor's writer
  had produced `0600` since WP6; this second one used a plain `fs::write`. Both
  now go through one writer, which sets the mode at creation rather than
  afterwards — closing the window in which the file exists with the umask's mode
  and already contains the token.
- `runtime.host_mount_prefix` was still validated with `starts_with('/')`, the
  Linux-shaped approximation of "absolute" that was corrected for
  `runtime.generated_config_path` and left here. Harmless in production, where
  the value is `/hostfs`; it rejected a host-absolute path on the machine the
  tests run on.
- A host whose `/etc/os-release` carries only `PRETTY_NAME` — Docker Desktop's VM
  does exactly this — was reported as "not Debian-family" and refused the start,
  because both the startup check and the updates module's preconditions read the
  first os-release file they could open and stopped there. `/usr/lib/os-release`
  held `ID=debian` all along. Both now read the locations in order and take the
  first non-empty value of each field, through one shared function.
- The port-collision check treated two listeners on port 0 as a conflict. Port 0
  means "any free port" and the OS hands out a different one to each, so this
  rejected a configuration that works — and it is what the tests and the
  integration stack use to avoid fighting over ports.

### Fixed (earlier)

- Signal handlers were installed inside the supervise loop, leaving a window
  during startup where SIGTERM had its default disposition and killed muninn
  instead of shutting it down. They are now installed before any startup work.
  Found by the lifecycle test on its first run under Linux.
- `runtime.generated_config_path` was validated with `starts_with('/')`, a
  Linux-specific approximation of "absolute". It now accepts both a POSIX
  absolute path and a host-absolute one, so a production configuration validates
  on a developer's machine and the tests can use a temporary directory.

- A validation rule compared `runtime.shutdown_grace_period` against
  `agent.flush_interval`, on the theory that a short grace period discards the
  collection cycle in progress. Telegraf flushes immediately on SIGTERM rather
  than waiting for the next tick, so the bound that matters is the output
  timeout. The rule and the four documents repeating the claim are corrected.
- `muninn.integration.yaml` set `shutdown_grace_period` equal to
  `outputs.influxdb.timeout`, leaving no room for a teardown flush.

### Decided

- Approach A adopted for reading host package state — read-only host mounts plus
  `apt-get -s dist-upgrade`. Measured to reproduce each host's own answer exactly
  on Debian 12/13 and Ubuntu 22.04/24.04, including across distributions, under
  non-root with all capabilities dropped, leaving the host tree byte-identical.
  ADR-0009 moves from proposed to accepted.
- The runtime base image is `debian:12-slim` rather than distroless, because
  approach A needs `apt` and `dpkg`. Measured cost: 88 packages instead of 10,
  5 CRITICAL / 17 HIGH CVEs instead of none — all currently unfixable, four of the
  five CRITICAL in `perl-base`, which muninn never invokes. Tracked as R7.

### Notes

This is a `0.x` release: the surfaces [`docs/versioning.md`](docs/versioning.md)
names are the ones muninn intends to keep, and it has not yet run long enough
anywhere to promise a `1.0`. Every command works — `run`, `validate`,
`render-config`, `check-runtime`, `healthcheck`, `update-check`, `image-check`
and `version` — and the container image builds for `linux/amd64` and
`linux/arm64` and passes its tests under the full hardening. `0.1.0` is the same
pipeline output the pre-release tags `0.1.0-dev` and `dev` have been carrying,
published from one build to `jschnabel/muninn` and mirrored byte-identically to
`ghcr.io/joshua-schnabel/muninn.io`.

Three findings during the design package changed the design away from the
project brief:

- Validation uses `telegraf config check`, not `--test`, so it never binds the
  port the real process needs.
- Exclusion options do not exist on the relevant plugins and must render as
  `tagdrop` sub-tables, which forces a declared render order rather than sorted
  keys.
- There is no `inputs.load`; the `load` and `system` modules merge into one
  plugin instance.

[Unreleased]: https://github.com/joshua-schnabel/muninn.io/compare/v1.1.5...HEAD
[1.1.5]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.5
[1.1.4]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.4
[1.1.3]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.3
[1.1.2]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.2
[1.1.1]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.1
[1.1.0]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.1.0
[1.0.0]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v1.0.0
[0.3.0]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v0.3.0
[0.2.1]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v0.2.1
[0.2.0]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v0.2.0
[0.1.1]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v0.1.1
[0.1.0]: https://github.com/joshua-schnabel/muninn.io/releases/tag/v0.1.0
