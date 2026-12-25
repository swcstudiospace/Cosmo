//! Shared process helpers. Port of src/core/providers/util.ts.
use std::io::Read;
use std::os::fd::AsRawFd;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::config::{base36, now_ms, random_hex};

pub fn rid(p: &str) -> String {
    format!("{}-{}-{}", p, base36(now_ms()), random_hex(3))
}

static REDACT_RES: std::sync::OnceLock<Vec<regex::Regex>> = std::sync::OnceLock::new();
static REDACT_REPL: &[&str] = &[
    "[redacted]",
    "[redacted]",
    "$1 [redacted]",
    "$1$2[redacted]",
    "[redacted]",
    "[redacted]",
];

/// Replace credential-shaped substrings (API keys, JWTs, bearer/`key=value` secrets, long hex/base64 runs) with [redacted].
pub fn redact_secrets(text: &str) -> String {
    let res = REDACT_RES.get_or_init(|| {
        [
            r"\b(sk|pk|rk|ghp|gho|ghs|github_pat|xox[abpr])[-_][A-Za-z0-9_\-]{12,}",
            r"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}(\.[A-Za-z0-9_\-]+)?",
            r"(?i)\b(bearer)\s+[A-Za-z0-9._~+/=\-]{12,}",
            r#"(?i)\b([A-Za-z0-9_]*(?:token|secret|password|passwd|api[_-]?key|apikey)[A-Za-z0-9_]*)(["']?\s*[:=]\s*["']?)[^\s"',;}]{6,}"#,
            r"\b[A-Fa-f0-9]{40,}\b",
            r"\b[A-Za-z0-9+/_\-]{48,}={0,2}",
        ]
        .iter()
        .map(|p| regex::Regex::new(p).unwrap())
        .collect()
    });
    let mut out = text.to_string();
    for (i, re) in res.iter().enumerate() {
        out = re.replace_all(&out, REDACT_REPL[i]).into_owned();
    }
    out
}

#[derive(Debug, Clone, Default)]
pub struct ExecResult {
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

#[derive(Default)]
pub struct ExecOpts {
    pub cwd: Option<String>,
    pub env: Option<Vec<(String, String)>>,
    /// Replace the whole environment (spawn env_clear) — used where TS passed a complete env object.
    pub env_full: bool,
    pub timeout_ms: Option<u64>,
    pub input: Option<Vec<u8>>,
    pub on_spawn: Option<Box<dyn FnOnce(u32) + Send>>,
    /// Extra fds handed to the child as fds 3, 4, ... (e.g. a pinned directory for `bwrap --bind-fd 3`).
    pub extra_fds: Vec<i32>,
    pub detached: bool,
}

pub fn build_command(cmd: &str, args: &[String], opts: &ExecOpts) -> Command {
    let mut c = Command::new(cmd);
    c.args(args);
    if let Some(cwd) = &opts.cwd {
        c.current_dir(cwd);
    }
    if opts.env_full {
        c.env_clear();
        // PATH is needed by children that resolve tools; TS spawn with a full env object inherits
        // the parent's *other* vars only as specified — Node passes exactly the given object.
        // Callers include PATH explicitly when they need it.
    }
    if let Some(env) = &opts.env {
        for (k, v) in env {
            c.env(k, v);
        }
    }
    c.stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        if opts.detached {
            unsafe {
                c.pre_exec(|| {
                    libc::setsid();
                    Ok(())
                });
            }
        }
        if !opts.extra_fds.is_empty() {
            let fds = opts.extra_fds.clone();
            unsafe {
                c.pre_exec(move || {
                    for (i, fd) in fds.iter().enumerate() {
                        let target = 3 + i as i32;
                        // dup2 leaves the copy inheritable; a descriptor already on its target keeps
                        // close-on-exec, so clear it by hand.
                        let done = if *fd == target {
                            libc::fcntl(target, libc::F_SETFD, 0)
                        } else {
                            libc::dup2(*fd, target)
                        };
                        if done < 0 {
                            return Err(std::io::Error::last_os_error());
                        }
                    }
                    Ok(())
                });
            }
        }
    }
    c
}

/// How long output is still collected after the command and its process group are gone.
const DRAIN_GRACE: Duration = Duration::from_secs(2);

/// Read `pipe` to its end (or until `stop`) into `buf`, keeping only the last `keep` bytes once past `max`.
fn capture(
    mut pipe: impl Read + AsRawFd + Send + 'static,
    buf: Arc<Mutex<Vec<u8>>>,
    max: usize,
    keep: usize,
    stop: Arc<AtomicBool>,
    done: std::sync::mpsc::Sender<()>,
) {
    std::thread::spawn(move || {
        let mut chunk = [0u8; 8192];
        loop {
            // Never block in read: a descendant that left the group can hold the pipe open long after the call.
            let mut ready = libc::pollfd {
                fd: pipe.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            let n = unsafe { libc::poll(&mut ready, 1, 100) };
            if stop.load(Ordering::SeqCst) {
                break;
            }
            if n <= 0 {
                continue;
            }
            match pipe.read(&mut chunk) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    let mut g = buf.lock().unwrap();
                    g.extend_from_slice(&chunk[..n]);
                    if g.len() > max {
                        let mut at = g.len() - keep;
                        // Do not start the kept tail inside a UTF-8 character.
                        while at < g.len() && g[at] & 0xC0 == 0x80 {
                            at += 1;
                        }
                        g.drain(..at);
                    }
                }
            }
        }
        let _ = done.send(());
    });
}

/// Whether child `pid` has exited, leaving it unreaped so that its pid (and process group id) stays taken.
fn exited_unreaped(pid: u32) -> std::io::Result<bool> {
    let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
    if unsafe {
        libc::waitid(
            libc::P_PID,
            pid,
            &mut info,
            libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error());
    }
    // With WNOHANG a child that is still running leaves the zeroed struct untouched.
    Ok(unsafe { info.si_pid() } != 0)
}

/// Spawn + capture with the TS caps: stdout keeps the last 2M bytes once past 4M, stderr the last 500k past 1M.
/// The command leads its own process group, which is killed once it exits or times out, so nothing it left
/// behind outlives the call; `timeout_ms` therefore bounds the wall time.
pub fn exec_capture(cmd: &str, args: &[String], mut opts: ExecOpts) -> ExecResult {
    opts.detached = true;
    let mut command = build_command(cmd, args, &opts);
    let mut child = match command.spawn() {
        Ok(ch) => ch,
        Err(e) => {
            return ExecResult {
                code: None,
                stdout: String::new(),
                stderr: format!("{e}"),
            }
        }
    };
    let pid = child.id();
    if let Some(f) = opts.on_spawn {
        f(pid);
    }
    if let Some(mut input) = opts.input {
        if let Some(mut stdin) = child.stdin.take() {
            std::thread::spawn(move || {
                use std::io::Write;
                let _ = stdin.write_all(&input);
                let _ = stdin.flush();
                drop(stdin);
                input.clear();
            });
        }
    } else if let Some(stdin) = child.stdin.take() {
        drop(stdin);
    }
    let out_buf = Arc::new(Mutex::new(Vec::new()));
    let err_buf = Arc::new(Mutex::new(Vec::new()));
    let (done_tx, done_rx) = std::sync::mpsc::channel();
    let stop = Arc::new(AtomicBool::new(false));
    let mut readers = 0;
    if let Some(so) = child.stdout.take() {
        capture(
            so,
            out_buf.clone(),
            4_000_000,
            2_000_000,
            stop.clone(),
            done_tx.clone(),
        );
        readers += 1;
    }
    if let Some(se) = child.stderr.take() {
        capture(
            se,
            err_buf.clone(),
            1_000_000,
            500_000,
            stop.clone(),
            done_tx,
        );
        readers += 1;
    }
    // checked_add: a caller-supplied timeout_ms near u64::MAX must not panic on Instant
    // overflow (run_check input is authenticated-caller-controlled). An unrepresentable
    // deadline is treated as no deadline rather than crashing the core process.
    let deadline = opts
        .timeout_ms
        .filter(|t| *t > 0)
        .and_then(|t| Instant::now().checked_add(Duration::from_millis(t)));
    // Appended after the drain so it follows the command's own last words.
    let mut note = String::new();
    loop {
        match exited_unreaped(pid) {
            Ok(true) => break,
            Ok(false) => {
                if deadline.is_some_and(|d| Instant::now() >= d) {
                    note = format!(
                        "\n[omp-sandbox] timeout after {}ms",
                        opts.timeout_ms.unwrap_or(0)
                    );
                    break;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            Err(e) => {
                note = format!("{e}");
                break;
            }
        }
    }
    // Whatever is left of the group would hold the pipes open. The leader is reaped only afterwards, so its
    // number cannot have been given to an unrelated group yet.
    kill_tree(pid, libc::SIGKILL);
    let code = child.wait().ok().and_then(|s| s.code());
    // Bounded: a descendant that moved to another session can still hold a pipe.
    let until = Instant::now() + DRAIN_GRACE;
    for _ in 0..readers {
        if done_rx
            .recv_timeout(until.saturating_duration_since(Instant::now()))
            .is_err()
        {
            break;
        }
    }
    // A reader still waiting on such a holder ends now and closes its pipe.
    stop.store(true, Ordering::SeqCst);
    let stdout = String::from_utf8_lossy(&out_buf.lock().unwrap()).into_owned();
    let mut stderr = String::from_utf8_lossy(&err_buf.lock().unwrap()).into_owned();
    stderr.push_str(&note);
    ExecResult {
        code,
        stdout,
        stderr,
    }
}

pub fn wait_http(url: &str, token: &str, timeout_ms: u64) -> Result<u16, String> {
    let t0 = Instant::now();
    let mut last = String::new();
    while t0.elapsed() < Duration::from_millis(timeout_ms) {
        match http_get_status(url, token) {
            Ok(status) => {
                if status < 500 {
                    return Ok(status);
                }
                last = format!("HTTP {status}");
            }
            Err(e) => last = e,
        }
        std::thread::sleep(Duration::from_millis(250));
    }
    Err(format!("not reachable: {url} ({last})"))
}

/// Minimal HTTP/1.1 GET over TcpStream (the only HTTP client the core needs: sandbox-agent health checks).
pub fn http_get_status(url: &str, token: &str) -> Result<u16, String> {
    use std::io::{Read, Write};
    let rest = url
        .strip_prefix("http://")
        .ok_or_else(|| format!("unsupported url {url}"))?;
    let (hostport, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    let mut stream = std::net::TcpStream::connect(hostport).map_err(|e| format!("{e}"))?;
    stream.set_read_timeout(Some(Duration::from_secs(5))).ok();
    let req = format!("GET {path} HTTP/1.1\r\nhost: {hostport}\r\nauthorization: Bearer {token}\r\nconnection: close\r\n\r\n");
    stream
        .write_all(req.as_bytes())
        .map_err(|e| format!("{e}"))?;
    let mut buf = String::new();
    stream
        .read_to_string(&mut buf)
        .map_err(|e| format!("{e}"))?;
    buf.split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .ok_or_else(|| "bad http response".to_string())
}

pub fn pid_alive(pid: Option<u32>) -> bool {
    match pid {
        Some(p) if p > 0 => unsafe { libc::kill(p as i32, 0) == 0 },
        _ => false,
    }
}

/// Kernel start time of `pid` (clock ticks since boot, /proc/<pid>/stat field 22); None if the process is gone.
pub fn proc_start_ticks(pid: u32, proc_dir: &str) -> Option<u64> {
    let stat = std::fs::read_to_string(format!("{proc_dir}/{pid}/stat")).ok()?;
    let after = &stat[stat.rfind(')')? + 2..];
    after.split(' ').nth(19).and_then(|s| s.parse().ok())
}

/// A child pid remembered with its start time, so a later signal cannot reach an unrelated process that was
/// given the same number.
#[derive(Debug, Clone, Copy)]
pub struct OwnedPid {
    pub pid: u32,
    start_ticks: Option<u64>,
}

impl OwnedPid {
    pub fn of(pid: u32) -> OwnedPid {
        OwnedPid {
            pid,
            start_ticks: proc_start_ticks(pid, "/proc"),
        }
    }

    pub fn alive(&self) -> bool {
        self.start_ticks.is_some() && proc_start_ticks(self.pid, "/proc") == self.start_ticks
    }

    pub fn signal(&self, signal: i32) {
        if self.alive() {
            unsafe {
                libc::kill(self.pid as i32, signal);
            }
        }
    }
}

/// Signal a whole process group (a child spawned detached leads its own group).
pub fn kill_tree(pid: u32, signal: i32) {
    unsafe {
        if libc::kill(-(pid as i32), signal) != 0 {
            libc::kill(pid as i32, signal);
        }
    }
}

/// Whether any process in the group led by `pid` is still alive.
pub fn group_alive(pid: Option<u32>) -> bool {
    match pid {
        Some(p) if p > 0 => unsafe { libc::kill(-(p as i32), 0) == 0 },
        _ => false,
    }
}

/// Whether the process group `pgid` still holds a process we started, identified by `marker` ("NAME=value") in its
/// environment. Falls back to `group_alive` where /proc is unavailable.
pub fn owns_group(pgid: u32, marker: &str, proc_dir: &str) -> bool {
    let entries = match std::fs::read_dir(proc_dir) {
        Ok(rd) => rd,
        Err(_) => return group_alive(Some(pgid)),
    };
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if !name.chars().all(|c| c.is_ascii_digit()) || name.is_empty() {
            continue;
        }
        let stat = match std::fs::read_to_string(format!("{proc_dir}/{name}/stat")) {
            Ok(s) => s,
            Err(_) => continue,
        };
        let after = match stat.rfind(')') {
            Some(i) => &stat[i + 2..],
            None => continue,
        };
        let fields: Vec<&str> = after.split(' ').collect();
        let pgrp: i64 = fields.get(2).and_then(|s| s.parse().ok()).unwrap_or(-1);
        if pgrp != pgid as i64 {
            continue;
        }
        if let Ok(env) = std::fs::read(format!("{proc_dir}/{name}/environ")) {
            if env.split(|b| *b == 0).any(|kv| kv == marker.as_bytes()) {
                return true;
            }
        }
    }
    false
}

/// Wait for `ready`, but fail as soon as `p` fails to launch or exits first, so a broken binary goes through the
/// caller's normal failed-startup cleanup. In this synchronous port `ready` runs on a thread; a spawn error is
/// reported by the caller before waiting (StdioProc::spawn returns Err), and an early exit is detected by polling.
pub fn launched_wait(
    child: &StdioProc,
    what: &str,
    ready: std::sync::Arc<dyn Fn() -> Result<(), String> + Send + Sync>,
    timeout: Duration,
) -> Result<(), String> {
    let (tx, rx) = std::sync::mpsc::channel();
    // Detached probe thread, NOT a scoped thread: a scope joins its threads before
    // returning, which made the fail-fast paths below (child exited / timeout) still wait
    // for a hung probe to finish on its own schedule. The probe is bounded by its own
    // internal timeout (wait_http), so a detached thread always terminates. (Review F-17.)
    std::thread::spawn(move || {
        let _ = tx.send(ready());
    });
    let t0 = Instant::now();
    loop {
        match rx.try_recv() {
            Ok(r) => return r.map_err(|e| format!("{what}: {e}")),
            Err(std::sync::mpsc::TryRecvError::Empty) => {
                if child.exited() {
                    return Err(format!(
                        "{what} exited during startup ({})",
                        child
                            .exit_code()
                            .map(|c| c.to_string())
                            .unwrap_or_else(|| "signal".into())
                    ));
                }
                if t0.elapsed() > timeout {
                    return Err(format!("{what}: startup timed out"));
                }
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                return Err(format!("{what}: startup waiter died"))
            }
        }
    }
}

// ---------------------------------------------------------------------------
// StdioProc: a long-lived child with piped stdio, the Rust stand-in for
// ChildProcessWithoutNullStreams. stdout/stderr are drained on threads into
// line channels; exit is watched on a thread and shared via an atomic state.
// Drop a receiver you do not read: the pipe is still drained, nothing is queued.
// ---------------------------------------------------------------------------

/// Longest line handed to a consumer; a longer one is discarded whole.
const MAX_LINE: usize = 32 << 20;

fn drain_lines(pipe: Box<dyn Read + Send>, tx: std::sync::mpsc::Sender<String>) {
    use std::io::BufRead;
    let mut reader = std::io::BufReader::new(pipe);
    let mut line = Vec::new();
    // None once the receiver is gone. Reading goes on, so the child never gets EPIPE.
    let mut tx = Some(tx);
    loop {
        line.clear();
        match (&mut reader)
            .take(MAX_LINE as u64)
            .read_until(b'\n', &mut line)
        {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        if line.len() == MAX_LINE && line.last() != Some(&b'\n') {
            if reader.skip_until(b'\n').is_err() {
                break;
            }
            continue;
        }
        while matches!(line.last(), Some(b'\n' | b'\r')) {
            line.pop();
        }
        if let Some(sender) = &tx {
            if sender
                .send(String::from_utf8_lossy(&line).into_owned())
                .is_err()
            {
                tx = None;
            }
        }
    }
}

pub struct StdioProc {
    pub pid: Option<u32>,
    child: Arc<Mutex<Option<Child>>>,
    stdin: Arc<Mutex<Option<std::process::ChildStdin>>>,
    stdout_rx: std::sync::Mutex<Option<std::sync::mpsc::Receiver<String>>>,
    stderr_rx: std::sync::Mutex<Option<std::sync::mpsc::Receiver<String>>>,
    exited: Arc<AtomicBool>,
    exit_code: Arc<Mutex<Option<i32>>>,
    exit_notify: Arc<(Mutex<()>, std::sync::Condvar)>,
    /// Set when a write to stdin failed (EPIPE): the session can no longer be driven.
    pub input_error: Arc<Mutex<Option<String>>>,
}

#[derive(Default)]
pub struct SpawnCfg {
    pub cwd: Option<String>,
    pub env: Option<Vec<(String, String)>>,
    pub env_full: bool,
    pub detached: bool,
    pub extra_fds: Vec<i32>,
}

impl StdioProc {
    pub fn spawn(cmd: &str, args: &[String], cfg: SpawnCfg) -> std::io::Result<StdioProc> {
        let opts = ExecOpts {
            cwd: cfg.cwd.clone(),
            env: cfg.env.clone(),
            env_full: cfg.env_full,
            detached: cfg.detached,
            extra_fds: cfg.extra_fds.clone(),
            ..Default::default()
        };
        let mut command = build_command(cmd, args, &opts);
        let mut child = command.spawn()?;
        let pid = Some(child.id());
        let stdin = Arc::new(Mutex::new(child.stdin.take()));
        let exited = Arc::new(AtomicBool::new(false));
        let exit_code = Arc::new(Mutex::new(None));
        let exit_notify = Arc::new((Mutex::new(()), std::sync::Condvar::new()));
        let line_rx = |pipe: Option<Box<dyn Read + Send>>| {
            let (tx, rx) = std::sync::mpsc::channel::<String>();
            if let Some(p) = pipe {
                std::thread::spawn(move || drain_lines(p, tx));
                Some(rx)
            } else {
                None
            }
        };
        let stdout_rx = line_rx(
            child
                .stdout
                .take()
                .map(|p| Box::new(p) as Box<dyn Read + Send>),
        );
        let stderr_rx = line_rx(
            child
                .stderr
                .take()
                .map(|p| Box::new(p) as Box<dyn Read + Send>),
        );
        let child = Arc::new(Mutex::new(Some(child)));
        {
            let child = child.clone();
            let exited = exited.clone();
            let exit_code = exit_code.clone();
            let exit_notify = exit_notify.clone();
            std::thread::spawn(move || loop {
                let status = {
                    let mut g = child.lock().unwrap();
                    match g.as_mut().map(|c| c.try_wait()) {
                        Some(Ok(Some(s))) => Some(s),
                        Some(Ok(None)) => None,
                        _ => {
                            exited.store(true, Ordering::SeqCst);
                            let (m, cv) = &*exit_notify;
                            let _g = m.lock().unwrap();
                            cv.notify_all();
                            return;
                        }
                    }
                };
                match status {
                    Some(s) => {
                        *exit_code.lock().unwrap() = s.code();
                        exited.store(true, Ordering::SeqCst);
                        let (m, cv) = &*exit_notify;
                        let _g = m.lock().unwrap();
                        cv.notify_all();
                        return;
                    }
                    None => std::thread::sleep(Duration::from_millis(5)),
                }
            });
        }
        Ok(StdioProc {
            pid,
            child,
            stdin,
            stdout_rx: std::sync::Mutex::new(stdout_rx),
            stderr_rx: std::sync::Mutex::new(stderr_rx),
            exited,
            exit_code,
            exit_notify,
            input_error: Arc::new(Mutex::new(None)),
        })
    }

    pub fn exited(&self) -> bool {
        self.exited.load(Ordering::SeqCst)
    }

    pub fn exit_code(&self) -> Option<i32> {
        *self.exit_code.lock().unwrap()
    }

    /// Write one line to stdin; on failure records input_error (EPIPE parity with omp-rpc.ts).
    pub fn write_line(&self, line: &str) -> Result<(), String> {
        use std::io::Write;
        let mut g = self.stdin.lock().unwrap();
        match g.as_mut() {
            Some(stdin) => match stdin
                .write_all(line.as_bytes())
                .and_then(|_| stdin.write_all(b"\n"))
                .and_then(|_| stdin.flush())
            {
                Ok(()) => Ok(()),
                Err(e) => {
                    let msg = format!("{e}");
                    let mut ie = self.input_error.lock().unwrap();
                    if ie.is_none() {
                        *ie = Some(msg.clone());
                    }
                    Err(msg)
                }
            },
            None => Err("stdin closed".to_string()),
        }
    }

    pub fn end_stdin(&self) {
        let mut g = self.stdin.lock().unwrap();
        *g = None;
    }

    pub fn kill(&self, sigkill: bool) {
        // Once reaped the number may belong to someone else. The child is only reaped under this lock, so it
        // stays ours until the signal is sent; `exited` is published too late to decide that.
        let mut child = self.child.lock().unwrap();
        if let Some(c) = child.as_mut() {
            if matches!(c.try_wait(), Ok(None)) {
                unsafe {
                    libc::kill(
                        c.id() as i32,
                        if sigkill {
                            libc::SIGKILL
                        } else {
                            libc::SIGTERM
                        },
                    );
                }
            }
        }
    }

    pub fn wait_exit(&self, timeout: Option<Duration>) -> bool {
        let (m, cv) = &*self.exit_notify;
        let mut g = m.lock().unwrap();
        let deadline = timeout.and_then(|t| Instant::now().checked_add(t));
        loop {
            if self.exited() {
                return true;
            }
            let wait = match deadline {
                Some(d) => {
                    let now = Instant::now();
                    if now >= d {
                        return self.exited();
                    }
                    d - now
                }
                None => Duration::from_millis(50),
            };
            let (g2, _) = cv.wait_timeout(g, wait).unwrap();
            g = g2;
        }
    }

    /// Spawn with stdout AND stderr redirected to `file` (a log), stdin piped.
    /// Used for the long-lived shared services (podman system service, openshell-gateway)
    /// and the in-sandbox sandbox-agent whose output goes to its log file.
    pub fn spawn_with_stdout_file(
        cmd: &str,
        args: &[String],
        file: std::fs::File,
    ) -> std::io::Result<StdioProc> {
        Self::spawn_redirect(cmd, args, SpawnCfg::default(), file, true)
    }

    pub fn spawn_redirect(
        cmd: &str,
        args: &[String],
        cfg: SpawnCfg,
        file: std::fs::File,
        stdin_piped: bool,
    ) -> std::io::Result<StdioProc> {
        let mut command = Command::new(cmd);
        command.args(args);
        if let Some(cwd) = &cfg.cwd {
            command.current_dir(cwd);
        }
        if cfg.env_full {
            command.env_clear();
        }
        if let Some(env) = &cfg.env {
            for (k, v) in env {
                command.env(k, v);
            }
        }
        if stdin_piped {
            command.stdin(Stdio::piped());
        } else {
            command.stdin(Stdio::null());
        }
        let file2 = file.try_clone()?;
        command.stdout(Stdio::from(file)).stderr(Stdio::from(file2));
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            if cfg.detached {
                unsafe {
                    command.pre_exec(|| {
                        libc::setsid();
                        Ok(())
                    });
                }
            }
        }
        let mut child = command.spawn()?;
        let pid = Some(child.id());
        let stdin = Arc::new(Mutex::new(child.stdin.take()));
        let exited = Arc::new(AtomicBool::new(false));
        let exit_code = Arc::new(Mutex::new(None));
        let exit_notify = Arc::new((Mutex::new(()), std::sync::Condvar::new()));
        let child = Arc::new(Mutex::new(Some(child)));
        {
            let child = child.clone();
            let exited = exited.clone();
            let exit_code = exit_code.clone();
            let exit_notify = exit_notify.clone();
            std::thread::spawn(move || loop {
                let status = {
                    let mut g = child.lock().unwrap();
                    match g.as_mut().map(|c| c.try_wait()) {
                        Some(Ok(Some(s))) => Some(s),
                        Some(Ok(None)) => None,
                        _ => {
                            exited.store(true, Ordering::SeqCst);
                            let (m, cv) = &*exit_notify;
                            let _g = m.lock().unwrap();
                            cv.notify_all();
                            return;
                        }
                    }
                };
                match status {
                    Some(s) => {
                        *exit_code.lock().unwrap() = s.code();
                        exited.store(true, Ordering::SeqCst);
                        let (m, cv) = &*exit_notify;
                        let _g = m.lock().unwrap();
                        cv.notify_all();
                        return;
                    }
                    None => std::thread::sleep(Duration::from_millis(5)),
                }
            });
        }
        Ok(StdioProc {
            pid,
            child,
            stdin,
            stdout_rx: std::sync::Mutex::new(None),
            stderr_rx: std::sync::Mutex::new(None),
            exited,
            exit_code,
            exit_notify,
            input_error: Arc::new(Mutex::new(None)),
        })
    }

    pub fn take_stdout_rx(&self) -> Option<std::sync::mpsc::Receiver<String>> {
        self.stdout_rx.lock().unwrap().take()
    }

    pub fn take_stderr_rx(&self) -> Option<std::sync::mpsc::Receiver<String>> {
        self.stderr_rx.lock().unwrap().take()
    }

    /// Close stdin, wait grace, SIGTERM, wait grace*2 total, SIGKILL (omp-rpc close parity).
    pub fn close(&self, grace_ms: u64) {
        if self.exited() {
            return;
        }
        self.end_stdin();
        if self.wait_exit(Some(Duration::from_millis(grace_ms))) {
            return;
        }
        self.kill(false);
        if self.wait_exit(Some(Duration::from_millis(grace_ms))) {
            return;
        }
        self.kill(true);
        self.wait_exit(Some(Duration::from_millis(2000)));
    }
}
