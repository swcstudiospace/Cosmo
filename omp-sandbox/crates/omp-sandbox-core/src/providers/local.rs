//! agentos-local tier: last-resort, labelled "no isolation". Runs the Sandbox Agent server and omp as
//! plain host processes in a private work dir with HOME redirected. Only used when the tier configuration
//! names it (never as an automatic fallback).
//! Port of src/core/providers/local.ts.
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::json;

use crate::auth::free_port;
use crate::config::{self, node24_bin, sandbox_agent_bin, state};
use crate::util::{
    exec_capture, kill_tree, launched_wait, owns_group, rid, wait_http, ExecOpts, SpawnCfg,
    StdioProc,
};

use super::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr};

pub struct LocalTier {
    pub id: String,
    pub host_root: PathBuf,
    env: Vec<(String, String)>,
    agent: Option<StdioProc>,
    url: String,
    token: String,
    children: Mutex<Vec<u32>>,
    groups: Arc<Mutex<HashSet<u32>>>,
    settles: Arc<Mutex<HashMap<u32, Arc<(Mutex<bool>, std::sync::Condvar)>>>>,
}

/// Forget groups with no process of ours left in them (shared by the tier and its spawn hook).
fn prune_groups(groups: &Mutex<HashSet<u32>>, marker: &str) {
    let mut g = groups.lock().unwrap();
    let dead: Vec<u32> = g
        .iter()
        .copied()
        .filter(|x| !owns_group(*x, marker, "/proc"))
        .collect();
    for d in dead {
        g.remove(&d);
    }
}

impl LocalTier {
    pub fn new() -> LocalTier {
        let id = rid("lo");
        LocalTier {
            host_root: state().join("ws").join(&id),
            id,
            env: Vec::new(),
            agent: None,
            url: String::new(),
            token: config::random_hex(18),
            children: Mutex::new(Vec::new()),
            groups: Arc::new(Mutex::new(HashSet::new())),
            settles: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn workdir_path(&self) -> PathBuf {
        self.host_root.join("work")
    }

    fn marker(&self) -> String {
        format!("OMP_SANDBOX_TIER_ID={}", self.id)
    }

    fn owns(&self, g: u32) -> bool {
        owns_group(g, &self.marker(), "/proc")
    }

    /// Forget groups with no process of ours left: their ids may be reused by unrelated host jobs.
    fn prune(&self) {
        prune_groups(&self.groups, &self.marker());
    }

    fn full_env(&self, extra: &[(String, String)]) -> Vec<(String, String)> {
        let mut v: Vec<(String, String)> = vec![
            (
                "HOME".into(),
                self.host_root.join("home").to_string_lossy().into_owned(),
            ),
            (
                "PATH".into(),
                format!(
                    "{}:{}:/usr/local/bin:/usr/bin:/bin",
                    self.host_root.join("bin").display(),
                    node24_bin().display()
                ),
            ),
            ("LANG".into(), "C.UTF-8".into()),
            ("TERM".into(), "dumb".into()),
            ("OMP_SANDBOX".into(), "1".into()),
        ];
        // Inherit the parent's environment like Node's spawn does when env values are merged over process.env:
        // TS built the env from a literal object only (no inheritance) for the *tier* env, but #fullEnv in TS
        // is exactly the literal set below plus tier env plus extras — no process.env merge. Keep the literal set.
        for (k, val) in &self.env {
            set_env(&mut v, k, val);
        }
        for (k, val) in extra {
            set_env(&mut v, k, val);
        }
        set_env(&mut v, "OMP_SANDBOX_TIER_ID", &self.id);
        v
    }

    /// Stop every process left in group `g` (ownership re-checked before each signal) and confirm none remains.
    fn stop_group(&self, g: u32, grace_ms: u64) -> Result<(), String> {
        let gone = |ms: u64| -> bool {
            let mut waited = 0;
            while waited < ms && self.owns(g) {
                std::thread::sleep(Duration::from_millis(100));
                waited += 100;
            }
            !self.owns(g)
        };
        if self.owns(g) {
            kill_tree(g, libc::SIGTERM);
        }
        if !gone(grace_ms) && self.owns(g) {
            kill_tree(g, libc::SIGKILL);
        }
        if !gone(grace_ms) {
            return Err(format!(
                "process group {g} still has processes after SIGKILL"
            ));
        }
        self.groups.lock().unwrap().remove(&g);
        Ok(())
    }

    fn inside(&self, path: &str) -> Result<PathBuf, String> {
        let prefix = format!("{}/", self.host_root.to_string_lossy());
        if !path.starts_with(&prefix) || path.contains("..") {
            return Err(format!("path outside the tier root: {path}"));
        }
        Ok(PathBuf::from(path))
    }
}

impl Default for LocalTier {
    fn default() -> Self {
        Self::new()
    }
}

fn set_env(v: &mut Vec<(String, String)>, k: &str, val: &str) {
    if let Some(slot) = v.iter_mut().find(|(ek, _)| ek == k) {
        slot.1 = val.to_string();
    } else {
        v.push((k.to_string(), val.to_string()));
    }
}

impl SandboxTier for LocalTier {
    fn name(&self) -> &'static str {
        "agentos-local"
    }
    fn id(&self) -> &str {
        &self.id
    }
    fn workdir(&self) -> String {
        // Sandbox paths are host paths on this tier.
        self.host_root.join("work").to_string_lossy().into_owned()
    }
    fn sandbox_root(&self) -> String {
        self.host_root.to_string_lossy().into_owned()
    }
    fn isolation(&self) -> &str {
        "NONE: host processes with a private HOME and work dir (labelled fallback)"
    }
    fn host_root(&self) -> Option<String> {
        Some(self.host_root.to_string_lossy().into_owned())
    }

    fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr> {
        self.env = env.to_vec();
        for d in ["work", "home", "bin"] {
            std::fs::create_dir_all(self.host_root.join(d))?;
        }
        for (t, n) in [(config::bun_exe(), "bun"), (config::omp_bin(), "omp")] {
            let p = self.host_root.join("bin").join(n);
            if !p.exists() {
                let _ = std::os::unix::fs::symlink(&t, &p);
            }
        }
        let port = free_port()?;
        self.url = format!("http://127.0.0.1:{port}");
        let agent = StdioProc::spawn(
            &sandbox_agent_bin().to_string_lossy(),
            &[
                "server".into(),
                "--host".into(),
                "127.0.0.1".into(),
                "--port".into(),
                port.to_string(),
                "--token".into(),
                self.token.clone(),
                "--no-telemetry".into(),
            ],
            SpawnCfg {
                cwd: Some(self.host_root.to_string_lossy().into_owned()),
                env: Some(self.full_env(&[])),
                env_full: true,
                detached: true,
                ..Default::default()
            },
        )?;
        if let Some(pid) = agent.pid {
            self.groups.lock().unwrap().insert(pid);
        }
        let _ = agent.take_stdout_rx();
        let _ = agent.take_stderr_rx();
        let url = format!("{}/v1/health", self.url);
        let token = self.token.clone();
        if let Err(e) = launched_wait(
            &agent,
            "sandbox-agent",
            Arc::new(move || wait_http(&url, &token, 30_000).map(|_| ())),
            Duration::from_secs(35),
        ) {
            agent.kill(true);
            return Err(e.into());
        }
        self.agent = Some(agent);
        Ok(())
    }

    fn sandbox_agent(&self) -> (String, String) {
        (self.url.clone(), self.token.clone())
    }

    fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        let p = StdioProc::spawn(
            &argv[0],
            &argv[1..],
            SpawnCfg {
                cwd: Some(
                    opts.cwd
                        .clone()
                        .unwrap_or_else(|| self.workdir_path().to_string_lossy().into_owned()),
                ),
                env: Some(self.full_env(&opts.env)),
                env_full: true,
                detached: true,
                ..Default::default()
            },
        )?;
        self.prune();
        if let Some(pid) = p.pid {
            self.groups.lock().unwrap().insert(pid);
            self.children.lock().unwrap().push(pid);
            // A session owns its whole process group: once the parent exits the group is stopped and
            // confirmed empty before `settled(p)` resolves.
            let slot: Arc<(Mutex<bool>, std::sync::Condvar)> =
                Arc::new((Mutex::new(false), std::sync::Condvar::new()));
            self.settles.lock().unwrap().insert(pid, slot.clone());
            let groups = self.groups.clone();
            let marker = self.marker();
            let host = self.host_root.clone();
            let id = self.id.clone();
            std::thread::spawn(move || {
                // Poll for the parent's exit (StdioProc's own watcher owns the Child handle).
                while crate::util::pid_alive(Some(pid)) {
                    std::thread::sleep(Duration::from_millis(25));
                }
                let tier = LocalTier {
                    id,
                    host_root: host,
                    env: Vec::new(),
                    agent: None,
                    url: String::new(),
                    token: String::new(),
                    children: Mutex::new(Vec::new()),
                    groups,
                    settles: Arc::new(Mutex::new(HashMap::new())),
                };
                let _ = marker;
                let _ = tier.stop_group(pid, 3000);
                let (m, cv) = &*slot;
                *m.lock().unwrap() = true;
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
                while !*g {
                    let (g2, _) = cv.wait_timeout(g, Duration::from_millis(100)).unwrap();
                    g = g2;
                }
                // stop_group errors are swallowed into the slot by the watcher (TS: done.catch observed
                // by settled()); surface a still-owned group as the failure.
                if let Some(pid) = proc.pid {
                    if self.owns(pid) {
                        return Err(format!(
                            "process group {pid} still has processes after SIGKILL"
                        ));
                    }
                }
                Ok(())
            }
            None => Ok(()),
        }
    }

    fn exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, TierErr> {
        let groups = self.groups.clone();
        let marker = self.marker();
        let r = exec_capture(
            &argv[0],
            &argv[1..],
            ExecOpts {
                cwd: Some(
                    opts.cwd
                        .clone()
                        .unwrap_or_else(|| self.workdir_path().to_string_lossy().into_owned()),
                ),
                env: Some(self.full_env(&opts.env)),
                env_full: true,
                timeout_ms: Some(opts.timeout_ms.unwrap_or(600_000)),
                input: opts.input.as_ref().map(|s| s.as_bytes().to_vec()),
                on_spawn: Some(Box::new(move |pid| {
                    prune_groups(&groups, &marker);
                    groups.lock().unwrap().insert(pid);
                })),
                ..Default::default()
            },
        );
        Ok(r)
    }

    fn has_upload(&self) -> bool {
        true
    }

    fn upload(&self, local: &str, dest: &str) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(match self.inside(dest) {
            Ok(h) => match std::fs::copy(local, &h) {
                Ok(_) => Ok(crate::util::ExecResult {
                    code: Some(0),
                    stdout: String::new(),
                    stderr: String::new(),
                }),
                Err(e) => Err(format!("{e}").into()),
            },
            Err(e) => Err(e.into()),
        })
    }

    fn download(
        &self,
        path: &str,
        dest_dir: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(match self.inside(path) {
            Ok(h) => {
                let name = Path::new(path).file_name().unwrap_or_default();
                match std::fs::copy(&h, Path::new(dest_dir).join(name)) {
                    Ok(_) => Ok(crate::util::ExecResult {
                        code: Some(0),
                        stdout: String::new(),
                        stderr: String::new(),
                    }),
                    Err(e) => Err(format!("{e}").into()),
                }
            }
            Err(e) => Err(e.into()),
        })
    }

    fn owned(&self) -> serde_json::Value {
        self.prune();
        json!({"hostRoot": self.host_root.to_string_lossy(), "sandboxAgentPid": self.agent.as_ref().and_then(|a| a.pid), "children": *self.children.lock().unwrap(), "processGroups": self.groups.lock().unwrap().iter().copied().collect::<Vec<_>>()})
    }

    fn dispose(&self) -> Vec<String> {
        self.prune();
        let groups: Vec<u32> = self.groups.lock().unwrap().iter().copied().collect();
        for g in &groups {
            if self.owns(*g) {
                kill_tree(*g, libc::SIGTERM);
            }
        }
        std::thread::sleep(Duration::from_millis(1500));
        for g in &groups {
            if self.owns(*g) {
                kill_tree(*g, libc::SIGKILL);
            }
        }
        std::thread::sleep(Duration::from_millis(300));
        if std::env::var("OMP_SANDBOX_KEEP_WS").is_err() {
            let _ = std::fs::remove_dir_all(&self.host_root);
        }
        self.prune();
        groups
            .iter()
            .filter(|g| self.owns(**g))
            .map(|g| format!("process group {g}"))
            .collect()
    }
}
