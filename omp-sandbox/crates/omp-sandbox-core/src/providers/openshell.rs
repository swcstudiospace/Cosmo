//! OpenShell tier (NVIDIA OpenShell 0.1.4 CLI). Preferred tier; drives `openshell sandbox create/exec/
//! upload/download/delete` against the local gateway (MicroVM driver). On this box the MicroVM driver
//! crashes the host kernel (kvm_spurious_fault in vmx_vcpu_create: nested VMX unsupported), so
//! availability() refuses unless OMP_SANDBOX_OPENSHELL_OK=1 is set after the host is fixed.
//! Live-verified here: CLI install, gateway (mTLS), image pull + rootfs prep. NOT live-verified: boot,
//! exec stdio streaming, forward, upload/download (no VM ever came up).
//! Port of src/core/providers/openshell.ts.
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{json, Value};

use crate::auth::free_port;
use crate::config::{self, root};
use crate::util::{
    exec_capture, launched_wait, rid, wait_http, ExecOpts, OwnedPid, SpawnCfg, StdioProc,
};

use super::broker_relay::{BrokerRelay, SANDBOX_RELAY_JS};
use super::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr, TierUnavailable};

pub fn os_env() -> Vec<(String, String)> {
    let mut v: Vec<(String, String)> = std::env::vars().collect();
    set_env(&mut v, "OPENSHELL_TELEMETRY_ENABLED", "false");
    v
}

pub fn set_env(v: &mut Vec<(String, String)>, k: &str, val: &str) {
    if let Some(slot) = v.iter_mut().find(|(ek, _)| ek == k) {
        slot.1 = val.to_string();
    } else {
        v.push((k.to_string(), val.to_string()));
    }
}

fn os(args: &[String], o: ExecOpts) -> crate::util::ExecResult {
    let mut o = o;
    if o.env.is_none() {
        o.env = Some(os_env());
        o.env_full = true;
    }
    exec_capture(&config::openshell_bin(), args, o)
}

const ENV_FILE: &str = "/sandbox/home/.omp-sandbox.env";
const RELAY_PORT: u16 = 18990; // guest-local loopback only

pub fn is_secret_key(k: &str) -> bool {
    regex::Regex::new(r"(?i)TOKEN|KEY|SECRET|PASSWORD")
        .unwrap()
        .is_match(k)
}

/// bootstrap.sh installs everything under /sandbox/opt; non-login execs get these paths explicitly.
pub const GUEST_PATH: &str = "/sandbox/opt/bin:/sandbox/opt/node/bin:/sandbox/opt/omp/bin:/sandbox/opt/bun/bin:/usr/local/bin:/usr/bin:/bin";
/// Base env for every guest command (bootstrap, sandbox-agent, relay, stages). Secrets never go here.
pub fn guest_base() -> Vec<(String, String)> {
    vec![
        ("HOME".into(), "/sandbox/home".into()),
        ("PATH".into(), GUEST_PATH.into()),
        ("LANG".into(), "C.UTF-8".into()),
        ("TERM".into(), "dumb".into()),
        ("OMP_SANDBOX".into(), "1".into()),
        ("npm_config_cache".into(), "/sandbox/home/.npm".into()),
    ]
}

pub fn openshell_availability() -> (bool, String) {
    let bin = config::openshell_bin();
    if !Path::new(&bin).exists() {
        return (false, format!("openshell CLI not at {bin}"));
    }
    if std::env::var("OMP_SANDBOX_OPENSHELL_OK").ok().as_deref() != Some("1") {
        return (false, "MicroVM driver disabled on this host: libkrun vCPU creation hit `kernel BUG at arch/x86/kvm/x86.c:702` (nested VMX). Set OMP_SANDBOX_OPENSHELL_OK=1 on a host with working KVM.".into());
    }
    let s = os(
        &["status".into()],
        ExecOpts {
            timeout_ms: Some(15_000),
            ..Default::default()
        },
    );
    if s.code != Some(0) || !s.stdout.contains("Connected") {
        return (
            false,
            format!(
                "gateway not connected: {}",
                crate::gsd::tail(
                    if s.stderr.is_empty() {
                        &s.stdout
                    } else {
                        &s.stderr
                    },
                    300
                )
            ),
        );
    }
    (true, "gateway connected".into())
}

pub struct OpenShellTier {
    pub id: String,
    env: Vec<(String, String)>,
    fwd: Option<StdioProc>,
    relay: Option<BrokerRelay>,
    broker_target: Option<(String, u16)>,
    url: String,
    token: String,
    children: Mutex<Vec<OwnedPid>>,
    created: AtomicBool,
}

impl OpenShellTier {
    pub fn new() -> OpenShellTier {
        OpenShellTier {
            id: rid("os"),
            env: Vec::new(),
            fwd: None,
            relay: None,
            broker_target: None,
            url: String::new(),
            token: config::random_hex(18),
            children: Mutex::new(Vec::new()),
            created: AtomicBool::new(false),
        }
    }

    /// Base `openshell sandbox exec` argv: explicit guest PATH/HOME, non-secret env only, no env-file sourcing.
    fn raw(&self, argv: &[String], cwd: &str, extra_env: &[(String, String)]) -> Vec<String> {
        let mut a: Vec<String> = vec![
            "sandbox".into(),
            "exec".into(),
            "-n".into(),
            self.id.clone(),
            "--no-tty".into(),
            "--no-login-shell".into(),
            "--workdir".into(),
            cwd.into(),
        ];
        let mut merged = guest_base();
        for (k, v) in extra_env {
            set_env(&mut merged, k, v);
        }
        for (k, v) in merged {
            if !is_secret_key(&k) {
                a.push("--env".into());
                a.push(format!("{k}={v}"));
            }
        }
        a.push("--".into());
        a.extend(argv.iter().cloned());
        a
    }

    fn exec_args(&self, argv: &[String], opts: &ExecOptsTier) -> Vec<String> {
        // Non-secret env via --env; secrets only from the guest's 0600 env file.
        let mut merged = self.env.clone();
        for (k, v) in &opts.env {
            set_env(&mut merged, k, v);
        }
        let extra: Vec<(String, String)> = merged
            .into_iter()
            .filter(|(k, _)| !is_secret_key(k))
            .collect();
        let mut cmd = vec![
            "sh".into(),
            "-c".into(),
            format!("[ -f {ENV_FILE} ] && . {ENV_FILE}; exec \"$@\""),
            "sh".into(),
        ];
        cmd.extend(argv.iter().cloned());
        self.raw(&cmd, opts.cwd.as_deref().unwrap_or("/sandbox/work"), &extra)
    }
}

impl Default for OpenShellTier {
    fn default() -> Self {
        Self::new()
    }
}

impl SandboxTier for OpenShellTier {
    fn name(&self) -> &'static str {
        "openshell"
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
        "OpenShell MicroVM (libkrun) + OpenShell policy (sandbox/policy.yaml)"
    }

    fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr> {
        let (ok, detail) = openshell_availability();
        if !ok {
            return Err(Box::new(TierUnavailable::new("openshell", detail)));
        }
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
        let policy = root().join("sandbox").join("policy.yaml");
        let c = os(
            &[
                "sandbox".into(),
                "create".into(),
                "--name".into(),
                self.id.clone(),
                "--detach".into(),
                "--no-tty".into(),
                "--no-auto-providers".into(),
                "--policy".into(),
                policy.to_string_lossy().into_owned(),
            ],
            ExecOpts {
                timeout_ms: Some(900_000),
                ..Default::default()
            },
        );
        if c.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell",
                format!("create failed: {}", crate::gsd::tail(&c.stderr, 500)),
            )));
        }
        self.created.store(true, Ordering::SeqCst);
        // Stage the env file first (secrets via stdin into a 0600 file; never argv), so every later exec can load it.
        let env_lines = self
            .env
            .iter()
            .map(|(k, v)| format!("export {k}='{}'", v.replace('\'', "'\\''")))
            .collect::<Vec<_>>()
            .join("\n")
            + "\n";
        let w = os(
            &self.raw(
                &[
                    "sh".into(),
                    "-c".into(),
                    format!("umask 077; mkdir -p /sandbox/home /sandbox/work; cat > {ENV_FILE}"),
                ],
                "/sandbox",
                &[],
            ),
            ExecOpts {
                timeout_ms: Some(60_000),
                input: Some(env_lines.into_bytes()),
                ..Default::default()
            },
        );
        if w.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell",
                "could not stage sandbox env file (stdin over exec)",
            )));
        }
        let bootstrap = root().join("sandbox").join("bootstrap.sh");
        let up = os(
            &[
                "sandbox".into(),
                "upload".into(),
                self.id.clone(),
                bootstrap.to_string_lossy().into_owned(),
                "/sandbox/bootstrap.sh".into(),
            ],
            ExecOpts {
                timeout_ms: Some(120_000),
                ..Default::default()
            },
        );
        if up.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell",
                format!("upload failed: {}", crate::gsd::tail(&up.stderr, 300)),
            )));
        }
        let boot = os(
            &self.raw(
                &["bash".into(), "/sandbox/bootstrap.sh".into()],
                "/sandbox",
                &[],
            ),
            ExecOpts {
                timeout_ms: Some(1_800_000),
                ..Default::default()
            },
        );
        if boot.code != Some(0) {
            return Err(Box::new(TierUnavailable::new(
                "openshell",
                format!("bootstrap failed: {}", crate::gsd::tail(&boot.stderr, 500)),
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
                    env: Some(os_env()),
                    env_full: true,
                    ..Default::default()
                },
            )?;
            let mut relay = BrokerRelay::new(rp, target);
            // BrokerRelay::start itself rejects on early exit or timeout (the TS launched() wrapper
            // covered the spawn-error case, which StdioProc::spawn already returned above).
            relay.start(60_000).map_err(|e| -> TierErr { e.into() })?;
            self.relay = Some(relay);
        }
        let port = free_port()?;
        let agent = StdioProc::spawn(
            &config::openshell_bin(),
            &self.raw(
                &[
                    "sandbox-agent".into(),
                    "server".into(),
                    "--host".into(),
                    "127.0.0.1".into(),
                    "--port".into(),
                    "2468".into(),
                    "--token".into(),
                    self.token.clone(),
                    "--no-telemetry".into(),
                ],
                "/sandbox",
                &[],
            ),
            SpawnCfg {
                env: Some(os_env()),
                env_full: true,
                ..Default::default()
            },
        )?;
        if let Some(pid) = agent.pid {
            self.children.lock().unwrap().push(OwnedPid::of(pid));
        }
        let fwd = StdioProc::spawn(
            &config::openshell_bin(),
            &[
                "forward".into(),
                "start".into(),
                self.id.clone(),
                format!("{port}:2468"),
            ],
            SpawnCfg {
                env: Some(os_env()),
                env_full: true,
                ..Default::default()
            },
        )?;
        // Nothing reads these; dropping the receivers keeps the pipes drained without queueing.
        for p in [&agent, &fwd] {
            drop((p.take_stdout_rx(), p.take_stderr_rx()));
        }
        self.url = format!("http://127.0.0.1:{port}");
        let url = format!("{}/v1/health", self.url);
        let token = self.token.clone();
        if let Err(e) = launched_wait(
            &agent,
            "sandbox-agent",
            Arc::new(move || wait_http(&url, &token, 60_000).map(|_| ())),
            std::time::Duration::from_secs(65),
        ) {
            agent.kill(true);
            return Err(e.into());
        }
        self.fwd = Some(fwd);
        Ok(())
    }

    fn sandbox_agent(&self) -> (String, String) {
        (self.url.clone(), self.token.clone())
    }

    fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        let args = self.exec_args(
            argv,
            &ExecOptsTier {
                cwd: opts.cwd.clone(),
                env: opts.env.clone(),
                ..Default::default()
            },
        );
        let p = StdioProc::spawn(
            &config::openshell_bin(),
            &args,
            SpawnCfg {
                env: Some(os_env()),
                env_full: true,
                ..Default::default()
            },
        )?;
        if let Some(pid) = p.pid {
            self.children.lock().unwrap().push(OwnedPid::of(pid));
        }
        Ok(p)
    }

    fn exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, TierErr> {
        Ok(os(
            &self.exec_args(argv, opts),
            ExecOpts {
                timeout_ms: Some(opts.timeout_ms.unwrap_or(600_000)),
                input: opts.input.as_ref().map(|s| s.as_bytes().to_vec()),
                ..Default::default()
            },
        ))
    }

    fn has_upload(&self) -> bool {
        true
    }

    fn upload(&self, local: &str, dest: &str) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(Ok(os(
            &[
                "sandbox".into(),
                "upload".into(),
                "--no-git-ignore".into(),
                self.id.clone(),
                local.into(),
                dest.into(),
            ],
            ExecOpts {
                timeout_ms: Some(600_000),
                ..Default::default()
            },
        )))
    }

    fn download(
        &self,
        path: &str,
        dest_dir: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(Ok(os(
            &[
                "sandbox".into(),
                "download".into(),
                self.id.clone(),
                path.into(),
                dest_dir.into(),
            ],
            ExecOpts {
                timeout_ms: Some(600_000),
                ..Default::default()
            },
        )))
    }

    fn owned(&self) -> serde_json::Value {
        json!({"sandbox": if self.created.load(Ordering::SeqCst) { json!(self.id) } else { Value::Null }, "forwardPid": self.fwd.as_ref().and_then(|f| f.pid), "relayPid": self.relay.as_ref().and_then(|r| r.proc.pid)})
    }

    fn dispose(&self) -> Vec<String> {
        for child in self.children.lock().unwrap().iter() {
            child.signal(libc::SIGTERM);
        }
        if let Some(f) = &self.fwd {
            f.kill(false);
        }
        if let Some(r) = &self.relay {
            r.stop();
        }
        let mut leftovers = Vec::new();
        if self.created.load(Ordering::SeqCst) {
            let d = os(
                &["sandbox".into(), "delete".into(), self.id.clone()],
                ExecOpts {
                    timeout_ms: Some(120_000),
                    ..Default::default()
                },
            );
            let l = os(
                &["sandbox".into(), "list".into()],
                ExecOpts {
                    timeout_ms: Some(30_000),
                    ..Default::default()
                },
            );
            if d.code != Some(0) || l.stdout.contains(&self.id) {
                leftovers.push(format!("openshell sandbox {}", self.id));
            }
            self.created.store(false, Ordering::SeqCst);
        }
        leftovers
    }
}

pub fn parse_host_port(u: &str) -> Option<(String, u16)> {
    let rest = u
        .strip_prefix("http://")
        .or_else(|| u.strip_prefix("https://"))?;
    let hostport = rest.split('/').next()?;
    let (h, p) = hostport.rsplit_once(':')?;
    Some((h.to_string(), p.parse().ok()?))
}
