# ADR-0011 — Pin Telegraf by tarball and verified checksum

**Status:** accepted · **Date:** 2026-08-02

## Context

The image ships a specific Telegraf build. muninn generates configuration against
a specific plugin surface — option names, defaults and semantics all move between
minor releases (`inputs.system.include` and
`outputs.prometheus_client.name_sanitization` are both recent additions) — so
"whatever Telegraf is current" is not an acceptable input to the build.

Two ways to pin: copy the binary out of the official image at a digest, or
download the release tarball and verify its checksum.

## Decision

Download the release tarball from `dl.influxdata.com` at an explicit version and
verify it against a recorded checksum, per architecture.

Version and checksums are in [`binary-pins.env`](../../binary-pins.env) and
nowhere else: the Dockerfile, muninn's own version check, the tests and the
scripts read them there.

Upstream publishes the checksums as `<tarball>.DIGESTS`, in `sha256sum -c`
format. The build fails on a mismatch — it does not warn and continue.

muninn additionally compares the runtime binary's reported version against the
version it was built for, and refuses to start on a mismatch
(`TELEGRAF_START`, 21).

## Consequences

- Bumping Telegraf is a change to one file, visible in the diff. It cannot happen
  by rebuilding.
- The two checksums have to be updated together, and a mismatch on one
  architecture fails only that leg of the build — which is the correct outcome,
  but worth knowing when a release looks half-broken.
- Verification is explicit and auditable in the Dockerfile: anyone reading it can
  see what is being fetched and what it must hash to. There is no trust in a tag
  or a registry account.
- A single verified artefact per architecture means the SBOM and the licence
  documentation have one unambiguous Telegraf version to name.
- The runtime image contains only the Telegraf *binary*, not the upstream image's
  entrypoint scripts, default configuration or user setup — none of which muninn
  wants, since it manages configuration and lifecycle itself.
- Dependabot does not track `dl.influxdata.com` URLs, so the project watches
  upstream itself; see the amendment.

## Amendment, 2026-12-29 — the pipeline moves the pin

Until then a bump was a change by hand in nine places, and a fix in Telegraf
waited for someone to make it. Decided by the maintainer:

- A patch or minor release that is 48 hours old is proposed and merged by itself
  when every gate is green. A major is the maintainer's.
- It is taken only if the checksum beside the download, the one in the GitHub
  release notes and the downloaded bytes agree.
- The next automatic release is then a **minor** one, because a Telegraf bump can
  change metrics ([`versioning.md`](../versioning.md)).
- A fix for a critical vulnerability is taken without the wait.

The price: **nobody reads a Telegraf changelog before it ships.** The gates catch
an option that vanished, a configuration that is refused and a stack that stops
delivering. They do not catch a metric that keeps its name and changes its
meaning.

## Alternatives considered

**`COPY --from=telegraf:1.39.2@sha256:…`** — pull the official image at a digest
and copy the binary out. One value covers both architectures, and Renovate can
update it automatically. Genuinely attractive.

Rejected because the digest pins the *image*, and what actually needs pinning is
the binary. The image contains an entrypoint, a default config and a user setup
that muninn discards, so the digest ties the build to bytes it does not use and
would churn whenever any of them changes. The tarball checksum names exactly the
artefact that ships. It also keeps the build independent of Docker Hub
availability and rate limits, which matters in CI.

**Build Telegraf from source at a pinned commit.** Rejected: it adds a Go
toolchain and a long compile to every image build, for a reproducibility gain the
checksum already provides.

**Use the distribution's Telegraf package.** Rejected: version depends on the
base image's release cycle, which is precisely the moving target this ADR exists
to eliminate.
