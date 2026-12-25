//! OpenShell tier on the rootless Podman compute driver (NVIDIA OpenShell 0.1.4). Preferred tier on
//! hosts without usable KVM (this box is itself a VM; the MicroVM driver crashed it). No VM driver,
//! no libkrun, no root: Podman 5.x rootless (pasta networking, cgroups v2) behind a loopback mTLS gateway.
//!
//! Isolation: per sandbox, OpenShell runs a workload container (network=none, Landlock filesystem
//! policy, non-root uid 1000) plus a supervisor container that is the only egress path and enforces
//! the default-deny network policy in sandbox/policy-podman.yaml (model providers for Bun/omp, npm
//! registry for Node/npx). The host auth-broker is reached through BrokerRelay (sandbox-local
//! loopback over the exec channel) because OpenShell never authorizes loopback destinations.
//!
//! The tier brings up what is missing and tears down only what it started: the Podman API socket
//! (`podman system service`), the gateway (`openshell-gateway --compute-driver podman`), the
//! workload image (built from sandbox/image/Containerfile if absent), then one sandbox per `up`.
//! Port of src/core/providers/openshell-podman.ts.
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::json;

use crate::config::{
    self, openshell_gateway_bin, openshell_gateway_port, openshell_mount_gateway_port,
    openshell_tls, podman_bin, podman_image, root, sandbox_agent_bin, state,
};
use crate::paths::{pin_dir, pin_still_named, pinned_path, PinnedDir};
pub use crate::util::proc_start_ticks;
use crate::util::{
    exec_capture, launched_wait, pid_alive, rid, wait_http, ExecOpts, OwnedPid, SpawnCfg, StdioProc,
};

use super::broker_relay::{BrokerRelay, SANDBOX_RELAY_JS};
use super::openshell::{os_env, parse_host_port, set_env};
use super::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr, TierUnavailable};

fn os_env_for(port: Option<u16>) -> Vec<(String, String)> {
    let mut v = os_env();
    if let Some(p) = port {
        set_env(
            &mut v,
            "OPENSHELL_GATEWAY_ENDPOINT",
            &format!("https://127.0.0.1:{p}"),
        );
    }
    v
}

/// Podman driver config that bind-mounts a validated host worktree read-write at /sandbox/work.
pub fn mount_driver_config(host_path: &str, target: &str) -> serde_json::Value {
    json!({"podman": {"mounts": [{"type": "bind", "source": host_path, "target": target, "read_only": false}]}})
}

/// The checked-in sandbox/policy-podman.yaml with exactly the run-as values substituted — single source of
/// truth, so filesystem_policy, landlock and the default-deny network_policies stay byte-identical.
pub fn podman_policy_yaml(run_as_user: &str, run_as_group: &str) -> Result<String, String> {
    // This file IS the sandbox's default-deny policy: an unreadable/empty policy must fail
    // loud, never silently write a policy-less config (unwrap_or_default did exactly that).
    // (Review F-30.)
    let path = root().join("sandbox").join("policy-podman.yaml");
    let text = std::fs::read_to_string(&path).map_err(|e| format!("podman_policy_yaml: cannot read {}: {e} — refusing to write a policy-less sandbox config", path.display()))?;
    if text.trim().is_empty() {
        return Err(format!(
            "podman_policy_yaml: {} is empty — refusing to write a policy-less sandbox config",
            path.display()
        ));
    }
    let re_u = regex::Regex::new(r"(?m)^(\s*run_as_user:).*").unwrap();
    let re_g = regex::Regex::new(r"(?m)^(\s*run_as_group:).*").unwrap();
    let text = re_u
        .replace(&text, format!("${{1}} \"{run_as_user}\""))
        .into_owned();
    Ok(re_g
        .replace(&text, format!("${{1}} \"{run_as_group}\""))
        .into_owned())
}

/// Gateway TOML. The mount variant adds exactly the settings bind mounts need; the default gateway keeps them off.
pub fn gateway_toml(sock: &str, port: u16, mount: bool) -> String {
    let tls = openshell_tls();
    let mut lines = vec![
        "[openshell]".to_string(),
        "version = 2".into(),
        "".into(),
        "[openshell.gateway]".into(),
        "compute_driver = \"podman\"".into(),
        "disable_tls = false".into(),
        format!("guest_tls_ca = \"{}/ca.crt\"", tls.display()),
        "".into(),
        "[openshell.drivers.podman]".into(),
        format!("socket_path = \"{sock}\""),
        "network_name = \"openshell\"".into(),
        format!("default_image = \"{}\"", podman_image()),
        "image_pull_policy = \"if_not_present\"".into(),
        format!("grpc_endpoint = \"https://127.0.0.1:{port}\""),
        "stop_timeout_secs = 10".into(),
    ];
    if mount {
        lines.extend([
            "allow_driver_config = true".to_string(),
            "enable_bind_mounts = true".into(),
            "userns = \"keep-id\"".into(),
            "".into(),
            "[openshell.drivers.podman.resource_admission]".into(),
            "enabled = false".into(),
        ]);
    }
    lines.extend([
        "".into(),
        "[openshell.gateway.gateway_jwt]".into(),
        format!("signing_key_path = \"{}/jwt/signing.pem\"", tls.display()),
        format!("public_key_path = \"{}/jwt/public.pem\"", tls.display()),
        format!("kid_path = \"{}/jwt/kid\"", tls.display()),
        format!(
            "gateway_id = \"omp-sandbox-podman{}\"",
            if mount { "-mnt" } else { "" }
        ),
        "".into(),
    ]);
    lines.join("\n")
}

/// The CLI reads mTLS client material for an endpoint from <config>/openshell/gateways/https___127.0.0.1_<port>/mtls.
/// Point that at the active gateway's mtls dir (same loopback PKI) with a symlink; key bytes are never copied or read.
pub fn ensure_endpoint_registration(port: u16) -> Result<(), TierErr> {
    let base = std::env::var("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| config::home().join(".config"))
        .join("openshell");
    let dir = base
        .join("gateways")
        .join(format!("https___127.0.0.1_{port}"));
    if dir.join("mtls").exists() {
        return Ok(());
    }
    let active = std::fs::read_to_string(base.join("active_gateway"))
        .map(|s| s.trim().to_string())
        .unwrap_or_default();
    if active.is_empty()
        || active.contains('/')
        || !base.join("gateways").join(&active).join("mtls").exists()
    {
        return Err(Box::new(TierUnavailable::new(
            "openshell-podman",
            "no active OpenShell gateway registration to borrow loopback mTLS from",
        )));
    }
    std::fs::create_dir_all(&dir)?;
    set_mode_700(&dir);
    let target = format!("../{active}/mtls");
    match std::os::unix::fs::symlink(&target, dir.join("mtls")) {
        Ok(()) => Ok(()),
        Err(e) => {
            // Another wrapper starting its first mounted job may have created the same link first: accept it when it matches.
            if e.kind() == std::io::ErrorKind::AlreadyExists
                && same_link(&dir.join("mtls"), &target)
            {
                Ok(())
            } else {
                Err(Box::new(e))
            }
        }
    }
}

fn same_link(path: &Path, target: &str) -> bool {
    std::fs::read_link(path)
        .map(|t| t.to_string_lossy() == target)
        .unwrap_or(false)
}

fn set_mode_700(p: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(p, std::fs::Permissions::from_mode(0o700));
}

fn pm(args: &[String], timeout_ms: Option<u64>) -> crate::util::ExecResult {
    exec_capture(
        &podman_bin(),
        args,
        ExecOpts {
            env: Some(std::env::vars().collect()),
            env_full: true,
            timeout_ms,
            ..Default::default()
        },
    )
}

pub fn gw_state() -> PathBuf {
    state().join("openshell-podman")
}
pub fn leases_dir() -> PathBuf {
    gw_state().join("leases")
}
pub fn services_file() -> PathBuf {
    gw_state().join("services.json")
}

/// Tier ids, other than `self`, whose wrapper process is still alive and holds a lease on the shared services.
pub fn other_leases(self_id: &str, dir: &Path) -> Vec<String> {
    let names = match std::fs::read_dir(dir) {
        Ok(rd) => rd
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect::<Vec<_>>(),
        Err(_) => return Vec::new(),
    };
    names
        .into_iter()
        .filter(|n| {
            if n == self_id {
                return false;
            }
            match std::fs::read_to_string(dir.join(n)) {
                Ok(s) => s
                    .trim()
                    .parse::<u32>()
                    .map(|pid| pid_alive(Some(pid)))
                    .unwrap_or(false),
                Err(_) => false,
            }
        })
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ServiceRec {
    pub pid: u32,
    pub start_ticks: u64,
}

#[derive(Debug, Clone, Default)]
pub struct SharedServices {
    pub gateway: Option<ServiceRec>,
    pub podman_service: Option<ServiceRec>,
}

/// A recorded service is still the process we started only if its pid is alive with the same start time (no pid reuse).
pub fn same_service(r: Option<ServiceRec>, proc_dir: &str) -> bool {
    match r {
        Some(r) => r.pid > 0 && proc_start_ticks(r.pid, proc_dir) == Some(r.start_ticks),
        None => false,
    }
}

pub fn read_services(file: &Path) -> SharedServices {
    let text = match std::fs::read_to_string(file) {
        Ok(t) => t,
        Err(_) => return SharedServices::default(),
    };
    let v: serde_json::Value = serde_json::from_str(&text).unwrap_or(serde_json::Value::Null);
    let get = |k: &str| -> Option<ServiceRec> {
        let o = v.get(k)?;
        Some(ServiceRec {
            pid: o.get("pid")?.as_u64()? as u32,
            start_ticks: o.get("startTicks")?.as_u64()?,
        })
    };
    SharedServices {
        gateway: get("gateway"),
        podman_service: get("podmanService"),
    }
}

/// Whether a lock record (`pid startTicks nonce`) still names a running holder. The kernel start time guards against
/// pid reuse. A record with no start time falls back to the pid alone; one with no pid at all is only trusted while fresh.
pub fn lock_holder_alive(rec: &str, age_ms: u64, proc_dir: &str) -> bool {
    let parts: Vec<&str> = rec.split_whitespace().collect();
    let pid: Option<u32> = parts.first().and_then(|s| s.parse().ok());
    let ticks: Option<u64> = parts.get(1).and_then(|s| s.parse().ok());
    match pid {
        Some(p) if p > 0 => match ticks {
            Some(t) if t > 0 => proc_start_ticks(p, proc_dir) == Some(t),
            _ => pid_alive(Some(p)),
        },
        _ => age_ms <= 2000,
    }
}

fn gen_name(n: u64) -> String {
    format!("{n:016}")
}

fn top_generation(dir: &Path) -> u64 {
    let mut top = 0u64;
    if let Ok(rd) = std::fs::read_dir(dir) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if name.len() == 16 && name.chars().all(|c| c.is_ascii_digit()) {
                top = top.max(name.parse().unwrap_or(0));
            }
        }
    }
    top
}

/// Lock directory used by `with_services_lock` for `file`.
pub fn services_lock_dir(file: &Path) -> PathBuf {
    PathBuf::from(format!("{}.lock.d", file.to_string_lossy()))
}

/// The token of whoever holds the services lock for `file` right now, or null when it is free.
pub fn services_lock_holder(file: &Path, proc_dir: &str) -> Option<String> {
    let dir = services_lock_dir(file);
    let top = top_generation(&dir);
    if top == 0 || dir.join(format!("{}.done", gen_name(top))).exists() {
        return None;
    }
    let path = dir.join(gen_name(top));
    let rec = std::fs::read_to_string(&path).ok()?;
    let age = std::fs::metadata(&path)
        .and_then(|m| m.modified())
        .map(|t| t.elapsed().map(|d| d.as_millis() as u64).unwrap_or(0))
        .unwrap_or(0);
    if lock_holder_alive(&rec, age, proc_dir) {
        Some(rec)
    } else {
        None
    }
}

/// Run `fn` holding an exclusive cross-process lock on `file`. Generation-sequence lock: each holder creates the
/// next generation file (published complete via hard link, which fails if it already exists); generation n+1 may be
/// created only once generation n is released or abandoned. See openshell-podman.ts for the full protocol.
pub fn with_services_lock<T>(
    file: &Path,
    fn_: &dyn Fn() -> T,
    timeout_ms: u64,
) -> Result<T, String> {
    let dir = services_lock_dir(file);
    std::fs::create_dir_all(&dir).map_err(|e| format!("{e}"))?;
    set_mode_700(&dir);
    let nonce = config::random_hex(6);
    let token = format!(
        "{} {} {}",
        std::process::id(),
        proc_start_ticks(std::process::id(), "/proc").unwrap_or(0),
        nonce
    );
    let tmp = dir.join(format!("{}.{}.tmp", std::process::id(), nonce));
    std::fs::write(&tmp, &token).map_err(|e| format!("{e}"))?;
    let mut mine = 0u64;
    let result = (|| {
        let until = std::time::Instant::now() + Duration::from_millis(timeout_ms);
        loop {
            let top = top_generation(&dir);
            if top > 0 && !dir.join(format!("{}.done", gen_name(top))).exists() {
                let path = dir.join(gen_name(top));
                let (seen, age_ms) = match std::fs::read_to_string(&path) {
                    Ok(s) => {
                        let age = std::fs::metadata(&path)
                            .and_then(|m| m.modified())
                            .map(|t| t.elapsed().map(|d| d.as_millis() as u64).unwrap_or(0))
                            .unwrap_or(0);
                        (s, age)
                    }
                    Err(_) => continue, // pruned by a newer holder meanwhile
                };
                if lock_holder_alive(&seen, age_ms, "/proc") {
                    if std::time::Instant::now() > until {
                        return Err(format!(
                            "timed out waiting for {} (held by pid {})",
                            dir.display(),
                            seen.split_whitespace().next().unwrap_or("?")
                        ));
                    }
                    std::thread::sleep(Duration::from_millis(25));
                    continue;
                }
            }
            let next = top + 1;
            match std::fs::hard_link(&tmp, dir.join(gen_name(next))) {
                Ok(()) => {}
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(format!("{e}")),
            }
            if top_generation(&dir) == next {
                mine = next;
                break;
            }
            let _ = std::fs::write(dir.join(format!("{}.done", gen_name(next))), "");
            // stale re-creation below the top: give it up
        }
        Ok(())
    })();
    let _ = std::fs::remove_file(&tmp);
    result?;
    if let Ok(rd) = std::fs::read_dir(&dir) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            let gen: Option<u64> = name
                .trim_end_matches(".done")
                .parse()
                .ok()
                .filter(|_| name.len() == 16 || name.len() == 21);
            if let Some(g) = gen {
                if g < mine {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
    }
    let out = fn_();
    let _ = std::fs::write(dir.join(format!("{}.done", gen_name(mine))), "");
    Ok(out)
}

/// Publish the record atomically (temp file + rename), so a reader never sees a partial write.
fn write_services(rec: &SharedServices, file: &Path) {
    if rec.gateway.is_none() && rec.podman_service.is_none() {
        let _ = std::fs::remove_file(file);
        return;
    }
    let mut obj = serde_json::Map::new();
    if let Some(g) = rec.gateway {
        obj.insert(
            "gateway".into(),
            json!({"pid": g.pid, "startTicks": g.start_ticks}),
        );
    }
    if let Some(p) = rec.podman_service {
        obj.insert(
            "podmanService".into(),
            json!({"pid": p.pid, "startTicks": p.start_ticks}),
        );
    }
    let tmp = PathBuf::from(format!(
        "{}.{}.tmp",
        file.to_string_lossy(),
        std::process::id()
    ));
    let _ = std::fs::write(&tmp, serde_json::Value::Object(obj).to_string());
    let _ = std::fs::rename(&tmp, file);
}

pub fn record_service(which: &str, pid: Option<u32>, file: &Path) {
    let pid = match pid {
        Some(p) => p,
        None => return,
    };
    let start_ticks = match proc_start_ticks(pid, "/proc") {
        Some(t) => t,
        None => return,
    };
    let _ = with_services_lock(
        file,
        &|| {
            let mut rec = read_services(file);
            match which {
                "gateway" => rec.gateway = Some(ServiceRec { pid, start_ticks }),
                _ => rec.podman_service = Some(ServiceRec { pid, start_ticks }),
            }
            write_services(&rec, file);
        },
        10_000,
    );
}

fn stop_pid(pid: u32, grace_ms: u64) {
    unsafe {
        if libc::kill(pid as i32, libc::SIGTERM) != 0 {
            return;
        }
    }
    let mut waited = 0;
    while waited < grace_ms && pid_alive(Some(pid)) {
        std::thread::sleep(Duration::from_millis(200));
        waited += 200;
    }
    if pid_alive(Some(pid)) {
        unsafe {
            libc::kill(pid as i32, libc::SIGKILL);
        }
    }
    for _ in 0..25 {
        if !pid_alive(Some(pid)) {
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
}

/// Stop the shared services recorded in `file` and clear the record. Called only by the tier that released
/// the last lease. Returns the services still alive afterwards.
pub fn stop_shared_services(file: &Path, proc_dir: &str, only: &[&str]) -> Vec<String> {
    let rec = read_services(file);
    let mut left = Vec::new();
    for (key, what, r) in [
        ("gateway", "gateway", rec.gateway),
        ("podmanService", "podman service", rec.podman_service),
    ] {
        if !only.contains(&key) || !same_service(r, proc_dir) {
            continue;
        }
        let r = r.unwrap();
        stop_pid(r.pid, 10_000);
        if same_service(Some(r), proc_dir) {
            left.push(format!("{what} pid {}", r.pid));
        }
    }
    let _ = with_services_lock(
        file,
        &|| {
            let mut now = read_services(file);
            for k in only {
                let (r, n) = match *k {
                    "gateway" => (rec.gateway, now.gateway),
                    _ => (rec.podman_service, now.podman_service),
                };
                if let (Some(r), Some(n)) = (r, n) {
                    if n.pid == r.pid
                        && n.start_ticks == r.start_ticks
                        && !same_service(Some(n), proc_dir)
                    {
                        match *k {
                            "gateway" => now.gateway = None,
                            _ => now.podman_service = None,
                        }
                    }
                }
            }
            write_services(&now, file);
        },
        10_000,
    );
    left
}

const ENV_FILE: &str = "/sandbox/home/.omp-sandbox.env";
const RELAY_PORT: u16 = 18990;
const AGENT_PORT: u16 = 2468;

fn is_secret_key(k: &str) -> bool {
    regex::Regex::new(r"(?i)TOKEN|KEY|SECRET|PASSWORD")
        .unwrap()
        .is_match(k)
}

fn sleep(ms: u64) {
    std::thread::sleep(Duration::from_millis(ms));
}

/// Sandbox-side script that kills the `setsid` session recorded for `tag` and exits 0 only once no member of
/// that session is left (or it never started). Exit 1 means processes survived the kill.
pub fn kill_session_script(tag: &str) -> String {
    let f = format!("/tmp/.ompsbx-{tag}.sid");
    format!(
        "[ -f {f} ] || exit 0; sid=$(cat {f}); [ -n \"$sid\" ] || {{ echo \"empty session file\" >&2; exit 1; }}; for i in $(seq 1 50); do pkill -KILL -s \"$sid\"; pgrep -s \"$sid\" >/dev/null; [ $? -eq 1 ] && {{ rm -f {f}; exit 0; }}; sleep 0.1; done; echo \"session $sid still has processes\" >&2; exit 1"
    )
}

/// Sandbox names in `openshell sandbox list` output, other than `self`.
pub fn listed_sandboxes(stdout: &str, self_id: &str) -> Vec<String> {
    stdout
        .lines()
        .map(|x| x.split_whitespace().next().unwrap_or("").to_string())
        .filter(|n| {
            !n.is_empty()
                && n != self_id
                && !regex::Regex::new(r"(?i)^(NAME|No)$").unwrap().is_match(n)
        })
        .collect()
}

/// Users of one gateway, as seen when deciding whether the shared Podman service may stop.
pub fn gateway_sandbox_users(
    list_code: Option<i32>,
    list_stdout: &str,
    self_id: &str,
    listening: bool,
    port: u16,
) -> Vec<String> {
    if list_code == Some(0) {
        return listed_sandboxes(list_stdout, self_id);
    }
    if listening {
        vec![format!(
            "<unknown: sandbox list failed on gateway port {port}>"
        )]
    } else {
        Vec::new()
    }
}

fn listening(port: u16, timeout_ms: u64) -> bool {
    match TcpStream::connect_timeout(
        &std::net::SocketAddr::from(([127, 0, 0, 1], port)),
        Duration::from_millis(timeout_ms),
    ) {
        Ok(s) => {
            drop(s);
            true
        }
        Err(_) => false,
    }
}

fn ping(socket_path: &str) -> bool {
    let mut s = match UnixStream::connect(socket_path) {
        Ok(s) => s,
        Err(_) => return false,
    };
    let _ = s.set_read_timeout(Some(Duration::from_secs(3)));
    let _ = s.set_write_timeout(Some(Duration::from_secs(3)));
    if s.write_all(
        b"GET /v5.0.0/libpod/_ping HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n",
    )
    .is_err()
    {
        return false;
    }
    let mut buf = String::new();
    if s.read_to_string(&mut buf).is_err() {
        return false;
    }
    buf.split_whitespace().nth(1) == Some("200")
}

fn stop_proc(p: &Option<StdioProc>, grace_ms: u64) {
    if let Some(p) = p {
        if p.exited() {
            return;
        }
        p.kill(false);
        if !p.wait_exit(Some(Duration::from_millis(grace_ms))) {
            p.kill(true);
            p.wait_exit(Some(Duration::from_secs(2)));
        }
    }
}

pub fn podman_rootless() -> Result<(String, String), String> {
    // Returns (socket, version) or Err(detail).
    if !Path::new(&podman_bin()).exists() {
        return Err(format!("podman not installed at {}", podman_bin()));
    }
    let r = pm(&["info".into(), "--format".into(), "{{.Host.Security.Rootless}}|{{.Host.CgroupsVersion}}|{{.Host.RemoteSocket.Path}}|{{.Version.Version}}|{{.Host.Pasta.Executable}}".into()], Some(60_000));
    let parts: Vec<&str> = r.stdout.trim().split('|').collect();
    let (rootless, cg, sock, ver) = (
        parts.first().copied().unwrap_or(""),
        parts.get(1).copied().unwrap_or(""),
        parts.get(2).copied().unwrap_or(""),
        parts.get(3).copied().unwrap_or(""),
    );
    if r.code != Some(0) {
        return Err(format!(
            "podman info failed: {}",
            crate::gsd::tail(&r.stderr, 300)
        ));
    }
    if rootless != "true" {
        return Err("podman is not rootless (refusing root podman)".into());
    }
    if cg != "v2" {
        return Err(format!("cgroups {cg}, OpenShell podman driver needs v2"));
    }
    if !ver.starts_with("5.") {
        return Err(format!("podman {ver}, OpenShell needs 5.x"));
    }
    Ok((sock.to_string(), ver.to_string()))
}

pub struct OpenShellPodmanTier {
    pub id: String,
    env: Vec<(String, String)>,
    broker_target: Option<(String, u16)>,
    svc: Option<StdioProc>,
    gw: Option<StdioProc>,
    relay: Option<BrokerRelay>,
    fwd: Option<StdioProc>,
    agent_url: String,
    agent_token: String,
    children: Mutex<Vec<OwnedPid>>,
    created: AtomicBool,
    pub info: Mutex<serde_json::Map<String, serde_json::Value>>,
    pub workspace_host_path: Option<String>,
    port: u16,
    gw_leases: PathBuf,
    os_env_v: Vec<(String, String)>,
    gw_state_v: PathBuf,
    services_file_v: PathBuf,
    pin: Option<PinnedDir>,
    settles: Arc<Mutex<HashMap<u32, Arc<(Mutex<Option<Result<(), String>>>, std::sync::Condvar)>>>>,
}

impl OpenShellPodmanTier {
    /// `workspaceHostPath` must already be allowlist-resolved (core.ts allowedDir); it selects the mount gateway.
    pub fn new(workspace_host_path: Option<String>) -> OpenShellPodmanTier {
        let mounted = workspace_host_path.is_some();
        let port = if mounted {
            openshell_mount_gateway_port()
        } else {
            openshell_gateway_port()
        };
        let gw_state_v = if mounted {
            PathBuf::from(format!("{}-mnt", gw_state().to_string_lossy()))
        } else {
            gw_state()
        };
        OpenShellPodmanTier {
            id: rid("osp"),
            env: Vec::new(),
            broker_target: None,
            svc: None,
            gw: None,
            relay: None,
            fwd: None,
            agent_url: String::new(),
            agent_token: config::random_hex(18),
            children: Mutex::new(Vec::new()),
            created: AtomicBool::new(false),
            info: Mutex::new(serde_json::Map::new()),
            workspace_host_path,
            port,
            gw_leases: gw_state_v.join("gateway-leases"),
            os_env_v: os_env_for(if mounted { Some(port) } else { None }),
            services_file_v: gw_state_v.join("services.json"),
            gw_state_v,
            pin: None,
            settles: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    fn note(&self, key: &str, value: serde_json::Value) {
        self.info.lock().unwrap().insert(key.into(), value);
    }

    fn os(
        &self,
        args: &[String],
        timeout_ms: Option<u64>,
        input: Option<Vec<u8>>,
    ) -> crate::util::ExecResult {
        exec_capture(
            &config::openshell_bin(),
            args,
            ExecOpts {
                env: Some(self.os_env_v.clone()),
                env_full: true,
                timeout_ms,
                input,
                ..Default::default()
            },
        )
    }

    fn ensure_socket(&mut self, sock: &str) -> Result<(), TierErr> {
        if ping(sock) {
            self.note(
                "podmanSocket",
                json!({"path": sock, "startedByTier": false}),
            );
            return Ok(());
        }
        if let Some(parent) = Path::new(sock).parent() {
            std::fs::create_dir_all(parent)?;
            set_mode_700(parent);
        }
        std::fs::create_dir_all(gw_state())?;
        let log_path = gw_state().join("podman-service.log");
        let log = std::fs::OpenOptions::new()
            .append(true)
            .create(true)
            .open(&log_path)?;
        let svc = StdioProc::spawn_with_stdout_file(
            &podman_bin(),
            &[
                "system".into(),
                "service".into(),
                "--time=0".into(),
                format!("unix://{sock}"),
            ],
            log,
        )?;
        let pid = svc.pid;
        record_service("podmanService", pid, &services_file());
        let sock2 = sock.to_string();
        launched_wait(
            &svc,
            "podman system service",
            Arc::new(move || {
                for _ in 0..60 {
                    if ping(&sock2) {
                        return Ok(());
                    }
                    sleep(500);
                }
                Err("podman API socket did not answer".into())
            }),
            Duration::from_secs(35),
        )
        .map_err(|e| -> TierErr {
            if e.contains("did not answer") {
                Box::new(TierUnavailable::new(
                    "openshell-podman",
                    format!("podman API socket did not answer at {sock}"),
                ))
            } else {
                e.into()
            }
        })?;
        self.note(
            "podmanSocket",
            json!({"path": sock, "startedByTier": true, "pid": pid}),
        );
        self.svc = Some(svc);
        Ok(())
    }

    fn ensure_image(&mut self) -> Result<(), TierErr> {
        if pm(&["image".into(), "exists".into(), podman_image()], None).code == Some(0) {
            self.note("image", json!({"ref": podman_image(), "built": false}));
            return Ok(());
        }
        let src = root().join("sandbox").join("image");
        std::fs::create_dir_all(gw_state())?;
        let ctx = gw_state().join(format!("image-ctx-{}", config::random_hex(4)));
        std::fs::create_dir_all(&ctx)?;
        let b = (|| {
            copy_dir(&src, &ctx)?;
            std::fs::copy(sandbox_agent_bin(), ctx.join("sandbox-agent"))?;
            Ok::<_, std::io::Error>(pm(
                &[
                    "build".into(),
                    "-t".into(),
                    podman_image(),
                    ctx.to_string_lossy().into_owned(),
                ],
                Some(1_800_000),
            ))
        })();
        let _ = std::fs::remove_dir_all(&ctx);
        let b = b?;
        if b.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!("image build failed: {}", crate::gsd::tail(&b.stderr, 500)),
            )));
        }
        self.note("image", json!({"ref": podman_image(), "built": true}));
        Ok(())
    }

    fn ensure_gateway(&mut self, sock: &str) -> Result<(), TierErr> {
        if self.workspace_host_path.is_some() {
            ensure_endpoint_registration(self.port)?;
        }
        let s = self.os(&["status".into()], Some(15_000), None);
        if s.code == Some(0) && s.stdout.contains("Connected") {
            self.note("gateway", json!({"startedByTier": false, "endpoint": format!("https://127.0.0.1:{}", self.port), "mountGateway": self.workspace_host_path.is_some()}));
            return Ok(());
        }
        std::fs::create_dir_all(&self.gw_state_v)?;
        let cfg = self.gw_state_v.join("gateway.toml");
        std::fs::write(
            &cfg,
            gateway_toml(sock, self.port, self.workspace_host_path.is_some()),
        )?;
        let log_path = self.gw_state_v.join("gateway.log");
        let log = std::fs::File::create(&log_path)?;
        let tls = openshell_tls();
        let gw = StdioProc::spawn_with_stdout_file(
            &openshell_gateway_bin().to_string_lossy(),
            &[
                "--config".into(),
                cfg.to_string_lossy().into_owned(),
                "--compute-driver".into(),
                "podman".into(),
                "--tls-cert".into(),
                format!("{}/server/tls.crt", tls.display()),
                "--tls-key".into(),
                format!("{}/server/tls.key", tls.display()),
                "--tls-client-ca".into(),
                format!("{}/ca.crt", tls.display()),
                "--db-url".into(),
                format!(
                    "sqlite:{}?mode=rwc",
                    self.gw_state_v.join("gateway.db").display()
                ),
                "--bind-address".into(),
                "127.0.0.1".into(),
                "--port".into(),
                self.port.to_string(),
                "--health-port".into(),
                "0".into(),
                "--metrics-port".into(),
                "0".into(),
            ],
            log,
        )?;
        let pid = gw.pid;
        record_service("gateway", pid, &self.services_file_v);
        // Gateway readiness: log lines + CLI status.
        let deadline = std::time::Instant::now() + Duration::from_secs(60);
        loop {
            if gw.exited() {
                let log_text = std::fs::read_to_string(&log_path).unwrap_or_default();
                return Err(Box::new(TierUnavailable::new(
                    "openshell-podman",
                    format!("gateway exited: {}", crate::gsd::tail(&log_text, 500)),
                )));
            }
            let l = std::fs::read_to_string(&log_path).unwrap_or_default();
            if l.contains("Using compute driver driver=podman")
                && l.contains("Gateway listener bound")
            {
                let st = self.os(&["status".into()], Some(15_000), None);
                if st.stdout.contains("Connected") {
                    self.note("gateway", json!({"startedByTier": true, "pid": pid, "driver": "podman", "endpoint": format!("https://127.0.0.1:{}", self.port), "mtls": true, "mountGateway": self.workspace_host_path.is_some()}));
                    break;
                }
            }
            if std::time::Instant::now() > deadline {
                return Err(Box::new(TierUnavailable::new(
                    "openshell-podman",
                    "gateway did not become ready with the podman driver",
                )));
            }
            sleep(500);
        }
        self.gw = Some(gw);
        Ok(())
    }

    fn other_sandboxes(&self) -> Vec<String> {
        let l = self.os(&["sandbox".into(), "list".into()], Some(30_000), None);
        if l.code != Some(0) {
            let gw_alive = self.gw.as_ref().map(|g| !g.exited()).unwrap_or(false);
            return if gw_alive
                || same_service(read_services(&self.services_file_v).gateway, "/proc")
            {
                vec!["<unknown: sandbox list failed>".into()]
            } else {
                Vec::new()
            };
        }
        listed_sandboxes(&l.stdout, &self.id)
    }

    fn sandboxes_on_both_gateways(&self) -> Vec<String> {
        let mut users = Vec::new();
        for port in [openshell_gateway_port(), openshell_mount_gateway_port()] {
            let env = os_env_for(if port == openshell_gateway_port() {
                None
            } else {
                Some(port)
            });
            let l = exec_capture(
                &config::openshell_bin(),
                &["sandbox".into(), "list".into()],
                ExecOpts {
                    env: Some(env),
                    env_full: true,
                    timeout_ms: Some(30_000),
                    ..Default::default()
                },
            );
            let lst = if l.code == Some(0) {
                true
            } else {
                listening(port, 2000)
            };
            users.extend(gateway_sandbox_users(
                l.code, &l.stdout, &self.id, lst, port,
            ));
        }
        users
    }

    fn wait_ready(&self) -> Result<(), TierErr> {
        for _ in 0..240 {
            let l = self.os(&["sandbox".into(), "list".into()], Some(30_000), None);
            let row = l
                .stdout
                .lines()
                .find(|x| x.starts_with(&format!("{} ", self.id)));
            if let Some(row) = row {
                if row.split_whitespace().any(|w| w == "Ready") {
                    return Ok(());
                }
                if row.contains("Error") || row.contains("Failed") {
                    return Err(Box::new(TierUnavailable::new(
                        "openshell-podman",
                        format!("sandbox {}: {}", self.id, row.trim()),
                    )));
                }
            }
            sleep(1000);
        }
        Err(Box::new(TierUnavailable::new(
            "openshell-podman",
            format!("sandbox {} not Ready", self.id),
        )))
    }

    pub fn containers(&self) -> Vec<String> {
        let r = pm(
            &[
                "ps".into(),
                "-a".into(),
                "--format".into(),
                "{{.Names}}".into(),
            ],
            Some(30_000),
        );
        let names: Vec<String> = r
            .stdout
            .lines()
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .collect();
        let key = format!("--{}-", self.id);
        let uuids: Vec<String> = names
            .iter()
            .filter(|n| n.contains(&key))
            .map(|n| n[n.find(&key).unwrap() + key.len()..].to_string())
            .collect();
        names
            .iter()
            .filter(|n| n.contains(&key) || uuids.iter().any(|u| n.ends_with(&format!("-{u}"))))
            .cloned()
            .collect()
    }

    /// Base `openshell sandbox exec` argv (no env-file sourcing). No exec timeout: --timeout 0.
    fn raw(&self, argv: &[String], cwd: &str, extra_env: &[(String, String)]) -> Vec<String> {
        let mut a: Vec<String> = vec![
            "sandbox".into(),
            "exec".into(),
            "-n".into(),
            self.id.clone(),
            "--no-tty".into(),
            "--no-login-shell".into(),
            "--timeout".into(),
            "0".into(),
            "--workdir".into(),
            cwd.into(),
        ];
        let mut base: Vec<(String, String)> = vec![
            ("HOME".into(), "/sandbox/home".into()),
            (
                "PATH".into(),
                "/opt/bun/bin:/opt/node/bin:/usr/local/bin:/usr/bin:/bin".into(),
            ),
            ("LANG".into(), "C.UTF-8".into()),
            ("TERM".into(), "dumb".into()),
            ("OMP_SANDBOX".into(), "1".into()),
            ("npm_config_cache".into(), "/sandbox/home/.npm".into()),
            ("npm_config_update_notifier".into(), "false".into()),
        ];
        for (k, v) in extra_env {
            set_env(&mut base, k, v);
        }
        for (k, v) in base {
            if !is_secret_key(&k) {
                a.push("--env".into());
                a.push(format!("{k}={v}"));
            }
        }
        a.push("--".into());
        a.extend(argv.iter().cloned());
        a
    }

    fn exec_args(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
        sid_tag: Option<&str>,
    ) -> Vec<String> {
        let pre = format!("[ -f {ENV_FILE} ] && . {ENV_FILE}; ");
        let extra: Vec<(String, String)> = opts
            .env
            .iter()
            .filter(|(k, _)| !is_secret_key(k))
            .cloned()
            .collect();
        let cmd = match sid_tag {
            Some(tag) => {
                let mut v = vec![
                    "setsid".into(),
                    "-w".into(),
                    "sh".into(),
                    "-c".into(),
                    format!("echo $$ > /tmp/.ompsbx-{tag}.sid; {pre}exec \"$@\""),
                    "sh".into(),
                ];
                v.extend(argv.iter().cloned());
                v
            }
            None => {
                let mut v = vec![
                    "sh".into(),
                    "-c".into(),
                    format!("{pre}exec \"$@\""),
                    "sh".into(),
                ];
                v.extend(argv.iter().cloned());
                v
            }
        };
        self.raw(&cmd, opts.cwd.as_deref().unwrap_or("/sandbox/work"), &extra)
    }

    #[allow(dead_code)]
    fn kill_session(&self, tag: &str) -> crate::util::ExecResult {
        self.os(
            &self.raw(
                &["sh".into(), "-c".into(), kill_session_script(tag)],
                "/sandbox",
                &[],
            ),
            Some(60_000),
            None,
        )
    }

    fn verify_mount(&mut self, pin: &PinnedDir) -> Result<(), TierErr> {
        let r = self.os(
            &self.raw(
                &[
                    "stat".into(),
                    "-c".into(),
                    "%d:%i".into(),
                    "/sandbox/work".into(),
                ],
                "/sandbox",
                &[],
            ),
            Some(60_000),
            None,
        );
        let want = format!("{}:{}", pin.dev, pin.ino);
        if r.code != Some(0) || r.stdout.trim() != want {
            let got = if r.stdout.trim().is_empty() {
                crate::gsd::tail(&r.stderr, 200)
            } else {
                r.stdout.trim().to_string()
            };
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!("mounted workspace is not the checked directory (want {want}, got {got})"),
            )));
        }
        self.note("workspaceVerified", json!({"devIno": want}));
        Ok(())
    }
}

fn copy_dir(src: &Path, dst: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dst)?;
    for e in std::fs::read_dir(src)? {
        let e = e?;
        let to = dst.join(e.file_name());
        if e.file_type()?.is_dir() {
            copy_dir(&e.path(), &to)?;
        } else {
            std::fs::copy(e.path(), &to)?;
        }
    }
    Ok(())
}

impl SandboxTier for OpenShellPodmanTier {
    fn name(&self) -> &'static str {
        "openshell-podman"
    }
    fn id(&self) -> &str {
        &self.id
    }
    fn workdir(&self) -> String {
        "/sandbox/work".into()
    }
    fn sandbox_root(&self) -> String {
        "/sandbox".into()
    }
    fn isolation(&self) -> &str {
        "OpenShell 0.1.4 podman driver: rootless Podman (userns, uid 1000), workload container network=none + Landlock fs policy, supervisor-enforced default-deny egress (sandbox/policy-podman.yaml); shared host kernel"
    }
    fn workspace_host_path(&self) -> Option<&str> {
        self.workspace_host_path.as_deref()
    }
    fn workspace_host_dir(&self) -> Option<String> {
        self.pin.as_ref().and_then(|p| pinned_path(p).ok())
    }

    fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr> {
        if !Path::new(&config::openshell_bin()).exists() || !openshell_gateway_bin().exists() {
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!(
                    "OpenShell binaries missing next to {}",
                    config::openshell_bin()
                ),
            )));
        }
        if let Some(ws) = self.workspace_host_path.clone() {
            match pin_dir(&ws, "workspace_host_path") {
                Ok(p) => self.pin = Some(p),
                Err(e) => {
                    return Err(Box::new(TierUnavailable::new(
                        "openshell-podman",
                        e.0.clone(),
                    )));
                }
            }
        }
        let (sock, version) = podman_rootless()
            .map_err(|d| -> TierErr { Box::new(TierUnavailable::new("openshell-podman", d)) })?;
        let pasta = {
            let r = pm(
                &[
                    "info".into(),
                    "--format".into(),
                    "{{.Host.Pasta.Executable}}".into(),
                ],
                Some(60_000),
            );
            r.stdout.trim().to_string()
        };
        self.note(
            "podman",
            json!({"version": version, "rootless": true, "pasta": pasta}),
        );
        for dir in [leases_dir(), self.gw_leases.clone()] {
            std::fs::create_dir_all(&dir)?;
            set_mode_700(&dir);
            std::fs::write(dir.join(&self.id), std::process::id().to_string())?;
        }
        self.ensure_socket(&sock)?;
        self.ensure_image()?;
        self.ensure_gateway(&sock)?;

        let broker_url = env
            .iter()
            .find(|(k, _)| k == "OMP_AUTH_BROKER_URL")
            .map(|(_, v)| v.clone());
        self.broker_target = broker_url.as_ref().and_then(|u| parse_host_port(u));
        let mut staged = env.to_vec();
        if broker_url.is_some() {
            set_env(
                &mut staged,
                "OMP_AUTH_BROKER_URL",
                &format!("http://127.0.0.1:{RELAY_PORT}"),
            );
        }
        self.env = staged;

        let mount = self.workspace_host_path.as_ref().map(|ws| {
            vec![
                "--driver-config-json".to_string(),
                serde_json::to_string(&mount_driver_config(ws, "/sandbox/work")).unwrap(),
            ]
        });
        let run_as_user = unsafe { libc::getuid() }.to_string();
        let run_as_group = unsafe { libc::getgid() }.to_string();
        let mut policy_path = root().join("sandbox").join("policy-podman.yaml");
        if self.workspace_host_path.is_some() {
            std::fs::create_dir_all(&self.gw_state_v)?;
            policy_path = self.gw_state_v.join("policy-podman.yaml");
            std::fs::write(
                &policy_path,
                podman_policy_yaml(&run_as_user, &run_as_group)
                    .map_err(|e| -> TierErr { e.into() })?,
            )?;
        }
        if let Some(pin) = &self.pin {
            if !pin_still_named(pin) {
                return Err(Box::new(TierUnavailable::new(
                    "openshell-podman",
                    "workspace_host_path changed since it was checked",
                )));
            }
        }
        let mut create_args: Vec<String> = vec![
            "sandbox".into(),
            "create".into(),
            "--name".into(),
            self.id.clone(),
            "--from".into(),
            podman_image(),
            "--policy".into(),
            policy_path.to_string_lossy().into_owned(),
            "--detach".into(),
            "--no-tty".into(),
            "--no-auto-providers".into(),
        ];
        if let Some(m) = mount {
            create_args.extend(m);
        }
        let c = self.os(&create_args, Some(600_000), None);
        if c.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!(
                    "sandbox create failed: {}",
                    crate::gsd::tail(
                        if c.stderr.is_empty() {
                            &c.stdout
                        } else {
                            &c.stderr
                        },
                        500
                    )
                ),
            )));
        }
        self.created.store(true, Ordering::SeqCst);
        if let Some(ws) = &self.workspace_host_path {
            self.note("workspace", json!({"hostPath": ws, "sandboxPath": "/sandbox/work", "mode": "bind-rw", "userns": "keep-id", "gatewayPort": self.port, "policy": policy_path.to_string_lossy(), "runAsUser": run_as_user, "runAsGroup": run_as_group}));
        }
        self.wait_ready()?;
        if let Some(pin) = self.pin.take() {
            let r = self.verify_mount(&pin);
            self.pin = Some(pin);
            r?;
        }
        let ctrs = self.containers();
        if !ctrs.iter().any(|n| n.starts_with("openshell-supervisor-"))
            || !ctrs.iter().any(|n| n.starts_with("openshell-"))
        {
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!(
                    "gateway did not create Podman containers for {} (is it using another driver?)",
                    self.id
                ),
            )));
        }
        self.note("containers", json!(ctrs));

        let env_lines = self
            .env
            .iter()
            .map(|(k, v)| format!("export {k}='{}'", v.replace('\'', "'\\''")))
            .collect::<Vec<_>>()
            .join("\n")
            + "\n";
        let w = self.os(
            &self.raw(
                &[
                    "sh".into(),
                    "-c".into(),
                    format!("umask 077; mkdir -p /sandbox/home /sandbox/work; cat > {ENV_FILE}"),
                ],
                "/sandbox",
                &[],
            ),
            Some(120_000),
            Some(env_lines.into_bytes()),
        );
        if w.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell-podman",
                format!(
                    "could not stage sandbox env file via exec stdin: {}",
                    crate::gsd::tail(&w.stderr, 300)
                ),
            )));
        }

        if let Some(target) = self.broker_target.clone() {
            let rp = StdioProc::spawn(
                &config::openshell_bin(),
                &self.raw(
                    &["node".into(), "-e".into(), SANDBOX_RELAY_JS.into()],
                    "/sandbox",
                    &[("OMP_SBX_RELAY_PORT".into(), RELAY_PORT.to_string())],
                ),
                SpawnCfg {
                    env: Some(self.os_env_v.clone()),
                    env_full: true,
                    ..Default::default()
                },
            )?;
            let mut relay = BrokerRelay::new(rp, target);
            relay.start(60_000).map_err(|e| -> TierErr { e.into() })?;
            self.relay = Some(relay);
        }

        std::fs::create_dir_all(&self.gw_state_v)?;
        let agent_log_path = self
            .gw_state_v
            .join(format!("{}-sandbox-agent.log", self.id));
        let agent_log = std::fs::File::create(&agent_log_path)?;
        let agent_env: Vec<(String, String)> = match std::env::var("OMP_SANDBOX_AGENT_LOG") {
            Ok(v) => vec![("RUST_LOG".into(), v)],
            Err(_) => Vec::new(),
        };
        let agent = StdioProc::spawn_with_stdout_file(
            &config::openshell_bin(),
            &self.raw(
                &[
                    "sandbox-agent".into(),
                    "server".into(),
                    "--host".into(),
                    "127.0.0.1".into(),
                    "--port".into(),
                    AGENT_PORT.to_string(),
                    "--token".into(),
                    self.agent_token.clone(),
                    "--no-telemetry".into(),
                ],
                "/sandbox",
                &agent_env,
            ),
            agent_log,
        )?;
        if let Some(pid) = agent.pid {
            self.children.lock().unwrap().push(OwnedPid::of(pid));
        }
        let fwd = StdioProc::spawn(
            &config::openshell_bin(),
            &[
                "forward".into(),
                "service".into(),
                "--target-port".into(),
                AGENT_PORT.to_string(),
                "--local".into(),
                "127.0.0.1:0".into(),
                self.id.clone(),
            ],
            SpawnCfg {
                env: Some(self.os_env_v.clone()),
                env_full: true,
                ..Default::default()
            },
        )?;
        // Parse the forwarded port from the forward process output.
        let mut fwd_rx = fwd.take_stdout_rx();
        let mut fwd_err_rx = fwd.take_stderr_rx();
        let (tx, rx) = std::sync::mpsc::channel::<Result<u16, TierErr>>();
        std::thread::spawn(move || {
            let mut buf = String::new();
            let re = regex::Regex::new(r"Forwarding 127\.0\.0\.1:(\d+)").unwrap();
            let deadline = std::time::Instant::now() + Duration::from_secs(60);
            let mut rxs = [fwd_rx.take(), fwd_err_rx.take()];
            loop {
                let mut progressed = false;
                for rx in rxs.iter_mut().flatten() {
                    if let Ok(l) = rx.try_recv() {
                        progressed = true;
                        buf.push_str(&l);
                        buf.push('\n');
                        if let Some(m) = re.captures(&buf) {
                            let _ = tx.send(Ok(m[1].parse().unwrap()));
                            return;
                        }
                    }
                }
                if std::time::Instant::now() > deadline {
                    let _ = tx.send(Err(Box::new(TierUnavailable::new(
                        "openshell-podman",
                        format!(
                            "forward service did not start: {}",
                            crate::gsd::tail(&buf, 300)
                        ),
                    ))));
                    return;
                }
                if !progressed {
                    std::thread::sleep(Duration::from_millis(25));
                }
            }
        });
        let port = match rx.recv_timeout(Duration::from_secs(65)) {
            Ok(Ok(p)) => p,
            Ok(Err(e)) => {
                fwd.kill(true);
                return Err(e);
            }
            Err(_) => {
                fwd.kill(true);
                return Err(Box::new(TierUnavailable::new(
                    "openshell-podman",
                    "forward service did not start",
                )));
            }
        };
        self.agent_url = format!("http://127.0.0.1:{port}");
        let url = format!("{}/v1/health", self.agent_url);
        let token = self.agent_token.clone();
        if let Err(e) = launched_wait(
            &agent,
            "in-sandbox sandbox-agent",
            Arc::new(move || wait_http(&url, &token, 60_000).map(|_| ())),
            Duration::from_secs(65),
        ) {
            agent.kill(true);
            return Err(e.into());
        }
        self.fwd = Some(fwd);
        Ok(())
    }

    fn sandbox_agent(&self) -> (String, String) {
        (self.agent_url.clone(), self.agent_token.clone())
    }

    fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        let tag = config::random_hex(6);
        let args = self.exec_args(
            argv,
            &ExecOptsTier {
                cwd: opts.cwd.clone(),
                env: opts.env.clone(),
                ..Default::default()
            },
            Some(&tag),
        );
        let p = StdioProc::spawn(
            &config::openshell_bin(),
            &args,
            SpawnCfg {
                env: Some(self.os_env_v.clone()),
                env_full: true,
                ..Default::default()
            },
        )?;
        if let Some(pid) = p.pid {
            let child = OwnedPid::of(pid);
            self.children.lock().unwrap().push(child);
            // Killing the local exec client does not kill the remote process tree, so on exit we kill the
            // whole remote session. `settled(p)` waits for that cleanup.
            let slot: Arc<(Mutex<Option<Result<(), String>>>, std::sync::Condvar)> =
                Arc::new((Mutex::new(None), std::sync::Condvar::new()));
            self.settles.lock().unwrap().insert(pid, slot.clone());
            let created = self.created.load(Ordering::SeqCst);
            let os_env_v = self.os_env_v.clone();
            let id = self.id.clone();
            std::thread::spawn(move || {
                while child.alive() {
                    std::thread::sleep(Duration::from_millis(25));
                }
                let r = if !created {
                    Ok(())
                } else {
                    let tier_stub = KillSession { os_env_v, id };
                    match tier_stub.kill(&tag) {
                        Ok(res) if res.code == Some(0) => Ok(()),
                        Ok(res) => Err(format!(
                            "remote session {tag} still running after omp exited: {}",
                            crate::gsd::tail(
                                if res.stderr.is_empty() {
                                    &res.stdout
                                } else {
                                    &res.stderr
                                },
                                300
                            )
                        )),
                        Err(e) => Err(e),
                    }
                };
                let (m, cv) = &*slot;
                *m.lock().unwrap() = Some(r);
                cv.notify_all();
            });
        }
        Ok(p)
    }

    fn settled(&self, proc: &StdioProc) -> Result<(), String> {
        match proc
            .pid
            .and_then(|pid| self.settles.lock().unwrap().get(&pid).cloned())
        {
            Some(slot) => {
                let (m, cv) = &*slot;
                let mut g = m.lock().unwrap();
                loop {
                    // Peek, never take: settled() is called more than once for the same
                    // client on the fallback path (drive_with settles the primary, the
                    // outer drive settles it again). Consuming the slot made the second
                    // call wait forever on an empty slot. (Review F-12/F-21.)
                    if let Some(r) = g.clone() {
                        return r;
                    }
                    let (g2, _) = cv.wait_timeout(g, Duration::from_millis(100)).unwrap();
                    g = g2;
                }
            }
            None => Ok(()),
        }
    }

    fn exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, TierErr> {
        Ok(self.os(
            &self.exec_args(argv, opts, None),
            opts.timeout_ms,
            opts.input.as_ref().map(|s| s.as_bytes().to_vec()),
        ))
    }

    fn has_upload(&self) -> bool {
        true
    }

    fn upload(&self, local: &str, dest: &str) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(Ok(self.os(
            &[
                "sandbox".into(),
                "upload".into(),
                "--no-git-ignore".into(),
                self.id.clone(),
                local.into(),
                dest.into(),
            ],
            Some(600_000),
            None,
        )))
    }

    fn download(
        &self,
        path: &str,
        dest_dir: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(Ok(self.os(
            &[
                "sandbox".into(),
                "download".into(),
                self.id.clone(),
                path.into(),
                dest_dir.into(),
            ],
            Some(600_000),
            None,
        )))
    }

    fn owned(&self) -> serde_json::Value {
        json!({
            "sandbox": if self.created.load(Ordering::SeqCst) { json!(self.id) } else { serde_json::Value::Null }, "image": podman_image(),
            "gatewayPid": self.gw.as_ref().and_then(|g| g.pid), "podmanServicePid": self.svc.as_ref().and_then(|s| s.pid),
            "relayPid": self.relay.as_ref().and_then(|r| r.proc.pid),
            "relay": self.relay.as_ref().map(|r| { let s = r.stats.lock().unwrap(); json!({"connections": s.connections, "bytesIn": s.bytes_in, "bytesOut": s.bytes_out}) }),
            "forwardPid": self.fwd.as_ref().and_then(|f| f.pid),
            "children": self.children.lock().unwrap().iter().map(|c| c.pid).collect::<Vec<_>>(), "info": *self.info.lock().unwrap(),
        })
    }

    fn dispose(&self) -> Vec<String> {
        let mut leftovers: Vec<String> = Vec::new();
        let children = self.children.lock().unwrap().clone();
        // Only processes still running are ours to signal: a reaped number may have been reused.
        let procs = [self.relay.as_ref().map(|r| &*r.proc), self.fwd.as_ref()];
        let mut pids: Vec<OwnedPid> = procs
            .into_iter()
            .flatten()
            .filter(|p| !p.exited())
            .filter_map(|p| p.pid)
            .map(OwnedPid::of)
            .collect();
        pids.extend(children.iter().copied());
        for child in &children {
            child.signal(libc::SIGTERM);
        }
        if let Some(r) = &self.relay {
            r.stop();
        }
        if let Some(f) = &self.fwd {
            f.kill(false);
        }
        if self.created.load(Ordering::SeqCst) {
            let d = self.os(
                &["sandbox".into(), "delete".into(), self.id.clone()],
                Some(180_000),
                None,
            );
            if d.code != Some(0) {
                leftovers.push(format!(
                    "openshell sandbox delete failed: {}",
                    crate::gsd::tail(
                        if d.stderr.is_empty() {
                            &d.stdout
                        } else {
                            &d.stderr
                        },
                        200
                    )
                ));
            }
            let mut ctrs = Vec::new();
            for _ in 0..90 {
                ctrs = self.containers();
                let l = self.os(&["sandbox".into(), "list".into()], Some(30_000), None);
                if ctrs.is_empty()
                    && !l
                        .stdout
                        .lines()
                        .any(|x| x.starts_with(&format!("{} ", self.id)))
                {
                    break;
                }
                sleep(1000);
            }
            if !ctrs.is_empty() {
                leftovers.extend(ctrs.iter().map(|n| format!("podman container {n}")));
            }
            let l = self.os(&["sandbox".into(), "list".into()], Some(30_000), None);
            if l.stdout
                .lines()
                .any(|x| x.starts_with(&format!("{} ", self.id)))
            {
                leftovers.push(format!("openshell sandbox {}", self.id));
            }
            let vols = pm(
                &[
                    "volume".into(),
                    "ls".into(),
                    "--format".into(),
                    "{{.Name}}".into(),
                ],
                Some(30_000),
            );
            leftovers.extend(
                vols.stdout
                    .lines()
                    .filter(|v| v.contains(&self.id))
                    .map(|v| format!("podman volume {v}")),
            );
            self.created.store(false, Ordering::SeqCst);
        }
        sleep(500);
        for pid in &pids {
            pid.signal(libc::SIGKILL);
        }
        // Shared gateway / Podman service ownership: stop only when no other lease/user remains.
        let _ = std::fs::remove_file(leases_dir().join(&self.id));
        let _ = std::fs::remove_file(self.gw_leases.join(&self.id));
        let gw_rec = read_services(&self.services_file_v).gateway;
        let svc_rec = read_services(&services_file()).podman_service;
        let gw_shared = self.gw.is_some() || same_service(gw_rec, "/proc");
        let svc_shared = self.svc.is_some() || same_service(svc_rec, "/proc");
        let gw_leased = if gw_shared {
            other_leases(&self.id, &self.gw_leases)
        } else {
            Vec::new()
        };
        let gw_users = if !gw_leased.is_empty() {
            gw_leased.clone()
        } else if gw_shared {
            self.other_sandboxes()
        } else {
            Vec::new()
        };
        let svc_leased = if svc_shared {
            other_leases(&self.id, &leases_dir())
        } else {
            Vec::new()
        };
        let svc_users = if !svc_leased.is_empty() || !svc_shared || !gw_users.is_empty() {
            svc_leased.clone()
        } else {
            self.sandboxes_on_both_gateways()
        };
        let mut kept = serde_json::Map::new();
        if !gw_users.is_empty() {
            kept.insert("gateway".into(), json!({"pid": self.gw.as_ref().and_then(|g| g.pid).or(gw_rec.map(|r| r.pid)), "reason": if !gw_leased.is_empty() { format!("{} other tier(s) hold a gateway lease", gw_leased.len()) } else { format!("{} other sandbox(es) still use the gateway", gw_users.len()) }}));
        } else if gw_shared {
            stop_proc(&self.gw, 10_000);
            if let Some(g) = &self.gw {
                if let Some(pid) = g.pid {
                    if pid_alive(Some(pid)) {
                        leftovers.push(format!("gateway pid {pid}"));
                    }
                }
            }
            for l in stop_shared_services(&self.services_file_v, "/proc", &["gateway"]) {
                if !leftovers.contains(&l) {
                    leftovers.push(l);
                }
            }
        }
        if svc_shared && (!svc_users.is_empty() || !gw_users.is_empty()) {
            kept.insert("podmanService".into(), json!({"pid": self.svc.as_ref().and_then(|s| s.pid).or(svc_rec.map(|r| r.pid)), "reason": if !svc_leased.is_empty() { format!("{} other tier(s) hold a Podman service lease", svc_leased.len()) } else if !svc_users.is_empty() { format!("{} sandbox(es) on the default or mount gateway still use it", svc_users.len()) } else { "the gateway left running still needs it".to_string() }}));
        } else if svc_shared {
            stop_proc(&self.svc, 10_000);
            if let Some(s) = &self.svc {
                if let Some(pid) = s.pid {
                    if pid_alive(Some(pid)) {
                        leftovers.push(format!("podman service pid {pid}"));
                    }
                }
            }
            for l in stop_shared_services(&services_file(), "/proc", &["podmanService"]) {
                if !leftovers.contains(&l) {
                    leftovers.push(l);
                }
            }
        }
        if !kept.is_empty() {
            self.note("sharedServicesLeftRunning", serde_json::Value::Object(kept));
        }
        leftovers.extend(
            pids.iter()
                .filter(|p| p.alive())
                .map(|p| format!("pid {}", p.pid)),
        );
        leftovers
    }
}

struct KillSession {
    os_env_v: Vec<(String, String)>,
    id: String,
}

impl KillSession {
    fn kill(&self, tag: &str) -> Result<crate::util::ExecResult, String> {
        let mut a: Vec<String> = vec![
            "sandbox".into(),
            "exec".into(),
            "-n".into(),
            self.id.clone(),
            "--no-tty".into(),
            "--no-login-shell".into(),
            "--timeout".into(),
            "0".into(),
            "--workdir".into(),
            "/sandbox".into(),
        ];
        a.push("--".into());
        a.extend(["sh".into(), "-c".into(), kill_session_script(tag)]);
        Ok(exec_capture(
            &config::openshell_bin(),
            &a,
            ExecOpts {
                env: Some(self.os_env_v.clone()),
                env_full: true,
                timeout_ms: Some(60_000),
                ..Default::default()
            },
        ))
    }
}
