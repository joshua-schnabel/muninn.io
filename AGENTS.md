# AGENTS.md

Canonical context for AI coding agents working on **muninn.io**. Single source of
truth for how to work here; every tool (Claude Code, Cursor, Aider, Gemini CLI, …)
should read it first. Human-facing depth lives in the linked docs — this file
summarises and points, it does not duplicate.

---

## 1. What this project is

muninn.io is a **supervisor and configuration layer around Telegraf**, written in
Rust. An operator writes one small YAML file; muninn validates it, generates a
complete Telegraf configuration, has Telegraf verify that configuration, starts
Telegraf as a child process, and then supervises it and serves health endpoints.
It ships as one hardened, multi-arch container holding both binaries.

Telegraf is the telemetry engine. muninn never touches a *host* metric — it does
not collect, transform or forward one. The two exceptions are the ones it
generates about the host's own state: `updates` and `image_updates` produce
influx line protocol that Telegraf reads back through `inputs.exec`, because
Telegraf has no plugin for either ([ADR-0009](docs/adr/0009-updates-module-approach.md),
[ADR-0013](docs/adr/0013-image-updates-via-docker-api.md)). muninn's own
operational metrics are a separate surface on the health port
([`docs/self-metrics.md`](docs/self-metrics.md)).

**Status: released. The [latest release](https://github.com/joshua-schnabel/muninn.io/releases/latest)
names the current version. The stable surfaces in
[`docs/versioning.md`](docs/versioning.md) are frozen; `dev` keeps publishing
pre-release images alongside it.**
[`docs/roadmap.md`](docs/roadmap.md) carries what is still open and is the one
place it is tracked — do not restate it here, it goes stale. What already shipped
is in [`CHANGELOG.md`](CHANGELOG.md). Start with
[`docs/architecture.md`](docs/architecture.md).

Sibling project: [huginn.io](https://github.com/joshua-schnabel/huginn.io), same
maintainer. muninn takes its conventions.

---

## 2. Working with the maintainer

- **Language:** reply to the maintainer (**Joshua**) in **German**. Keep
  everything committed — code, comments, commit messages, docs, this file — in
  **English**.
- **Autonomy (solo project, Joshua is sole maintainer):** act pragmatically
  within the guardrails in §3. Execute the task, report concisely, ask only at
  genuine forks. Land work as a **pull request**, never directly on a protected
  branch.
- **Verify before changing.** Confirm versions, API shapes and facts against the
  actual source or official docs before editing. This project has already found
  three places where a plausible assumption about Telegraf was wrong — see §6.
  When unsure, check.
- **Security is a first-class priority.** muninn handles credentials, mounts the
  host filesystem, and can be given the Docker socket. Weigh every change through
  a security lens and call out anything with a security dimension. §9 is not
  optional polish.
- **Don't duplicate.** Reuse existing helpers; when documenting, link the
  canonical page rather than copying it.

---

## 3. Hard rules — never without explicit approval

Stops, not preferences. Ask first, every time:

1. **Never push to `main` or `dev`.** All changes go through a PR from a
   `feature|fix|chore|docs|test/<name>` branch.
2. **Never merge or approve PRs.** Opening them is fine.
3. **Never change repository settings, secrets or rulesets.** No Actions secrets,
   branch protection or repo configuration.
4. **Never add a dependency, and never rewrite history or force-push**, without
   asking. New crates change the supply-chain surface; history rewrites are
   destructive.
5. **Never accept a snapshot without reading the diff.** `cargo insta accept` on
   an unread diff turns the test suite into a record of whatever the code happens
   to do. Use `cargo snap-review`.
6. **Never hand-push a `v*` tag.** The release tag is the pipeline's output: it is
   created after every gate has passed, and `release.yml` starts from it.

Everything else — editing code and docs, opening PRs, running the gates — is fair
game.

---

## 4. Architecture & where things live

Cargo workspace; one bounded responsibility per crate:

| Crate | Role |
|---|---|
| `muninn/` | Binary: CLI, logging init, startup sequence, supervisor wiring |
| `crates/muninn-core/` | Config model, loading, validation, secrets, durations, errors, exit codes |
| `crates/muninn-telegraf/` | Typed Telegraf model, TOML renderer, `config check` validator, child process, version check |
| `crates/muninn-modules/` | `MonitoringModule` trait, twelve modules, two outputs |
| `crates/muninn-health/` | Liveness, readiness, status, self-metrics |

Dependencies point one way: `muninn` → everything; `muninn-modules` →
`muninn-telegraf` → `muninn-core`; `muninn-health` → `muninn-core`. No cycles.
`muninn-core` knows nothing about Telegraf.

**Control flow** — a state machine over one child process, not a data pipeline:

```
config → validate → check runtime → render → write → telegraf config check
       → spawn telegraf → supervise → forward signals → wait → exit
```

Other locations: `config/` (the example YAMLs), `docs/reference/` (the verified
target TOML and the ordering fixtures), `docs/adr/`, `scripts/` (the system test
suites and the fixture builders they use), `deny.toml`, `.cargo/config.toml`.

---

## 5. Commands (the gates)

```bash
cargo fmt --all -- --check                                # format
cargo clippy --workspace --all-targets --all-features -- -D warnings -W deprecated
cargo lint-code                                           # no unwrap(), panic!, unsafe outside tests
cargo test --workspace --locked
cargo deny check                                          # advisories, licences, bans, sources
cargo llvm-cov --workspace --lcov --output-path lcov.info --fail-under-lines 80
cargo build --release --locked
```

Aliases for all of these are in `.cargo/config.toml` (`cargo lint`, `cargo t-all`,
`cargo cov-ci`, `cargo audit-all`).

The design package's own verification, part of `scripts/verify-design-package.sh`,
which CI runs in the `reference` job:

```bash
# the reference TOML must be accepted by the pinned Telegraf
V=$(bash scripts/binary-pins.sh get TELEGRAF_VERSION)
docker run --rm -v "$PWD/docs/reference:/ref:ro" "telegraf:$V" \
  telegraf config check --strict-env-handling --config /ref/telegraf.reference.conf
```

CI runs all of these on every PR, plus the image build, Trivy, Semgrep and the
three system suites — see [`docs/ci-cd.md`](docs/ci-cd.md). Run them locally
anyway before pushing: the image jobs take tens of minutes, and a red pipeline
is a slower way to learn that `cargo fmt` was not run.

---

## 6. Facts that shape the code

Each cost real investigation, and each contradicts a plausible assumption. Do not
undo them. All four are upstream facts — about Telegraf, or about Docker.

**`telegraf config check`, not `--test`.** `config check` initialises plugins
without starting them. `--test` runs a collection cycle, which means
`outputs.prometheus_client` binds `:9273` — the port the real process is about
to need — and it prints `Outputs are not used in testing mode!`, so it does not
validate the output path it appears to.
[ADR-0006](docs/adr/0006-validate-with-config-check.md)

**The renderer must not sort keys.** Exclusions have no plugin options and render
as `tagdrop` sub-tables, which Telegraf requires at the *end* of a plugin block.
Alphabetical ordering puts the table first and silently breaks every option after
it — measured: 5 disk metrics versus 15, and `config check` exits 0 both ways.
Fixtures in `docs/reference/ordering-{correct,broken}.conf`.
[ADR-0007](docs/adr/0007-tagdrop-and-render-order.md)

**There is no `inputs.load`.** Load, uptime and users are groups of
`inputs.system`, so the `load` and `system` modules merge into one instance. Two
instances would collect every metric twice, and nothing would complain.
[ADR-0008](docs/adr/0008-system-and-load-merge.md)

**The Docker Engine API chunks every JSON response** — a Docker fact rather than
a Telegraf one, and the newest of the four. `/containers/json`,
`/images/{id}/json` and `/distribution/{ref}/json` all answer
`Transfer-Encoding: chunked` with no `Content-Length` (measured on Docker 29.3.1
/ API 1.54). They are not streaming endpoints; the daemon simply does not know
the length when it writes the header. `image_updates` shipped a client that
refused chunked responses "because none of these endpoints streams" and
therefore reported `docker_unreachable` against every real daemon —
`probe.rs` escapes needing a decoder only because it sends `HTTP/1.0` and reads
no body. **Every unit test passed**: each one hand-wrote a `Content-Length`
response, and a hand-written fake agrees with whoever wrote it. Only
`scripts/image-updates-test.sh`, against a live daemon, found it.
[ADR-0013](docs/adr/0013-image-updates-via-docker-api.md)

---

## 7. Conventions

### Coding style

- **Match the surrounding code** — naming, module layout, comment density,
  idioms. Consistency beats preference.
- `snake_case` items, `CamelCase` types, descriptive names. Test names read as
  English sentences (`rejects_unknown_key`), not `test_*` or `should_*`.
- **No `unwrap()` / `expect()` / `panic!` in non-test code.** Return a `Result`
  and propagate with `?`. Panics are for tests and genuinely unreachable
  invariants, marked `#[expect(…, reason = "…")]`. `cargo lint-code` enforces it,
  and the same for `unsafe`.
- Small, single-purpose functions; tight crate surfaces (`pub` only what other
  crates need).
- Doc-comment (`///`) a public item when its name and type do not say enough.
  Comments explain the **why**, not the what.
- **Never repeat a version number in prose.** A version belongs where it is the
  authority — `rust-version` in `Cargo.toml`, the pins in the `Dockerfile`, a
  `fixed_version` in `.trivyignore.yaml` — and everywhere else you name the
  field and let the reader look. A number copied into a sentence is wrong the
  morning after Dependabot bumps it, and nothing fails when it goes stale.
  Two exceptions, because they are records rather than claims about now:
  a **historical incident** and a **dated measurement** — the tables in
  [`docs/updates-evidence.md`](docs/updates-evidence.md) and the ADR-0009 cells
  are exactly that. Both keep their numbers, and both say when.
- `cargo fmt` defaults (no `rustfmt.toml`); **fix** clippy rather than
  `#[allow]`-ing it, and if an allow is genuinely needed, give a one-line reason.
- Avoid `unsafe`. Adding a dependency needs approval (§3).

### Project idioms

- **Errors:** `MuninnError` (`thiserror`) in `muninn-core::error`, with
  `type Result<T>`. No library returns an error reduced to text. Exit codes live in
  `muninn-core::exit` and are a public contract —
  [`docs/supervision.md`](docs/supervision.md).
- **Config:** every struct carries `#[serde(deny_unknown_fields)]`. A typo'd key
  must fail the load. Durations are `30s`/`5m`/`1h`, never bare integers.
- **Secrets:** file paths only, never inline values. Wrapped in a type whose
  `Debug` and `Display` render `***`, with `expose()` called only
  where a value has to be written, sent or masked. Errors name the path, never the contents.
- **Async:** single tokio runtime; long-running components are `tokio::spawn`ed;
  `tokio::select!` multiplexes shutdown with timers; `#[tokio::test]` for async
  tests.
- **Logging:** `tracing` + `tracing-subscriber` (`EnvFilter`), human by default,
  JSON via `logging.format`. Structured fields, not interpolated prose.
- **Rendering:** no module builds TOML with `format!`. Everything goes through
  the typed model and the one serialiser —
  [`docs/telegraf-rendering.md`](docs/telegraf-rendering.md).
- **MSRV** is `rust-version` in `Cargo.toml`; edition 2024, resolver 3. Note
  resolver 3 is MSRV-aware and will
  hold a dependency back rather than require a newer compiler — which is how a
  project silently stays on the release before a CVE fix. If the floor starts
  constraining resolution, **raise the floor**, do not accept the old crate.
  The Docker build is the real MSRV gate.
- **Testing:** unit tests inline in `#[cfg(test)]`; cross-crate and whole-binary
  behaviour in `muninn/tests/`. **Don't sleep — poll.** Tests touching the
  environment must be serialised. Line coverage has a floor, `--fail-under-lines`.
  [`docs/testing.md`](docs/testing.md)

---

## 8. Git & PR workflow

- Branch off `dev` with a valid prefix: `feature/` · `fix/` · `chore/` · `docs/`
  · `test/`. A branch that does not match the prefix is **auto-deleted** by
  `auto-pr.yml`.
- **`dev` takes finished work only.** It is what gets tested and released, and an
  unfinished feature there holds every automatic release, a security fix included.
  Until then a feature lives on its own branch; to try it out, start *CI* there by
  hand with **image** ticked ([`docs/ci-cd.md`](docs/ci-cd.md#a-test-image-of-a-branch)).
- **`main` changes only through `dev`**, without exception.
- **Open the pull request yourself** — `gh pr create --base dev`. No workflow
  opens one for you.
- Flow: `feature/* → dev` (squash) → `main` (merge commit). No direct pushes
  (§3).
- **Conventional Commits:** `feat · fix · chore · docs · test · refactor · perf ·
  style`. End commit bodies with the `Co-Authored-By` trailer.
- Commit messages explain **why**, and state what was verified. "Verified: X
  passes" beats "should work".
- **Pipeline standard.** After every release, whenever `standard:` in
  `.github/pipeline-profile.yml` is more than 30 days behind pipeline-template's
  `main`, and when Joshua says the standard changed, run the `pipeline-sync`
  skill. It proposes one pull request and moves the marker.

---

## 9. Security posture — high priority

muninn mounts the host filesystem read-only, handles credentials, and can be
given the Docker socket. Any change touching secrets, the container, mounts,
network exposure, dependencies or workflow permissions must be reasoned about
explicitly and flagged in the PR.

- **Secrets are file paths only.** Never a YAML value, never an environment
  variable, never logged. The redaction is a property of the type, not a
  convention.
- **The generated config holds resolved secrets** and therefore lives on a tmpfs,
  root-only, never persisted, never mounted out.
  [ADR-0003](docs/adr/0003-ephemeral-generated-config.md)
- **The host mount is real exposure.** `/:/hostfs:ro` includes `/etc/shadow`.
  Documented plainly in [`docs/host-mounts.md`](docs/host-mounts.md), not softened.
- **The Docker socket is root-equivalent**, and `:ro` does not change that.
  Module off by default, proxy recommended, read-only API use.
  [ADR-0010](docs/adr/0010-docker-socket.md)
- **Container:** non-root, read-only root filesystem, `no-new-privileges`, all
  capabilities dropped, tmpfs at `/run/muninn`. Never `--privileged`.
- **Supply chain:** Telegraf pinned by checksum
  ([ADR-0011](docs/adr/0011-telegraf-pinning.md)), `Cargo.lock` committed,
  cargo-deny gating advisories and licences, OpenSSL banned outright.
  `advisories.yml` and `image-scan.yml` repeat the checks daily, because a finding
  needs no commit to become true.
- **An unfixed critical or high finding stays out of public places.** It goes to
  Joshua directly and into a private security advisory, never into a commit, pull
  request, issue, changelog or run title before a release contains the fix. That
  includes naming the CVE or package that still blocks a release.
- **A failed check never reports a healthy value.** This is the project's
  sharpest rule: `0 updates` when the check failed is worse than no metric at
  all, because an alert rule cannot tell them apart afterwards.

---

## 10. Doc map

| Topic | Read |
|---|---|
| What is still open | [`docs/roadmap.md`](docs/roadmap.md) |
| Architecture, startup, state machine | [`docs/architecture.md`](docs/architecture.md) |
| Config reference (every key) | [`docs/configuration.md`](docs/configuration.md) |
| Module reference | [`docs/modules.md`](docs/modules.md) |
| muninn's own metrics | [`docs/self-metrics.md`](docs/self-metrics.md) |
| How the TOML is generated | [`docs/telegraf-rendering.md`](docs/telegraf-rendering.md) |
| Signals, exit codes, diagnosis | [`docs/supervision.md`](docs/supervision.md) |
| What to mount and why | [`docs/host-mounts.md`](docs/host-mounts.md) |
| Testing pyramid, coverage, no-sleep rule | [`docs/testing.md`](docs/testing.md) |
| Container hardening | [`docs/hardening.md`](docs/hardening.md) |
| The security reviews, newest first | [`docs/security-audit.md`](docs/security-audit.md) |
| Vulnerability reporting | [`docs/SECURITY.md`](docs/SECURITY.md) |
| Contributor workflow | [`docs/CONTRIBUTING.md`](docs/CONTRIBUTING.md) |
| SemVer policy, stable surface | [`docs/versioning.md`](docs/versioning.md) |
| Symptom → cause → fix | [`docs/troubleshooting.md`](docs/troubleshooting.md) |
| CI/CD and repository setup | [`docs/ci-cd.md`](docs/ci-cd.md) |
| Every workflow explained | [`docs/workflows.md`](docs/workflows.md) |
| Release runbook | [`docs/releasing.md`](docs/releasing.md) |
| Open risks | [`docs/risks.md`](docs/risks.md) |
| Architecture decisions | [`docs/adr/`](docs/adr/) |
| Why the updates module works | [`docs/updates-evidence.md`](docs/updates-evidence.md) |
