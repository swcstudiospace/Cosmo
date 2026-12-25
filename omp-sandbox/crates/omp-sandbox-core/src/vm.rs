//! agentOS VM boundary — the ONE wrapped-library seam left after the Rust port.
//!
//! vm.ts wrapped `@rivet-dev/agentos-core` / `@rivet-dev/agentos-sandbox` (and their transitive
//! `sandbox-agent` JS client). Those libraries are TypeScript-only: Rivet publishes no Rust crate,
//! no native library and no language-agnostic protocol for agentOS library mode — the VM itself is
//! a JS/Wasm guest runtime hosted by the JS SDK. There is therefore no Rust/native equivalent to
//! port to. The wrapped call is kept behind this thin, named seam: Rust spawns the single small
//! shim `src/vm-shim.mjs` under Node and speaks newline-JSON to it; every other part of the core
//! is Rust. The shim is the only JS file in the core.
//!
//! Shim protocol (one JSON object per line):
//!   in : {"id":n,"op":"boot","baseUrl":..,"token":..,"sandboxRoot":..}
//!        {"id":n,"op":"roundtrip","sandboxRoot":..}   (the tier read-back is done Rust-side)
//!        {"id":n,"op":"mkdir","path":..} | {"id":n,"op":"write_file","path":..,"data_b64":..}
//!        {"id":n,"op":"readdir","path":..} | {"id":n,"op":"exec","command":..}
//!        {"id":n,"op":"dispose"}
//!   out: {"id":n,"ok":true,"result":...} | {"id":n,"ok":false,"error":"..."}
//! Port of src/core/vm.ts (which stays the behavioural reference for the round trip).
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};

use serde_json::{json, Value};

use crate::config::{node_bin, root};
use crate::paths::SeedFs;
use crate::providers::types::SandboxTier;
use crate::util::{SpawnCfg, StdioProc};

pub const SANDBOX_MOUNT: &str = "/mnt/sandbox";

type Slot = Arc<(Mutex<Option<Result<Value, String>>>, Condvar)>;

pub struct Vm {
    proc: Arc<StdioProc>,
    pending: Arc<Mutex<HashMap<u64, Slot>>>,
    seq: AtomicU64,
}

impl Vm {
    fn call(&self, op: &str, mut args: serde_json::Map<String, Value>) -> Result<Value, String> {
        let id = self.seq.fetch_add(1, Ordering::SeqCst) + 1;
        let slot: Slot = Arc::new((Mutex::new(None), Condvar::new()));
        self.pending.lock().unwrap().insert(id, slot.clone());
        args.insert("id".into(), json!(id));
        args.insert("op".into(), json!(op));
        let line = Value::Object(args).to_string();
        if let Err(e) = self.proc.write_line(&line) {
            self.pending.lock().unwrap().remove(&id);
            return Err(format!("vm-shim write: {e}"));
        }
        let (m, cv) = &*slot;
        let mut g = m.lock().unwrap();
        // Every shim call is bounded: a hung op must not wedge `up` forever. The deadline is
        // generous (VM boot is the slowest op); expiry fails the call, never the process.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(300);
        let mut exited_since: Option<std::time::Instant> = None;
        loop {
            if let Some(r) = g.take() {
                return r;
            }
            if std::time::Instant::now() >= deadline {
                self.pending.lock().unwrap().remove(&id);
                return Err(format!("vm-shim call {op} timed out"));
            }
            let (g2, _) = cv
                .wait_timeout(g, std::time::Duration::from_millis(200))
                .unwrap();
            g = g2;
            if self.proc.exited() {
                // The reader thread may still be draining a final reply; give it a short
                // grace, then this call can never be answered — fail it instead of hanging.
                let since = *exited_since.get_or_insert_with(std::time::Instant::now);
                if since.elapsed() > std::time::Duration::from_millis(500) {
                    self.pending.lock().unwrap().remove(&id);
                    return Err("vm-shim exited".into());
                }
            }
        }
    }

    pub fn dispose(&self) {
        let _ = self.call("dispose", serde_json::Map::new());
        self.proc.close(1000);
    }
}

impl SeedFs for Vm {
    fn mkdir(&mut self, p: &str) -> Result<(), String> {
        let mut a = serde_json::Map::new();
        a.insert("path".into(), json!(p));
        self.call("mkdir", a).map(|_| ())
    }
    fn write_file(&mut self, p: &str, data: &[u8]) -> Result<(), String> {
        let mut a = serde_json::Map::new();
        a.insert("path".into(), json!(p));
        a.insert("data_b64".into(), json!(base64_encode(data)));
        self.call("write_file", a).map(|_| ())
    }
}

/// Boot the agentOS VM (via the shim) with the sandbox attached as an external sandbox: the sandbox
/// root is mounted at /mnt/sandbox and `agentos-sandbox` host functions run commands inside the sandbox.
pub fn boot_vm(tier: &dyn SandboxTier) -> Result<(Vm, u64), String> {
    let (base_url, token) = tier.sandbox_agent();
    let shim = root()
        .join("crates")
        .join("omp-sandbox-core")
        .join("src")
        .join("vm-shim.mjs");
    let proc = StdioProc::spawn(
        &node_bin(),
        &[shim.to_string_lossy().into_owned()],
        SpawnCfg {
            cwd: Some(root().to_string_lossy().into_owned()),
            ..Default::default()
        },
    )
    .map_err(|e| format!("vm-shim spawn: {e}"))?;
    let pending: Arc<Mutex<HashMap<u64, Slot>>> = Arc::new(Mutex::new(HashMap::new()));
    if let Some(rx) = proc.take_stdout_rx() {
        let pending = pending.clone();
        std::thread::spawn(move || {
            while let Ok(line) = rx.recv() {
                let v: Value = match serde_json::from_str(&line) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                if let Some(id) = v.get("id").and_then(|x| x.as_u64()) {
                    if let Some(slot) = pending.lock().unwrap().remove(&id) {
                        let (m, cv) = &*slot;
                        let mut g = m.lock().unwrap();
                        *g = Some(if v.get("ok").and_then(|x| x.as_bool()) == Some(true) {
                            Ok(v.get("result").cloned().unwrap_or(Value::Null))
                        } else {
                            Err(v
                                .get("error")
                                .and_then(|x| x.as_str())
                                .unwrap_or("vm-shim error")
                                .to_string())
                        });
                        cv.notify_all();
                    }
                }
            }
        });
    }
    // Not read; dropping the receiver keeps the pipe drained without queueing.
    drop(proc.take_stderr_rx());
    let vm = Vm {
        proc: Arc::new(proc),
        pending,
        seq: AtomicU64::new(0),
    };
    let mut a = serde_json::Map::new();
    a.insert("baseUrl".into(), json!(base_url));
    a.insert("token".into(), json!(token));
    a.insert("sandboxRoot".into(), json!(tier.sandbox_root()));
    // Nothing else holds the shim yet: a failed or timed-out boot must stop node here.
    let r = vm.call("boot", a).inspect_err(|_| vm.proc.close(1000))?;
    let boot_ms = r.get("bootMs").and_then(|x| x.as_u64()).unwrap_or(0);
    Ok((vm, boot_ms))
}

/// Observable round trip: VM writes into the sandbox's PRIVATE home (sandboxRoot/home — /sbx/home on bwrap,
/// /sandbox/home on openshell-podman), the sandbox reads it back, and the VM runs a sandbox command. The probe
/// never touches the workdir: on a mounted tier that IS the host job directory (Greptile #55, core.ts:49).
/// The VM-side calls go through the shim; the tier read-back is Rust, exactly as vm.ts had it tier-side.
pub fn vm_round_trip(vm: &Vm, tier: &dyn SandboxTier) -> Result<Value, String> {
    let marker = format!("agentos->sandbox {}", crate::config::now_ms());
    let mut a = serde_json::Map::new();
    a.insert(
        "path".into(),
        json!(format!("{SANDBOX_MOUNT}/home/.agentos-probe.txt")),
    );
    a.insert("data".into(), json!(marker));
    vm.call("write_file_text", a)?;
    let seen = tier
        .exec(
            &[
                "cat".into(),
                format!("{}/home/.agentos-probe.txt", tier.sandbox_root()),
            ],
            &crate::providers::types::ExecOptsTier {
                timeout_ms: Some(30_000),
                ..Default::default()
            },
        )
        .map_err(|e| e.to_string())?;
    let mut e1 = serde_json::Map::new();
    e1.insert(
        "command".into(),
        json!("agentos-sandbox run-command --command uname --args -n"),
    );
    let via_host_fn = vm.call("exec", e1)?;
    let mut e2 = serde_json::Map::new();
    e2.insert("command".into(), json!(format!("ls {SANDBOX_MOUNT}/home")));
    let ls = vm.call("exec", e2)?;
    let mut e3 = serde_json::Map::new();
    e3.insert("path".into(), json!(format!("{SANDBOX_MOUNT}/home")));
    let api_readdir: Value = match vm.call("readdir", e3) {
        Ok(v) => v,
        Err(e) => json!(format!("error: {}", truncate_str(&e, 200))),
    };
    Ok(json!({
        "vmWrote": marker, "sandboxRead": seen.stdout.trim(), "match": seen.stdout.trim() == marker,
        "hostFnExit": via_host_fn.get("exitCode"), "hostFnStdout": truncate_str(via_host_fn.get("stdout").and_then(|x| x.as_str()).unwrap_or("").trim(), 300),
        "vmLsExit": ls.get("exitCode"), "vmLsSandbox": ls.get("stdout").and_then(|x| x.as_str()).unwrap_or("").trim().split('\n').take(20).collect::<Vec<_>>(),
        "vmLsStderr": truncate_str(ls.get("stderr").and_then(|x| x.as_str()).unwrap_or("").trim(), 200), "apiReaddir": api_readdir,
    }))
}

pub fn truncate_str(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

pub fn base64_encode(data: &[u8]) -> String {
    const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in data.chunks(3) {
        let b = [
            chunk[0],
            *chunk.get(1).unwrap_or(&0),
            *chunk.get(2).unwrap_or(&0),
        ];
        let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 {
            T[(n >> 6) as usize & 63] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            T[n as usize & 63] as char
        } else {
            '='
        });
    }
    out
}

pub fn base64_decode(s: &str) -> Vec<u8> {
    let mut vals = Vec::new();
    for c in s.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => continue,
        };
        vals.push(v);
    }
    let mut out = Vec::new();
    for chunk in vals.chunks(4) {
        let mut n: u32 = 0;
        for (i, v) in chunk.iter().enumerate() {
            n |= (*v as u32) << (18 - 6 * i);
        }
        out.push((n >> 16) as u8);
        if chunk.len() > 2 {
            out.push((n >> 8) as u8);
        }
        if chunk.len() > 3 {
            out.push(n as u8);
        }
    }
    out
}
