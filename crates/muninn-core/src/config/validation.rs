//! Semantic validation: the rules serde cannot express.
//!
//! Every rule here exists because breaking it produces a failure that is harder
//! to diagnose later than here — a listener that silently does not start, an
//! agent that collects nothing, a metric that is quietly wrong. Each carries a
//! comment saying which failure it prevents, because a rule whose reason has
//! been forgotten is a rule someone eventually deletes.
//!
//! # Errors versus warnings
//!
//! An error is a configuration that cannot do what it says. A warning is one
//! that can, but probably does not mean to.
//!
//! Warnings are *returned* rather than logged, because validation runs before
//! the tracing subscriber exists — the log level to initialise it with comes
//! from this very configuration. Anything logged here would go nowhere. The
//! caller emits them once logging is up.

use std::net::SocketAddr;

use crate::config::model::*;
use crate::error::{MuninnError, Result};
use crate::secret;

/// Validate `cfg`, returning warnings on success.
pub fn validate(cfg: &ConfigV1) -> Result<Vec<String>> {
    // The version is checked by the loader before we get here, so by this point
    // every key below is known to belong to this schema.
    let mut warnings = Vec::new();

    validate_agent(cfg, &mut warnings)?;
    validate_runtime(cfg, &mut warnings)?;
    validate_modules(cfg, &mut warnings)?;
    validate_outputs(cfg, &mut warnings)?;
    validate_listeners(cfg)?;

    Ok(warnings)
}

// ---------------------------------------------------------------------------
// Agent
// ---------------------------------------------------------------------------

fn validate_agent(cfg: &ConfigV1, warnings: &mut Vec<String>) -> Result<()> {
    // A zero interval makes Telegraf's collection timer fire continuously.
    require_positive(cfg.agent.interval, "agent.interval")?;
    require_positive(cfg.agent.flush_interval, "agent.flush_interval")?;

    // Sub-second host metrics are not a resolution anyone needs, and asking for
    // them costs real CPU on the host being measured. Almost always a unit
    // mistake — `interval: 500ms` where `500s` was meant.
    if cfg.agent.interval.as_millis() < 1000 {
        return Err(MuninnError::config(format!(
            "agent.interval is {} — sub-second collection is not supported; use 1s or more",
            cfg.agent.interval
        )));
    }

    // Not an error: a long flush is a legitimate choice for a low-volume fleet.
    // But it delays every metric by up to that long, which surprises people who
    // set it while thinking about write volume.
    if cfg.agent.flush_interval > cfg.agent.interval {
        warnings.push(format!(
            "agent.flush_interval ({}) is longer than agent.interval ({}) — \
             metrics will be delayed by up to one flush period",
            cfg.agent.flush_interval, cfg.agent.interval
        ));
    }

    // `omit_hostname` with an explicit hostname is contradictory: one of the two
    // was almost certainly meant to be the other.
    if cfg.agent.omit_hostname && !cfg.agent.hostname.is_empty() {
        warnings.push(format!(
            "agent.omit_hostname is true, so agent.hostname ('{}') has no effect",
            cfg.agent.hostname
        ));
    }

    Ok(())
}

// ---------------------------------------------------------------------------
// Runtime
// ---------------------------------------------------------------------------

fn validate_runtime(cfg: &ConfigV1, warnings: &mut Vec<String>) -> Result<()> {
    require_positive(
        cfg.runtime.shutdown_grace_period,
        "runtime.shutdown_grace_period",
    )?;
    // A relative path would be resolved against whatever directory the process
    // happens to start in, which in a container is not something the operator
    // controls or can predict.
    if !is_absolute_path(&cfg.runtime.generated_config_path) {
        return Err(MuninnError::config(format!(
            "runtime.generated_config_path '{}' must be an absolute path",
            cfg.runtime.generated_config_path
        )));
    }

    // The generated file holds resolved secrets in plaintext, so it belongs on a
    // tmpfs. muninn cannot verify that from the path alone, but a path outside
    // the conventional runtime directories is worth questioning — persisting it
    // would put credentials on disk. See ADR-0003.
    if !cfg.runtime.generated_config_path.starts_with("/run/")
        && !cfg.runtime.generated_config_path.starts_with("/tmp/")
        && !cfg.runtime.generated_config_path.starts_with("/dev/shm/")
    {
        warnings.push(format!(
            "runtime.generated_config_path '{}' is outside /run, /tmp and /dev/shm — \
             this file contains resolved secrets and must live on a tmpfs, never on persistent storage",
            cfg.runtime.generated_config_path
        ));
    }

    // Through the same helper as `generated_config_path` above, and for the same
    // reason: `starts_with('/')` is a Linux-shaped approximation of "absolute"
    // that rejects a host-absolute path on the machine the tests run on.
    if !cfg.runtime.host_mount_prefix.is_empty()
        && !is_absolute_path(&cfg.runtime.host_mount_prefix)
    {
        return Err(MuninnError::config(format!(
            "runtime.host_mount_prefix '{}' must be an absolute path, or empty to mean \
             'running directly on the host'",
            cfg.runtime.host_mount_prefix
        )));
    }

    // What the grace period has to cover is a *write*, not a collection cycle.
    // Telegraf does not wait for the next flush tick on shutdown: it logs
    // "Hang on, flushing any cached metrics before shutdown" and flushes
    // immediately (agent.go, runOutputs). So the bound that matters is how long
    // one write attempt may take, which is the output timeout — comparing
    // against agent.flush_interval would be measuring the wrong thing.
    if cfg.outputs.influxdb.enabled
        && cfg.runtime.shutdown_grace_period <= cfg.outputs.influxdb.timeout
    {
        warnings.push(format!(
            "runtime.shutdown_grace_period ({}) does not exceed outputs.influxdb.timeout ({}) — \
             a shutdown flush cannot complete even one write attempt, so buffered metrics \
             will be lost on every restart",
            cfg.runtime.shutdown_grace_period, cfg.outputs.influxdb.timeout
        ));
    }

    Ok(())
}

// ---------------------------------------------------------------------------
// Modules
// ---------------------------------------------------------------------------

fn validate_modules(cfg: &ConfigV1, warnings: &mut Vec<String>) -> Result<()> {
    let m = &cfg.modules;

    // An agent with outputs but no modules starts, connects, and reports
    // nothing — indistinguishable from a broken collector. There are no implicit
    // defaults, so this is always a mistake rather than a minimal setup.
    if !m.any_enabled() {
        return Err(MuninnError::config(
            "no module is enabled — muninn would collect nothing. \
             Enable at least one under `modules:` (see docs/modules.md)"
                .to_string(),
        ));
    }

    // Host metrics from a container need the prefix. Without it Telegraf reports
    // the *container's* CPU, memory and disks as the host's: plausible numbers
    // about the wrong machine, with no error anywhere. This cannot be fatal —
    // running muninn directly on a host is legitimate and wants an empty prefix
    // — so it is a warning the caller escalates once it knows it is in a
    // container.
    if cfg.runtime.host_mount_prefix.is_empty() && m.any_needs_host_mount() {
        warnings.push(
            "runtime.host_mount_prefix is empty, which means 'running directly on the host'. \
             In a container this reports the container's own CPU, memory and disks as if they \
             were the host's — set it to /hostfs and mount /:/hostfs:ro"
                .to_string(),
        );
    }

    reject_blank_patterns(
        &m.disks.exclude_filesystems,
        "modules.disks.exclude_filesystems",
    )?;
    reject_blank_patterns(
        &m.disks.exclude_mountpoints,
        "modules.disks.exclude_mountpoints",
    )?;
    reject_blank_patterns(
        &m.disks.include_mountpoints,
        "modules.disks.include_mountpoints",
    )?;
    reject_blank_patterns(
        &m.disk_io.include_devices,
        "modules.disk_io.include_devices",
    )?;
    reject_blank_patterns(
        &m.disk_io.exclude_devices,
        "modules.disk_io.exclude_devices",
    )?;
    reject_blank_patterns(
        &m.network.include_interfaces,
        "modules.network.include_interfaces",
    )?;
    reject_blank_patterns(
        &m.network.exclude_interfaces,
        "modules.network.exclude_interfaces",
    )?;
    reject_blank_patterns(
        &m.docker.container_include,
        "modules.docker.container_include",
    )?;
    reject_blank_patterns(
        &m.docker.container_exclude,
        "modules.docker.container_exclude",
    )?;
    reject_blank_patterns(
        &m.image_updates.container_include,
        "modules.image_updates.container_include",
    )?;
    reject_blank_patterns(
        &m.image_updates.container_exclude,
        "modules.image_updates.container_exclude",
    )?;

    // An include list is an allow-list: anything not matching stops being
    // collected. Combined with an exclude list that is a contradiction worth
    // pointing at, because the include already excluded everything else.
    warn_on_include_and_exclude(
        &m.disks.include_mountpoints,
        &m.disks.exclude_mountpoints,
        "modules.disks",
        "mountpoints",
        warnings,
    );
    warn_on_include_and_exclude(
        &m.disk_io.include_devices,
        &m.disk_io.exclude_devices,
        "modules.disk_io",
        "devices",
        warnings,
    );
    warn_on_include_and_exclude(
        &m.network.include_interfaces,
        &m.network.exclude_interfaces,
        "modules.network",
        "interfaces",
        warnings,
    );

    if m.docker.enabled {
        require_positive(m.docker.timeout, "modules.docker.timeout")?;
        validate_docker_endpoint(&m.docker.endpoint, "docker", warnings)?;

        // Telegraf's own vocabulary. A typo here is not rejected by the plugin —
        // an unknown state simply matches no container, so the module would run
        // and report nothing, which reads as "no containers".
        const STATES: [&str; 7] = [
            "created",
            "restarting",
            "running",
            "removing",
            "paused",
            "exited",
            "dead",
        ];
        if m.docker.container_states.is_empty() {
            return Err(MuninnError::config(
                "modules.docker.container_states must not be empty — no state selected means no \
                 container is ever collected"
                    .to_string(),
            ));
        }
        for state in &m.docker.container_states {
            if !STATES.contains(&state.as_str()) {
                return Err(MuninnError::config(format!(
                    "modules.docker.container_states contains '{state}', which is not a Docker \
                     container state. Valid: {}",
                    STATES.join(", ")
                )));
            }
        }
    }

    if m.updates.enabled {
        require_positive(m.updates.interval, "modules.updates.interval")?;
        // Package state changes on the scale of hours. A one-minute interval
        // would run a full apt resolution 60 times an hour for a number that
        // moves once a day.
        if m.updates.interval.as_secs() < 60 {
            return Err(MuninnError::config(format!(
                "modules.updates.interval is {} — package state does not change that fast; \
                 use 1m or more (1h is the default and is usually right)",
                m.updates.interval
            )));
        }
    }

    if m.image_updates.enabled {
        require_positive(m.image_updates.timeout, "modules.image_updates.timeout")?;
        require_positive(
            m.image_updates.registry_timeout,
            "modules.image_updates.registry_timeout",
        )?;
        require_positive(m.image_updates.interval, "modules.image_updates.interval")?;
        // One registry lookup per running container, and registries rate-limit
        // anonymous callers — Docker Hub allows 100 pulls per 6h per IP, and a
        // manifest check counts against it. A tight interval on a host with more
        // than a handful of containers would trip that quickly.
        if m.image_updates.interval.as_secs() < 60 {
            return Err(MuninnError::config(format!(
                "modules.image_updates.interval is {} — registry lookups are rate-limited and \
                 run once per container; use 1m or more (1h is the default and is usually right)",
                m.image_updates.interval
            )));
        }
        // The one call that leaves the host is the one that needs the most
        // patience. Inverting them is not wrong enough to refuse, but it is
        // almost always a mistake, and the symptom — `distribution_query_failed`
        // against a registry that answers fine by hand — points nowhere near
        // the cause.
        if m.image_updates.registry_timeout < m.image_updates.timeout {
            warnings.push(format!(
                "modules.image_updates.registry_timeout ({}) is shorter than \
                 modules.image_updates.timeout ({}): the registry lookup is the call that leaves \
                 the host and needs the longer timeout, not the shorter one",
                m.image_updates.registry_timeout, m.image_updates.timeout
            ));
        }

        validate_docker_endpoint(&m.image_updates.endpoint, "image_updates", warnings)?;
        validate_registry_auth(&m.image_updates.registry_auth, warnings)?;
    }

    Ok(())
}

/// Every registry credential names a registry, a user and a readable file.
///
/// A duplicate registry is refused rather than resolved by "last one wins":
/// which of two entries applies would decide whether a check authenticates,
/// and silently picking one is the kind of answer an operator only discovers
/// through a `distribution_query_failed` they cannot explain.
/// Two passes, and the order is the point: everything decidable from the
/// document is checked before anything is read from disk. A typo'd registry
/// host reported *after* "no such file" for a different entry sends the reader
/// to the wrong problem.
fn validate_registry_auth(entries: &[RegistryAuth], warnings: &mut Vec<String>) -> Result<()> {
    let mut seen: Vec<&str> = Vec::new();
    for (i, e) in entries.iter().enumerate() {
        let at = format!("modules.image_updates.registry_auth[{i}]");

        for (value, key) in [(&e.registry, "registry"), (&e.username, "username")] {
            if value.trim().is_empty() {
                return Err(MuninnError::config(format!("{at}.{key} must not be empty")));
            }
        }
        // A scheme here is the most likely mistake, because every other Docker
        // endpoint in this file takes one. An image reference never carries a
        // scheme, so a `https://` entry would simply never match anything and
        // the check would fail as if nothing had been configured at all.
        if e.registry.contains("://") {
            return Err(MuninnError::config(format!(
                "{at}.registry is '{}' — this is the host as it appears in an image reference, \
                 so it carries no scheme: use 'registry.example.com' or \
                 'registry.example.com:5000'",
                e.registry
            )));
        }
        if e.registry.contains('/') {
            return Err(MuninnError::config(format!(
                "{at}.registry is '{}' — this is the registry host alone, without a repository \
                 path: use 'registry.example.com', not 'registry.example.com/team/app'",
                e.registry
            )));
        }
        if seen.contains(&e.registry.as_str()) {
            return Err(MuninnError::config(format!(
                "{at}.registry '{}' is configured twice; one registry has one credential",
                e.registry
            )));
        }
        seen.push(&e.registry);

        if e.password_file.trim().is_empty() {
            return Err(MuninnError::config(format!(
                "{at}.password_file must not be empty — credentials are file paths, never values"
            )));
        }
    }

    for (i, e) in entries.iter().enumerate() {
        secret::validate_file(
            &e.password_file,
            &format!("modules.image_updates.registry_auth[{i}].password_file"),
            warnings,
        )?;
    }
    Ok(())
}

/// The Docker endpoint grammar, and the warning that comes with using one.
///
/// Shared because `docker` and `image_updates` reach the same daemon through
/// the same two schemes and carry the same root-equivalent exposure — two
/// copies would be two places for the accepted grammar to drift, and the
/// second copy is how a module ends up accepting an endpoint the other
/// rejects.
fn validate_docker_endpoint(
    endpoint: &str,
    module: &str,
    warnings: &mut Vec<String>,
) -> Result<()> {
    if endpoint.is_empty() {
        return Err(MuninnError::config(format!(
            "modules.{module}.endpoint must not be empty when the {module} module is enabled"
        )));
    }

    // unix:// and tcp:// are what the plugin accepts. Anything else is a typo
    // that would surface as a connection error after startup.
    let rest = endpoint
        .strip_prefix("unix://")
        .or_else(|| endpoint.strip_prefix("tcp://"));
    match rest {
        None => {
            return Err(MuninnError::config(format!(
                "modules.{module}.endpoint '{endpoint}' must start with unix:// or tcp://"
            )));
        }
        // A bare scheme passes the prefix test and names nothing. Left
        // unchecked it reaches the runtime layer, which has no address to
        // probe and so reports no problem — the module would then be enabled
        // and silently collect nothing.
        Some("") => {
            return Err(MuninnError::config(format!(
                "modules.{module}.endpoint is '{endpoint}' with nothing after the scheme. Give a \
                 socket path (unix:///var/run/docker.sock) or an address (tcp://proxy:2375)"
            )));
        }
        Some(_) => {}
    }

    warnings.push(format!(
        "the {module} module is enabled: access to the Docker socket is equivalent to root on the \
         host, and mounting it read-only does not change that. Consider a socket proxy — see \
         docs/modules.md#{module}"
    ));

    Ok(())
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

fn validate_outputs(cfg: &ConfigV1, warnings: &mut Vec<String>) -> Result<()> {
    let o = &cfg.outputs;

    // Collecting metrics and sending them nowhere is a misconfiguration, not a
    // minimal setup.
    if !o.any_enabled() {
        return Err(MuninnError::config(
            "no output is enabled — muninn would collect metrics and send them nowhere. \
             Enable outputs.influxdb, outputs.prometheus, or both"
                .to_string(),
        ));
    }

    if o.influxdb.enabled {
        require_non_empty(&o.influxdb.url, "outputs.influxdb.url")?;
        require_non_empty(&o.influxdb.organization, "outputs.influxdb.organization")?;
        require_non_empty(&o.influxdb.bucket, "outputs.influxdb.bucket")?;
        require_non_empty(&o.influxdb.token_file, "outputs.influxdb.token_file")?;
        require_positive(o.influxdb.timeout, "outputs.influxdb.timeout")?;

        if !o.influxdb.url.starts_with("http://") && !o.influxdb.url.starts_with("https://") {
            return Err(MuninnError::config(format!(
                "outputs.influxdb.url '{}' must be an absolute URL starting with http:// or https://",
                without_userinfo(&o.influxdb.url)
            )));
        }

        // Read it now rather than at first write. A missing token discovered ten
        // minutes in looks like an InfluxDB outage; discovered here it names the
        // path. The value is dropped immediately — this is a readability check,
        // plus the length rule and the permission warning.
        secret::validate_file(
            &o.influxdb.token_file,
            "outputs.influxdb.token_file",
            warnings,
        )?;

        validate_tls(&o.influxdb.tls, "outputs.influxdb.tls", warnings)?;

        let shown = without_userinfo(&o.influxdb.url);
        if shown != o.influxdb.url {
            warnings.push(format!(
                "outputs.influxdb.url '{shown}' carries a user name or password. A URL is not \
                 treated as a secret: it is shown by `render-config` and may be logged. Remove \
                 it and use outputs.influxdb.token_file"
            ));
        }

        if o.influxdb.url.starts_with("http://") {
            warnings.push(format!(
                "outputs.influxdb.url '{shown}' is plaintext HTTP — the API token is sent with \
                 every write and is readable by anyone on the path"
            ));
        }
    }

    if o.prometheus.enabled {
        parse_listen(&o.prometheus.listen, "outputs.prometheus.listen")?;
        require_positive(
            o.prometheus.expiration_interval,
            "outputs.prometheus.expiration_interval",
        )?;

        if !o.prometheus.path.starts_with('/') {
            return Err(MuninnError::config(format!(
                "outputs.prometheus.path '{}' must start with '/'",
                o.prometheus.path
            )));
        }

        // Shorter than the collection interval and Prometheus sees gaps between
        // scrapes for metrics that are being collected perfectly well.
        if o.prometheus.expiration_interval < cfg.agent.interval {
            warnings.push(format!(
                "outputs.prometheus.expiration_interval ({}) is shorter than agent.interval ({}) — \
                 metrics will expire before they are refreshed and scrapes will show gaps",
                o.prometheus.expiration_interval, cfg.agent.interval
            ));
        }

        // Half a credential is not a credential: whichever half is missing, the
        // result is an endpoint that does not authenticate.
        let auth = &o.prometheus.basic_auth;
        match (&auth.username, &auth.password_file) {
            (Some(u), Some(p)) => {
                if u.is_empty() {
                    return Err(MuninnError::config(
                        "outputs.prometheus.basic_auth.username must not be empty".to_string(),
                    ));
                }
                secret::validate_file(p, "outputs.prometheus.basic_auth.password_file", warnings)?;
            }
            (Some(_), None) => {
                return Err(MuninnError::config(
                    "outputs.prometheus.basic_auth.username is set but password_file is not — \
                     set both, or neither to disable authentication"
                        .to_string(),
                ));
            }
            (None, Some(_)) => {
                return Err(MuninnError::config(
                    "outputs.prometheus.basic_auth.password_file is set but username is not — \
                     set both, or neither to disable authentication"
                        .to_string(),
                ));
            }
            (None, None) => {}
        }

        validate_server_tls(&o.prometheus.tls, "outputs.prometheus.tls", warnings)?;

        // The asymmetry this closes: `outputs.influxdb` warns when its URL is
        // plaintext HTTP, because the token goes out with every write. The
        // Prometheus listener is the *other* place muninn handles a credential,
        // and it had no such warning — while being the only one muninn sends
        // rather than receives, on a port meant to be published. An operator
        // following the advice to "set basic auth" was being told to put a
        // password on the wire in the clear on every scrape.
        if auth.username.is_some() && !o.prometheus.tls.enabled() {
            warnings.push(
                "outputs.prometheus.basic_auth is set but outputs.prometheus.tls is not — the \
                 password is sent in cleartext on every scrape, and anyone on the path can read \
                 it. Set outputs.prometheus.tls.cert_file and key_file, or keep the endpoint on \
                 a trusted network and accept that the credential is not protected"
                    .to_string(),
            );
        }
    }

    Ok(())
}

/// The listener's own TLS, which is not the client-side kind [`validate_tls`]
/// checks. See `ServerTlsConfig` for why they are separate types.
fn validate_server_tls(
    tls: &ServerTlsConfig,
    prefix: &str,
    warnings: &mut Vec<String>,
) -> Result<()> {
    // A certificate without its key cannot be served, and a key without its
    // certificate is meaningless. Either way the listener would silently stay
    // plaintext, which is the failure worth refusing: an operator who
    // configured TLS would believe they had it.
    match (&tls.cert_file, &tls.key_file) {
        (Some(_), None) => {
            return Err(MuninnError::config(format!(
                "{prefix}.cert_file is set but key_file is not — a listener needs both, and \
                 with only one it would serve plaintext"
            )));
        }
        (None, Some(_)) => {
            return Err(MuninnError::config(format!(
                "{prefix}.key_file is set but cert_file is not — a listener needs both, and \
                 with only one it would serve plaintext"
            )));
        }
        _ => {}
    }

    // Mutual TLS is a rule about who may connect *over* TLS. Without a server
    // certificate there is no TLS to be mutual about, and Telegraf would ignore
    // the setting — leaving an operator who asked for client authentication
    // with an endpoint that authenticates nobody.
    if tls.client_ca_file.is_some() && !tls.enabled() {
        return Err(MuninnError::config(format!(
            "{prefix}.client_ca_file is set but cert_file and key_file are not — mutual TLS \
             needs the listener to serve TLS first"
        )));
    }

    for (path, key) in [
        (&tls.cert_file, "cert_file"),
        (&tls.key_file, "key_file"),
        (&tls.client_ca_file, "client_ca_file"),
    ] {
        if let Some(p) = path {
            if p.is_empty() {
                return Err(MuninnError::config(format!(
                    "{prefix}.{key} must not be empty (omit it instead)"
                )));
            }
            if !std::path::Path::new(p).exists() {
                return Err(MuninnError::runtime(format!(
                    "{prefix}.{key} '{p}' does not exist"
                )));
            }
            // A private key is a secret like a token: unreadable or empty stops
            // the start here, and a mode too open is reported.
            if key == "key_file" {
                secret::validate_key_file(p, &format!("{prefix}.{key}"), warnings)?;
            }
        }
    }

    Ok(())
}

/// The URL with `user:password@` masked, for a message.
fn without_userinfo(url: &str) -> String {
    let start = url.find("://").map_or(0, |i| i + 3);
    let (scheme, rest) = url.split_at(start);
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let (authority, path) = rest.split_at(end);
    match authority.rsplit_once('@') {
        Some((_, host)) => format!("{scheme}{}@{host}{path}", secret::MASK),
        None => url.to_string(),
    }
}

fn validate_tls(tls: &TlsConfig, prefix: &str, warnings: &mut Vec<String>) -> Result<()> {
    // A client certificate without its key cannot be used, and a key without its
    // certificate is meaningless. Either way TLS would silently fall back to
    // server-only authentication.
    match (&tls.cert_file, &tls.key_file) {
        (Some(_), None) => {
            return Err(MuninnError::config(format!(
                "{prefix}.cert_file is set but key_file is not — mutual TLS needs both"
            )));
        }
        (None, Some(_)) => {
            return Err(MuninnError::config(format!(
                "{prefix}.key_file is set but cert_file is not — mutual TLS needs both"
            )));
        }
        _ => {}
    }

    for (path, key) in [
        (&tls.ca_file, "ca_file"),
        (&tls.cert_file, "cert_file"),
        (&tls.key_file, "key_file"),
    ] {
        if let Some(p) = path {
            if p.is_empty() {
                return Err(MuninnError::config(format!(
                    "{prefix}.{key} must not be empty (omit it to use the system trust store)"
                )));
            }
            if !std::path::Path::new(p).exists() {
                return Err(MuninnError::runtime(format!(
                    "{prefix}.{key} '{p}' does not exist"
                )));
            }
            // A private key is a secret like a token: unreadable or empty stops
            // the start here, and a mode too open is reported.
            if key == "key_file" {
                secret::validate_key_file(p, &format!("{prefix}.{key}"), warnings)?;
            }
        }
    }

    if tls.insecure_skip_verify {
        warnings.push(format!(
            "{prefix}.insecure_skip_verify is true — certificate verification is DISABLED. \
             Anyone able to intercept this connection can read your metrics and inject \
             fabricated ones. Fix the certificate or set {prefix}.ca_file instead"
        ));
    }

    Ok(())
}

// ---------------------------------------------------------------------------
// Listeners
// ---------------------------------------------------------------------------

fn validate_listeners(cfg: &ConfigV1) -> Result<()> {
    let health = parse_listen(&cfg.health.listen, "health.listen")?;

    if cfg.outputs.prometheus.enabled {
        let prom = parse_listen(&cfg.outputs.prometheus.listen, "outputs.prometheus.listen")?;
        if addresses_collide(&health, &prom) {
            return Err(MuninnError::config(format!(
                "health.listen ({}) and outputs.prometheus.listen ({}) cannot both bind — \
                 they share port {}. Give one of them a different port",
                cfg.health.listen,
                cfg.outputs.prometheus.listen,
                health.port()
            )));
        }
    }

    Ok(())
}

/// Whether two listeners would fight over the same socket.
///
/// Equality is not enough. `0.0.0.0:8080` and `127.0.0.1:8080` are different
/// strings, and the second bind still fails — a wildcard address already covers
/// every specific one. Comparing only for equality is the bug this function
/// exists to avoid; huginn.io's check has it, and the symptom is a listener that
/// silently never starts while readiness still reports true.
fn addresses_collide(a: &SocketAddr, b: &SocketAddr) -> bool {
    // Port 0 means "any free port", and the OS hands out a different one to each
    // listener. Two zeroes are the one case where identical addresses do *not*
    // collide — treating them as a conflict would reject a configuration that
    // works, which is worse than the check not existing.
    if a.port() == 0 || b.port() == 0 {
        return false;
    }
    if a.port() != b.port() {
        return false;
    }
    a.ip() == b.ip() || a.ip().is_unspecified() || b.ip().is_unspecified()
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn parse_listen(value: &str, key: &str) -> Result<SocketAddr> {
    value.parse::<SocketAddr>().map_err(|_| {
        MuninnError::config(format!(
            "{key} '{value}' must be an address and port, e.g. '0.0.0.0:8080' or '[::]:8080'. \
             In a container use 0.0.0.0 — a published port never reaches the container's loopback"
        ))
    })
}

/// Whether `value` is an absolute path.
///
/// Accepts both a POSIX absolute path and whatever the host platform considers
/// absolute, and it has to accept both. muninn's artefact is a Linux container,
/// so a configuration naming `/run/muninn/telegraf.conf` must validate wherever
/// it is checked — `muninn validate` on a Windows laptop against a production
/// file is a case worth supporting. Meanwhile the tests, which run on the
/// developer's machine, need real host paths to work.
///
/// `Path::is_absolute` alone would reject the first; `starts_with('/')` alone
/// rejects the second.
fn is_absolute_path(value: &str) -> bool {
    value.starts_with('/') || std::path::Path::new(value).is_absolute()
}

fn require_non_empty(value: &str, key: &str) -> Result<()> {
    if value.trim().is_empty() {
        return Err(MuninnError::config(format!("{key} must not be empty")));
    }
    Ok(())
}

fn require_positive(d: crate::duration::ConfigDuration, key: &str) -> Result<()> {
    if d.is_zero() {
        return Err(MuninnError::config(format!(
            "{key} must be greater than zero"
        )));
    }
    Ok(())
}

/// An empty or whitespace-only glob matches nothing and is always a mistake —
/// usually a stray `- ` left behind while editing a list.
fn reject_blank_patterns(patterns: &[String], key: &str) -> Result<()> {
    if let Some(index) = patterns.iter().position(|p| p.trim().is_empty()) {
        return Err(MuninnError::config(format!(
            "{key}[{index}] is empty — remove the entry, or give it a pattern"
        )));
    }
    Ok(())
}

fn warn_on_include_and_exclude(
    include: &[String],
    exclude: &[String],
    module: &str,
    noun: &str,
    warnings: &mut Vec<String>,
) {
    if !include.is_empty() && !exclude.is_empty() {
        warnings.push(format!(
            "{module} sets both include_{noun} and exclude_{noun} — the include list is already \
             an allow-list, so the exclusions only apply within it"
        ));
    }
}
