//! Auth-broker relay for OpenShell tiers. OpenShell network policy never authorizes loopback
//! destinations, so sandboxed omp cannot dial the host broker on 127.0.0.1. Instead the core runs a
//! tiny TCP relay INSIDE the sandbox (127.0.0.1:<port>, sandbox-local loopback is allowed) over one
//! authenticated `openshell sandbox exec` stdio channel, and the host side pipes each relayed
//! connection to the real broker. No host port is exposed to the sandbox network; the broker bearer
//! token travels only inside the sandbox's 0600 env file, never on argv or in logs.
//!
//! Frames (one per line):  sandbox->host  "O <id>" | "D <id> <b64>" | "C <id>" | "READY <port>"
//!                         host->sandbox  "D <id> <b64>" | "C <id>"
//! Port of src/core/providers/broker-relay.ts.
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::util::StdioProc;
use crate::vm::{base64_decode, base64_encode};

/// Host connections one sandbox may hold open at once: each costs a socket and a thread.
const MAX_CONNECTIONS: usize = 64;

/// Node script run inside the sandbox (`node -e`). Port comes from OMP_SBX_RELAY_PORT.
pub const SANDBOX_RELAY_JS: &str = r#"
const net = require("net"), rl = require("readline");
const port = Number(process.env.OMP_SBX_RELAY_PORT); const socks = new Map(); let n = 0;
const send = (s) => process.stdout.write(s + "\n");
const srv = net.createServer((c) => {
  const id = String(++n); socks.set(id, c); send("O " + id);
  c.on("data", (b) => send("D " + id + " " + b.toString("base64")));
  c.on("close", () => { if (socks.delete(id)) send("C " + id); });
  c.on("error", () => {});
});
srv.listen(port, "127.0.0.1", () => send("READY " + port));
rl.createInterface({ input: process.stdin }).on("line", (l) => {
  const [op, id, b64] = l.split(" "); const c = socks.get(id); if (!c) return;
  if (op === "D") c.write(Buffer.from(b64 || "", "base64"));
  else if (op === "C") { socks.delete(id); c.end(); }
}).on("close", () => process.exit(0));
"#;

#[derive(Default, Clone)]
pub struct RelayStats {
    pub connections: u64,
    pub bytes_in: u64,
    pub bytes_out: u64,
}

pub struct BrokerRelay {
    pub proc: Arc<StdioProc>,
    pub target: (String, u16),
    socks: Arc<Mutex<HashMap<String, Arc<Mutex<TcpStream>>>>>,
    pub stats: Arc<Mutex<RelayStats>>,
}

impl BrokerRelay {
    pub fn new(proc: StdioProc, target: (String, u16)) -> BrokerRelay {
        BrokerRelay {
            proc: Arc::new(proc),
            target,
            socks: Arc::new(Mutex::new(HashMap::new())),
            stats: Arc::new(Mutex::new(RelayStats::default())),
        }
    }

    /// Resolve once the in-sandbox listener reports READY.
    pub fn start(&mut self, timeout_ms: u64) -> Result<(), String> {
        let stdout_rx = self
            .proc
            .take_stdout_rx()
            .ok_or("relay proc has no stdout")?;
        let mut stderr_rx = self.proc.take_stderr_rx();
        let stderr_buf = Arc::new(Mutex::new(String::new()));
        if let Some(rx) = stderr_rx.take() {
            let buf = stderr_buf.clone();
            std::thread::spawn(move || {
                while let Ok(l) = rx.recv() {
                    let mut g = buf.lock().unwrap();
                    g.push_str(&l);
                    if g.len() > 2000 {
                        *g = tail(&g, 2000);
                    }
                }
            });
        }
        let (tx, rx) = std::sync::mpsc::channel::<Result<(), String>>();
        let proc = self.proc.clone();
        let socks = self.socks.clone();
        let stats = self.stats.clone();
        let target = self.target.clone();
        std::thread::spawn(move || {
            let mut ready_sent = false;
            while let Ok(l) = stdout_rx.recv() {
                let parts: Vec<&str> = l.splitn(3, ' ').collect();
                let op = parts.first().copied().unwrap_or("");
                match op {
                    "READY" => {
                        if !ready_sent {
                            ready_sent = true;
                            let _ = tx.send(Ok(()));
                        }
                    }
                    "O" => {
                        let id = parts.get(1).copied().unwrap_or("").to_string();
                        // The reader thread owns a CLONED handle and never takes the
                        // stream mutex: holding it across the blocking read() starved
                        // the 'D' writer and stop() shutdown on idle connections
                        // (review F-13). shutdown() on the stored handle still
                        // interrupts the reader's read on the clone.
                        let room = socks.lock().unwrap().len() < MAX_CONNECTIONS;
                        let conn = room
                            .then(|| {
                                TcpStream::connect((target.0.as_str(), target.1))
                                    .and_then(|s| Ok((s.try_clone()?, s)))
                                    .ok()
                            })
                            .flatten();
                        // Refused or unreachable: close the sandbox side, or its client waits for nothing.
                        let Some((read_half, stream)) = conn else {
                            let _ = proc.write_line(&format!("C {id}"));
                            continue;
                        };
                        stats.lock().unwrap().connections += 1;
                        let stream = Arc::new(Mutex::new(stream));
                        socks.lock().unwrap().insert(id.clone(), stream.clone());
                        let proc2 = proc.clone();
                        let socks2 = socks.clone();
                        let stats2 = stats.clone();
                        std::thread::spawn(move || {
                            let mut read_half = read_half;
                            let mut buf = [0u8; 16384];
                            loop {
                                let n = match read_half.read(&mut buf) {
                                    Ok(0) => break,
                                    Ok(n) => n,
                                    Err(_) => break,
                                };
                                stats2.lock().unwrap().bytes_out += n as u64;
                                let line = format!("D {} {}", id, base64_encode(&buf[..n]));
                                if proc2.write_line(&line).is_err() {
                                    break;
                                }
                            }
                            if socks2.lock().unwrap().remove(&id).is_some() {
                                let _ = proc2.write_line(&format!("C {id}"));
                            }
                        });
                    }
                    "D" => {
                        let id = parts.get(1).copied().unwrap_or("");
                        let b = base64_decode(parts.get(2).copied().unwrap_or(""));
                        stats.lock().unwrap().bytes_in += b.len() as u64;
                        if let Some(s) = socks.lock().unwrap().get(id).cloned() {
                            let mut g = s.lock().unwrap();
                            let _ = g.write_all(&b);
                        }
                    }
                    "C" => {
                        let id = parts.get(1).copied().unwrap_or("");
                        if let Some(s) = socks.lock().unwrap().remove(id) {
                            let g = s.lock().unwrap();
                            let _ = g.shutdown(std::net::Shutdown::Both);
                        }
                    }
                    _ => {}
                }
            }
            if !ready_sent {
                let _ = tx.send(Err("relay stdout closed".into()));
            }
        });
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        loop {
            match rx.recv_timeout(Duration::from_millis(100)) {
                Ok(Ok(())) => return Ok(()),
                Ok(Err(e)) => {
                    let err = stderr_buf.lock().unwrap().clone();
                    return Err(format!("broker relay exited: {e}: {}", tail(&err, 300)));
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                    if self.proc.exited() {
                        let err = stderr_buf.lock().unwrap().clone();
                        return Err(format!(
                            "broker relay exited ({}): {}",
                            self.proc
                                .exit_code()
                                .map(|c| c.to_string())
                                .unwrap_or_default(),
                            tail(&err, 300)
                        ));
                    }
                    if Instant::now() >= deadline {
                        let err = stderr_buf.lock().unwrap().clone();
                        return Err(format!(
                            "broker relay not ready in {timeout_ms}ms: {}",
                            tail(&err, 300)
                        ));
                    }
                }
                Err(_) => return Err("broker relay waiter died".into()),
            }
        }
    }

    pub fn stop(&self) {
        for s in self.socks.lock().unwrap().values() {
            let g = s.lock().unwrap();
            let _ = g.shutdown(std::net::Shutdown::Both);
        }
        self.socks.lock().unwrap().clear();
        self.proc.end_stdin();
        self.proc.kill(false);
    }
}

fn tail(s: &str, n: usize) -> String {
    let chars: Vec<char> = s.chars().collect();
    if chars.len() <= n {
        s.to_string()
    } else {
        chars[chars.len() - n..].iter().collect()
    }
}
