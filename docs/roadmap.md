# Roadmap

What is left, and what is deliberately not being done. What already shipped is in
[`CHANGELOG.md`](../CHANGELOG.md); why it was built that way is in
[`adr/`](adr/).

## Where things stand

muninn is feature-complete and released. Every module works, the container image
builds for `linux/amd64` and `linux/arm64` and passes its tests under the full
hardening, the whole path from YAML to a running Telegraf is exercised end to
end, and the pipeline builds, scans, tests and publishes it.

Releases go to `jschnabel/muninn`, mirrored to
`ghcr.io/joshua-schnabel/muninn.io`. Pushes to `dev` publish a pre-release tag
alongside them. `CHANGELOG.md` is the record of what has shipped and the version
gate's authority — the next version is cut by naming it there and opening a
`dev → main` pull request, and the pipeline tags the release from it.
[`releasing.md`](releasing.md) is the runbook.

## Next

**More host signals.** Agreed as wanted on 2026-12-30, not started. Feasibility
was read from the source of the pinned Telegraf and from Docker's default
seccomp and AppArmor profiles, **not measured on a host** — measuring comes
first for each. None should need a capability or a mount the deployment does not
already have. Every module stays off by default, and the key names are decided
when it is built, because a release freezes them.

- **Container health.** `inputs.docker` already emits it, with restart count and
  out-of-memory kills, so the `docker` module should deliver it today. Missing
  are the documentation and a test. The same change should correct
  [`modules.md`](modules.md): two passages still say the host's own registry
  login is enough for `image_updates`, and the `registry_auth` text also sits
  under `updates`.
- **Reboot required.** Part of `updates`. `/run/reboot-required` alone is not
  enough: Debian does not always create it, so its absence is not evidence. The
  running kernel has to be compared with the newest installed one as well.
- **RAID.** `inputs.mdstat` reads failed disks and rebuild progress of Linux
  software RAID. Hardware RAID and ZFS are not covered by it.
- **Temperature.** `inputs.temp` reads the host's `/sys`. Virtual machines
  usually have no sensor, and that must not look like a healthy reading.
- **Clock.** `inputs.timex` asks the kernel. Synchronised or not, and the
  maximum error, are the values to rely on; the offset may stay at zero
  depending on the time service.
- **System services, from an allow-list.** Whether a named service has running
  processes, read from the host's cgroup tree. That fits long-running services,
  not timer jobs, and cannot tell failed from stopped. `inputs.systemd_units`
  can, but needs the host's D-Bus, which AppArmor is expected to deny on Ubuntu;
  loosening that profile is not the plan.

**Validate the Ubuntu security classification against `apt-check`.** The
classification itself is fixed — it asks `apt-cache policy` which origins the
candidate version is available from, rather than reading the one origin apt
prints ([ADR-0009](adr/0009-updates-module-approach.md), [R8](risks.md)). What
is still open is the *ground truth*: it is a second implementation of the same
rule in awk, so if the rule is wrong both are wrong together. Ubuntu's own
`/usr/lib/update-notifier/apt-check` is the independent authority, and it cannot
be installed into a fixture without changing the package state being measured.
Somewhere between "build the fixture, then install it" and "run apt-check in a
sibling container against the exported rootfs".

**Split `distribution_query_failed` by cause, if it is worth it.** The token
covers four distinct situations — the registry was unreachable, the credential
was rejected, the repository is not there, and an image built locally on a
containerd image store that never left the host. The daemon's HTTP status
separates at least the first three and the module already keeps it, so this is
now a measurable change rather than an invented distinction — which is what
[R9](risks.md) required before it could be made. It changes a label vocabulary
an operator may have in alert rules, so it needs its own decision.

**Two unmaintained crates, accepted until 2027-03-28.** `unsafe-libyaml` (under
`serde_yaml_ng`) and `humantime` have no maintainer and no successor version. No
vulnerability is known in either, and both only ever read the operator's own
configuration file. Before the date passes, decide on replacements: `deny.toml` is
the authority, and once it has passed the advisory blocks a release again.

**A bounded restart, if operational experience asks for it.** Off by default, at
most three attempts, exponential backoff — the room
[ADR-0002](adr/0002-supervisor-no-restart-loop.md) left. Decide from watching
muninn run, not in advance. [O3](risks.md).

**Hosts beyond Debian and Ubuntu.** The updates module is the only Debian-shaped
part; everything else is `gopsutil` reading `/proc` and works anywhere Telegraf
does. Adding a distribution means a second implementation behind the same
interface, not a rewrite. Nothing is planned until someone needs it.

## Not planned

- **Raw Telegraf TOML.** [ADR-0004](adr/0004-no-raw-toml.md) — it is what makes
  validation, determinism and useful error messages possible.
- **Configuration reload.** Change the YAML, restart the container.
- **Windows and macOS hosts.**
- **SMART values of disks.** They need the raw devices and `CAP_SYS_RAWIO`, for
  NVMe `CAP_SYS_ADMIN`, which would undo the container's hardening. The kernel's
  own error counters may be a substitute; nobody has checked that yet.
- **Ready-made alert rules and dashboards.** muninn delivers the metrics; what to
  do with them is the operator's decision.

## History

muninn was built in thirteen work packages between 2026-07 and 2026-08-03, from
the design package through to the release pipeline. The record is the git
history and [`CHANGELOG.md`](../CHANGELOG.md); the decisions that outlived the
process are in [`adr/`](adr/), and the measurements behind the updates module are
in [`updates-evidence.md`](updates-evidence.md).

## Related

- [`risks.md`](risks.md) — the open risks these items come from
- [`releasing.md`](releasing.md) — how the next version gets cut
- [`versioning.md`](versioning.md) — what a version number promises
