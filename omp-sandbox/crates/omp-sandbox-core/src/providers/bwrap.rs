//! bwrap tier: labelled fallback when the OpenShell MicroVM driver cannot boot on this host.
//! Read-only /usr and /etc, empty /home except read-only omp/Bun/Node toolchains, a private writable
//! sandbox root (/sbx: work, home, bin), private /tmp, new pid/ipc/uts namespaces, die-with-parent.
//! NOT isolated: network (shared, needed for the loopback auth-broker and the model APIs) and the kernel.
//! Port of src/core/providers/bwrap.ts.
use std::collections::HashSet;
use std::fs::File;
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use serde_json::json;

use crate::auth::free_port;
use crate::config::{self, home, node24_bin, real_bin, sandbox_agent_bin, state, toolchain_root};
use crate::paths::{pin_dir, pinned_path, PinnedDir};
use crate::util::{
    exec_capture, launched_wait, rid, wait_http, ExecOpts, OwnedPid, SpawnCfg, StdioProc,
};

use super::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr, TierUnavailable};

const BWRAP: &str = "/usr/bin/bwrap";
/// Sandbox-side env file: the tier env (broker URL/token, opted-in API keys) is sourced from here, never put on argv.
pub const BWRAP_ENV_FILE: &str = "/sbx/home/.omp-sandbox.env";

/// `export K='v'` lines for a POSIX shell; names must be plain identifiers.
pub fn env_file_text(env: &[(String, String)]) -> Result<String, String> {
    let mut out = String::new();
    let name = regex::Regex::new(r"^[A-Za-z_][A-Za-z0-9_]*$").unwrap();
    for (k, v) in env {
        if !name.is_match(k) {
            return Err(format!(
                "bad env name {}",
                serde_json::to_string(k).unwrap()
            ));
        }
        out.push_str(&format!("export {k}='{}'\n", v.replace('\'', "'\\''")));
    }
    Ok(out)
}

/// Child fd that carries the pinned worktree into bwrap (stdin/out/err are 0-2).
const PIN_FD: i32 = 3;

/// Read-only binds for the omp and Bun the host broker uses, wherever they are installed (deduplicated, nested ones dropped).
pub fn toolchain_binds(bins: &[String]) -> Vec<String> {
    let default_bins;
    let bins = if bins.is_empty() {
        default_bins = vec![config::omp_bin(), config::bun_exe()];
        &default_bins
    } else {
        bins
    };
    let mut roots: Vec<String> = bins
        .iter()
        .map(|b| toolchain_root(b))
        .collect::<HashSet<_>>()
        .into_iter()
        .filter(|r| Path::new(r).exists())
        .collect();
    roots.sort();
    let kept: Vec<String> = roots
        .iter()
        .filter(|r| {
            !roots
                .iter()
                .any(|o| o.as_str() != r.as_str() && r.starts_with(&format!("{o}/")))
                && r.as_str() != "/usr"
                && !r.starts_with("/usr/")
        })
        .cloned()
        .collect();
    kept.iter()
        .flat_map(|r| vec!["--ro-bind".to_string(), r.clone(), r.clone()])
        .collect()
}

pub struct BwrapTier {
    pub id: String,
    pub host_root: PathBuf,
    pub workspace_host_path: Option<String>,
    bwrap: String,
    agent: Option<StdioProc>,
    agent_url: String,
    agent_token: String,
    exec_pids: Arc<std::sync::Mutex<Vec<OwnedPid>>>,
    child_pids: std::sync::Mutex<Vec<OwnedPid>>,
    pin: Option<PinnedDir>,
}

use std::sync::Arc;

impl BwrapTier {
    pub fn new(
        host_root: Option<String>,
        workspace_host_path: Option<String>,
        bwrap_bin: Option<String>,
    ) -> BwrapTier {
        let id = rid("bw");
        BwrapTier {
            host_root: host_root
                .map(PathBuf::from)
                .unwrap_or_else(|| state().join("ws").join(&id)),
            id,
            workspace_host_path,
            bwrap: bwrap_bin.unwrap_or_else(|| BWRAP.to_string()),
            agent: None,
            agent_url: String::new(),
            agent_token: config::random_hex(18),
            exec_pids: Arc::new(std::sync::Mutex::new(Vec::new())),
            child_pids: std::sync::Mutex::new(Vec::new()),
            pin: None,
        }
    }

    /// bwrap argv for one command. Only the fixed base env and the per-call `env` (non-secret: CI, PYTHONPATH) ride
    /// as --setenv; the tier env is sourced inside the sandbox from BWRAP_ENV_FILE so no secret reaches a host
    /// process listing.
    pub fn argv(&self, cmd: &[String], env: &[(String, String)], cwd: Option<&str>) -> Vec<String> {
        let cwd = cwd.unwrap_or("/sbx/work");
        let node24_dir = node24_bin()
            .parent()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        let agent_dir = sandbox_agent_bin()
            .parent()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        let mut a: Vec<String> = vec![
            "--ro-bind".into(),
            "/usr".into(),
            "/usr".into(),
            "--ro-bind".into(),
            "/etc".into(),
            "/etc".into(),
            "--symlink".into(),
            "usr/bin".into(),
            "/bin".into(),
            "--symlink".into(),
            "usr/lib".into(),
            "/lib".into(),
            "--symlink".into(),
            "usr/lib64".into(),
            "/lib64".into(),
            "--symlink".into(),
            "usr/sbin".into(),
            "/sbin".into(),
            "--tmpfs".into(),
            "/home".into(),
        ];
        a.extend(toolchain_binds(&[]));
        a.extend([
            "--ro-bind".into(),
            node24_dir.clone(),
            node24_dir,
            "--ro-bind".into(),
            agent_dir,
            "/opt/sandbox-agent".into(),
            "--bind".into(),
            self.host_root.to_string_lossy().into_owned(),
            "/sbx".into(),
        ]);
        // A job worktree replaces the private work dir (later binds win); the rest of /sbx stays private.
        // Bound from the pinned descriptor, so a worktree swapped for a symlink after the check cannot redirect the mount.
        if self.workspace_host_path.is_some() {
            a.extend(["--bind-fd".into(), PIN_FD.to_string(), "/sbx/work".into()]);
        }
        a.extend([
            "--tmpfs".into(),
            "/tmp".into(),
            "--proc".into(),
            "/proc".into(),
            "--dev".into(),
            "/dev".into(),
            "--unshare-pid".into(),
            "--unshare-ipc".into(),
            "--unshare-uts".into(),
            "--hostname".into(),
            "omp-sandbox".into(),
            "--die-with-parent".into(),
            "--clearenv".into(),
        ]);
        let base: Vec<(String, String)> = vec![
            ("HOME".into(), "/sbx/home".into()),
            ("USER".into(), "sandbox".into()),
            ("LANG".into(), "C.UTF-8".into()),
            ("TERM".into(), "dumb".into()),
            (
                "PATH".into(),
                format!(
                    "/sbx/bin:{}:/opt/sandbox-agent:/usr/local/bin:/usr/bin:/bin",
                    node24_bin().to_string_lossy()
                ),
            ),
            ("npm_config_cache".into(), "/sbx/home/.npm".into()),
            ("npm_config_update_notifier".into(), "false".into()),
            ("OMP_SANDBOX".into(), "1".into()),
        ];
        let mut merged = base;
        for (k, v) in env {
            if let Some(slot) = merged.iter_mut().find(|(ek, _)| ek == k) {
                slot.1 = v.clone();
            } else {
                merged.push((k.clone(), v.clone()));
            }
        }
        for (k, v) in merged {
            a.extend(["--setenv".into(), k, v]);
        }
        a.extend([
            "--chdir".into(),
            cwd.to_string(),
            "--".into(),
            "/bin/sh".into(),
            "-c".into(),
            format!("[ -f {BWRAP_ENV_FILE} ] && . {BWRAP_ENV_FILE}; exec \"$@\""),
            "sh".into(),
        ]);
        a.extend(cmd.iter().cloned());
        a
    }

    /// Write the tier env to the private home as a 0600 file (the host side of BWRAP_ENV_FILE).
    pub fn write_env_file(&self, env: &[(String, String)]) -> Result<(), String> {
        // This file carries the broker token and any opted-in API keys: create it 0600
        // from the first byte, never write-then-chmod (review F-22).
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let p = self.host_root.join("home").join(".omp-sandbox.env");
        std::fs::create_dir_all(p.parent().unwrap()).map_err(|e| format!("{e}"))?;
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&p)
            .map_err(|e| format!("{e}"))?;
        f.write_all(env_file_text(env)?.as_bytes())
            .map_err(|e| format!("{e}"))?;
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o600))
            .map_err(|e| format!("{e}"))?;
        Ok(())
    }

    /// Hold the checked worktree open (done by start()); from here on every bwrap binds this descriptor.
    pub fn pin_workspace(&mut self) -> Result<(), TierErr> {
        if self.workspace_host_path.is_none() || self.pin.is_some() {
            return Ok(());
        }
        let ws = self.workspace_host_path.clone().unwrap();
        self.pin = Some(
            pin_dir(&ws, "workspace_host_path").map_err(|e| TierUnavailable::new("bwrap", e.0))?,
        );
        Ok(())
    }

    fn fds(&self) -> Vec<i32> {
        if self.workspace_host_path.is_none() {
            return Vec::new();
        }
        match &self.pin {
            Some(p) => vec![p.fd],
            None => panic!("bwrap workspace is not pinned (start() not run or already disposed)"),
        }
    }

    /// Open the sandbox file `path` for a host-side transfer. /sbx/... lives under hostRoot, /sbx/work/... under the
    /// pinned workspace. Sandbox processes can rewrite those trees at any moment, so there is no check-then-open:
    /// the kernel resolves below the base directory (RESOLVE_BENEATH), never follows a final link, and the copy uses
    /// the descriptor it returns.
    fn open_beneath(&self, path: &str, flags: i32) -> Result<File, String> {
        if path.split('/').any(|c| c == "..") || !path.starts_with("/sbx/") {
            return Err(format!("path outside the sandbox root: {path}"));
        }
        let root_dir;
        let (dir, rel) = match path.strip_prefix("/sbx/work/") {
            Some(rel) if self.workspace_host_path.is_some() => (
                self.pin.as_ref().ok_or("bwrap workspace is not pinned")?.fd,
                rel,
            ),
            _ => {
                root_dir = File::open(&self.host_root).map_err(|e| format!("{e}"))?;
                (root_dir.as_raw_fd(), &path["/sbx/".len()..])
            }
        };
        let rel =
            std::ffi::CString::new(rel).map_err(|_| format!("path contains a NUL byte: {path}"))?;
        let mut how: libc::open_how = unsafe { std::mem::zeroed() };
        // O_NONBLOCK: a FIFO planted at the name must not hang the core.
        how.flags = (flags | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK) as u64;
        how.mode = if flags & libc::O_CREAT != 0 { 0o644 } else { 0 };
        how.resolve = libc::RESOLVE_BENEATH | libc::RESOLVE_NO_MAGICLINKS;
        let fd = unsafe {
            libc::syscall(
                libc::SYS_openat2,
                dir,
                rel.as_ptr(),
                &how as *const libc::open_how,
                std::mem::size_of::<libc::open_how>(),
            )
        };
        if fd < 0 {
            let e = std::io::Error::last_os_error();
            return Err(match e.raw_os_error() {
                Some(libc::EXDEV) | Some(libc::ELOOP) => {
                    format!("path escapes the sandbox root via a symlink: {path}")
                }
                _ => format!("{path}: {e}"),
            });
        }
        let file = unsafe { File::from_raw_fd(fd as i32) };
        if !file.metadata().map_err(|e| format!("{e}"))?.is_file() {
            return Err(format!("not a regular file: {path}"));
        }
        Ok(file)
    }
}

/// Copy between two already-open files, as the result shape of a tier transfer.
fn transfer(mut from: File, mut to: File) -> Result<crate::util::ExecResult, TierErr> {
    std::io::copy(&mut from, &mut to)?;
    Ok(crate::util::ExecResult {
        code: Some(0),
        stdout: String::new(),
        stderr: String::new(),
    })
}

impl SandboxTier for BwrapTier {
    fn name(&self) -> &'static str {
        "bwrap"
    }
    fn id(&self) -> &str {
        &self.id
    }
    fn workdir(&self) -> String {
        "/sbx/work".into()
    }
    fn sandbox_root(&self) -> String {
        "/sbx".into()
    }
    fn isolation(&self) -> &str {
        "bubblewrap: ro /usr,/etc; tmpfs /home + ro toolchains; private /sbx and /tmp; unshared pid/ipc/uts; shared network and kernel"
    }
    fn workspace_host_path(&self) -> Option<&str> {
        self.workspace_host_path.as_deref()
    }
    fn workspace_host_dir(&self) -> Option<String> {
        self.pin.as_ref().and_then(|p| pinned_path(p).ok())
    }
    fn host_root(&self) -> Option<String> {
        Some(self.host_root.to_string_lossy().into_owned())
    }

    fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr> {
        if !Path::new(&self.bwrap).exists() {
            return Err(Box::new(TierUnavailable::new(
                "bwrap",
                "bubblewrap not installed",
            )));
        }
        if !sandbox_agent_bin().exists() {
            return Err(Box::new(TierUnavailable::new(
                "bwrap",
                format!(
                    "sandbox-agent binary missing at {}",
                    sandbox_agent_bin().display()
                ),
            )));
        }
        self.pin_workspace()?;
        for d in ["work", "home", "bin"] {
            std::fs::create_dir_all(self.host_root.join(d))?;
        }
        self.write_env_file(env)
            .map_err(|e| -> TierErr { e.into() })?;
        let link = |target: &str, name: &str| {
            let p = self.host_root.join("bin").join(name);
            if !p.exists() {
                let _ = std::os::unix::fs::symlink(target, &p);
            }
        };
        link(&real_bin(&config::bun_exe()), "bun");
        link(&real_bin(&config::omp_bin()), "omp");
        let probe_cmd = format!(
            "omp --version && node -v && test ! -e {} && echo NO_HOST_OMP_STORE",
            home().join(".omp").display()
        );
        let probe = exec_capture(
            &self.bwrap,
            &self.argv(&["sh".into(), "-c".into(), probe_cmd], &[], None),
            ExecOpts {
                timeout_ms: Some(60_000),
                extra_fds: self.fds(),
                ..Default::default()
            },
        );
        if probe.code != Some(0) || !probe.stdout.contains("NO_HOST_OMP_STORE") {
            return Err(Box::new(TierUnavailable::new(
                "bwrap",
                format!("probe failed: {}", crate::gsd::tail(&probe.stderr, 400)),
            )));
        }
        let port = free_port()?;
        self.agent_url = format!("http://127.0.0.1:{port}");
        let argv = self.argv(
            &[
                "sandbox-agent".into(),
                "server".into(),
                "--host".into(),
                "127.0.0.1".into(),
                "--port".into(),
                port.to_string(),
                "--token".into(),
                self.agent_token.clone(),
                "--no-telemetry".into(),
            ],
            &[],
            Some("/sbx"),
        );
        let agent = StdioProc::spawn(
            &self.bwrap,
            &argv,
            SpawnCfg {
                extra_fds: self.fds(),
                ..Default::default()
            },
        )?;
        // Nothing reads these; dropping the receivers keeps the pipes drained without queueing.
        drop((agent.take_stdout_rx(), agent.take_stderr_rx()));
        let url = format!("{}/v1/health", self.agent_url);
        let token = self.agent_token.clone();
        // On startup failure the agent proc must be killed explicitly: StdioProc has no
        // Drop-kill, and self.agent is only assigned on success (review F-16).
        if let Err(e) = launched_wait(
            &agent,
            "bwrap sandbox-agent",
            Arc::new(move || wait_http(&url, &token, 30_000).map(|_| ())),
            std::time::Duration::from_secs(35),
        ) {
            agent.kill(true);
            return Err(e.into());
        }
        self.agent = Some(agent);
        Ok(())
    }

    fn sandbox_agent(&self) -> (String, String) {
        (self.agent_url.clone(), self.agent_token.clone())
    }

    fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        let a = self.argv(argv, &opts.env, opts.cwd.as_deref());
        let p = StdioProc::spawn(
            &self.bwrap,
            &a,
            SpawnCfg {
                extra_fds: self.fds(),
                ..Default::default()
            },
        )?;
        if let Some(pid) = p.pid {
            let mut children = self.child_pids.lock().unwrap();
            children.retain(OwnedPid::alive);
            children.push(OwnedPid::of(pid));
        }
        Ok(p)
    }

    fn exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, TierErr> {
        let a = self.argv(argv, &opts.env, opts.cwd.as_deref());
        let exec_pids = self.exec_pids.clone();
        let r = exec_capture(
            &self.bwrap,
            &a,
            ExecOpts {
                timeout_ms: Some(opts.timeout_ms.unwrap_or(600_000)),
                input: opts.input.as_ref().map(|s| s.as_bytes().to_vec()),
                extra_fds: self.fds(),
                on_spawn: Some(Box::new(move |pid| {
                    exec_pids.lock().unwrap().push(OwnedPid::of(pid));
                })),
                ..Default::default()
            },
        );
        self.exec_pids.lock().unwrap().retain(OwnedPid::alive);
        Ok(r)
    }

    fn has_upload(&self) -> bool {
        true
    }

    fn upload(&self, local: &str, dest: &str) -> Option<Result<crate::util::ExecResult, TierErr>> {
        Some(File::open(local).map_err(TierErr::from).and_then(|from| {
            transfer(
                from,
                self.open_beneath(dest, libc::O_WRONLY | libc::O_CREAT | libc::O_TRUNC)?,
            )
        }))
    }

    fn download(
        &self,
        path: &str,
        dest_dir: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        let name = Path::new(path).file_name().unwrap_or_default();
        Some(
            self.open_beneath(path, libc::O_RDONLY)
                .map_err(TierErr::from)
                .and_then(|from| transfer(from, File::create(Path::new(dest_dir).join(name))?)),
        )
    }

    fn owned(&self) -> serde_json::Value {
        let live = |pids: &std::sync::Mutex<Vec<OwnedPid>>| {
            pids.lock()
                .unwrap()
                .iter()
                .filter(|p| p.alive())
                .map(|p| p.pid)
                .collect::<Vec<u32>>()
        };
        let execs = live(&self.exec_pids);
        let children = live(&self.child_pids);
        json!({"hostRoot": self.host_root.to_string_lossy(), "sandboxAgentPid": self.agent.as_ref().and_then(|a| a.pid), "children": children, "execs": execs})
    }

    fn dispose(&self) -> Vec<String> {
        let mut pids: Vec<OwnedPid> = Vec::new();
        if let Some(a) = self.agent.as_ref().filter(|a| !a.exited()) {
            pids.extend(a.pid.map(OwnedPid::of));
        }
        pids.extend(self.exec_pids.lock().unwrap().iter().copied());
        pids.extend(self.child_pids.lock().unwrap().iter().copied());
        for pid in &pids {
            pid.signal(libc::SIGTERM);
        }
        if let Some(a) = &self.agent {
            a.kill(false);
        }
        std::thread::sleep(std::time::Duration::from_millis(1500));
        for pid in &pids {
            pid.signal(libc::SIGKILL);
        }
        std::thread::sleep(std::time::Duration::from_millis(300));
        let mut leftovers: Vec<String> = pids
            .iter()
            .filter(|p| p.alive())
            .map(|p| format!("pid {}", p.pid))
            .collect();
        let keep = std::env::var("OMP_SANDBOX_KEEP_WS").is_ok();
        if !keep {
            let _ = std::fs::remove_dir_all(&self.host_root);
        }
        if self.host_root.exists() && !keep {
            leftovers.push(self.host_root.to_string_lossy().into_owned());
        }
        leftovers
    }
}
