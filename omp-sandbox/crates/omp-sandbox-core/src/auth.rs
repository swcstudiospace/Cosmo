//! Host-side omp auth-broker. The ChatGPT/Z.ai logins stay in the host store (~/.omp/agent/agent.db);
//! the broker keeps refresh tokens and hands sandboxed omp short-lived access tokens over loopback.
//! The bearer token is read into memory only; it is never logged, written into the repo, or printed.
//! Port of src/core/auth.ts.
use std::io::Read;
use std::time::{Duration, Instant};

use crate::config::omp_bin;
use crate::util::{exec_capture, ExecOpts, SpawnCfg, StdioProc};

pub fn free_port() -> std::io::Result<u16> {
    let l = std::net::TcpListener::bind("127.0.0.1:0")?;
    let p = l.local_addr()?.port();
    drop(l);
    Ok(p)
}

pub struct AuthBroker {
    pub proc: Option<StdioProc>,
    pub url: String,
    token: String,
}

impl Default for AuthBroker {
    fn default() -> Self {
        AuthBroker { proc: None, url: String::new(), token: String::new() }
    }
}

impl AuthBroker {
    pub fn new() -> AuthBroker {
        AuthBroker::default()
    }

    pub fn env(&self) -> Vec<(String, String)> {
        vec![("OMP_AUTH_BROKER_URL".into(), self.url.clone()), ("OMP_AUTH_BROKER_TOKEN".into(), self.token.clone())]
    }

    pub fn start(&mut self) -> Result<(), String> {
        let bin = omp_bin();
        let r = exec_capture(&bin, &["auth-broker".into(), "token".into()], ExecOpts { timeout_ms: Some(30_000), ..Default::default() });
        let token = r.stdout.trim().to_string();
        if !regex::Regex::new(r"^\S{16,}$").unwrap().is_match(&token) {
            return Err("auth-broker: could not read a bearer token (value not shown)".into());
        }
        self.token = token;
        let port = free_port().map_err(|e| format!("{e}"))?;
        self.url = format!("http://127.0.0.1:{port}");
        let mut proc = StdioProc::spawn(&bin, &["auth-broker".into(), "serve".into(), format!("--bind=127.0.0.1:{port}")], SpawnCfg::default())
            .map_err(|e| format!("auth-broker could not start: {e}"))?;
        let out_rx = proc.take_stdout_rx();
        let err_rx = proc.take_stderr_rx();
        let (tx, rx) = std::sync::mpsc::channel::<String>();
        for rx in [out_rx, err_rx].into_iter().flatten() {
            let tx = tx.clone();
            std::thread::spawn(move || {
                while let Ok(l) = rx.recv() {
                    let _ = tx.send(l);
                }
            });
        }
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            if proc.exited() {
                return Err(format!("auth-broker exited early ({})", proc.exit_code().map(|c| c.to_string()).unwrap_or_default()));
            }
            // (error paths below kill proc before returning — a dropped StdioProc is not
            // killed on drop, so an unstored broker would leak. Review F-15.)
            match rx.recv_timeout(Duration::from_millis(100)) {
                Ok(line) => {
                    if line.contains("auth-broker listening") {
                        break;
                    }
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                    if Instant::now() >= deadline {
                        proc.kill(true);
                        return Err("auth-broker: did not start in 30s".into());
                    }
                }
                Err(_) => {
                    if Instant::now() >= deadline {
                        proc.kill(true);
                        return Err("auth-broker: did not start in 30s".into());
                    }
                }
            }
        }
        self.proc = Some(proc);
        Ok(())
    }

    pub fn stop(&mut self) {
        let p = match self.proc.take() {
            Some(p) => p,
            None => {
                self.token.clear();
                return;
            }
        };
        self.token = String::new();
        // A broker killed by a signal has exitCode null and signalCode set; its exit event has already fired.
        if p.exited() {
            return;
        }
        p.kill(false);
        if !p.wait_exit(Some(Duration::from_secs(5))) {
            p.kill(true);
            p.wait_exit(Some(Duration::from_secs(2)));
        }
        let _ = p;
    }

    pub fn is_running(&self) -> bool {
        self.proc.is_some()
    }
}

/// Read helper retained for parity with freePort callers in tiers.
pub fn read_to_string_limited(r: &mut impl Read, buf: &mut String) -> std::io::Result<usize> {
    r.read_to_string(buf)
}
