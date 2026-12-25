//! The core: auth-broker -> sandbox tier -> agentOS VM -> GSD-Core -> omp RPC stages.
//! Port of src/core/core.ts.
//!
//! Concurrency shape: the TS core is a single async object; here Core sits behind
//! Arc<Mutex<Core>> (the server loop / CLI / tests), the tier behind its own
//! Arc<Mutex<Box<dyn SandboxTier>>> so stage-drive threads can spawn and settle omp
//! sessions without holding the Core lock while a prompt runs, and unsolicited events
//! go through a shared EventBus whose secret list mirrors the TS core's #secrets.
use std::collections::HashMap;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use crate::attest::mock_attestation;
use crate::auth::AuthBroker;
use crate::config::{self, aedt, stage_route, MAGIC};
use crate::gsd::{ensure_gsd, tail};
use crate::omp_rpc::{AnswerInput, OmpRpcClient, PendingQuestion, StaleAnswerError};
use crate::paths::{allowed_dir, copy_seed, pin_dir, PathRefused};
use crate::providers::tiers::start_tier;
use crate::providers::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierOptions};
use crate::repo::{
    sandbox_home, sandbox_path, seed_ref, SeedRepo, CHECK_BINS, CHECK_TIMEOUT_MS,
    REPO_SEED_SCRIPT as repo_seed_script,
};
use crate::util::{exec_capture, redact_secrets, rid, ExecOpts};
use crate::vm::{boot_vm, vm_round_trip, Vm, SANDBOX_MOUNT};

pub const VERSIONS_OMP: &str = crate::config::OMP_VERSION;
pub const STAGE_MODELS_PLAN: (&str, &str) = ("openai-codex/gpt-6.1-sol", "zai/glm-5.3");
pub const STAGE_MODELS_EXECUTE: (&str, &str) = ("openai-codex/gpt-6-luna", "zai/glm-5.3-flash");

/// Shared without a lock: a long exec must not block status, abort or teardown.
pub type TierArc = Arc<dyn SandboxTier + Send>;

/// How long down() waits for calls whose sandbox processes it has just stopped.
const DRAIN_TIMEOUT: Duration = Duration::from_secs(10);
/// Largest file sent over exec stdin (tiers without an upload channel); it is held in memory twice.
const MAX_STDIN_COPY: u64 = 128 << 20;

/// A bundle or tarball on its way into the sandbox, removed once dropped.
struct Artifact(PathBuf);

impl Drop for Artifact {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// Create `dir` if needed and make it owner-only.
fn private_dir(dir: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))
}

/// STATE/seeds, owner-only: it holds repository bundles and reference files.
fn seeds_dir() -> std::io::Result<PathBuf> {
    let dir = config::state().join("seeds");
    private_dir(&dir)?;
    Ok(dir)
}

/// Run `cmd -C <dir> <args>` on the allowlist-resolved host folder `dir`, entered through a pinned descriptor:
/// another job may swap the folder for a link after the check, and the name must not be followed then.
fn exec_in_checked_dir(
    cmd: &str,
    dir: &str,
    what: &str,
    args: &[String],
) -> Result<crate::util::ExecResult, PathRefused> {
    let pin = pin_dir(dir, what)?;
    // The pinned folder is the child's fd 3.
    let mut argv = vec!["-C".to_string(), "/proc/self/fd/3".to_string()];
    argv.extend_from_slice(args);
    Ok(exec_capture(
        cmd,
        &argv,
        ExecOpts {
            timeout_ms: Some(300_000),
            extra_fds: vec![pin.fd],
            ..Default::default()
        },
    ))
}

/// Unsolicited core events (question / stage_done / fallback), scrubbed of the exact
/// secret values handed to the sandbox before they reach any listener.
pub struct EventBus {
    cbs: Mutex<Vec<Arc<dyn Fn(Value) + Send + Sync>>>,
    secrets: Mutex<Vec<String>>,
}

impl EventBus {
    pub fn new() -> Arc<EventBus> {
        Arc::new(EventBus {
            cbs: Mutex::new(Vec::new()),
            secrets: Mutex::new(Vec::new()),
        })
    }
    pub fn on(&self, cb: Arc<dyn Fn(Value) + Send + Sync>) {
        self.cbs.lock().unwrap().push(cb);
    }
    pub fn set_secrets(&self, secrets: Vec<String>) {
        *self.secrets.lock().unwrap() = secrets;
    }
    pub fn emit(&self, body: Value) {
        let scrubbed = scrub_deep(&self.secrets.lock().unwrap(), &body);
        // Snapshot and drop the lock before invoking: callbacks take the Core mutex
        // (the CLI's question handler does), while emit itself is called with the Core
        // mutex held — holding cbs across the calls is a lock-order inversion. (F-27.)
        let cbs: Vec<Arc<dyn Fn(Value) + Send + Sync>> = self.cbs.lock().unwrap().clone();
        for cb in cbs.iter() {
            cb(scrubbed.clone());
        }
    }
}

fn scrub_exact(secrets: &[String], text: &str) -> String {
    let mut out = text.to_string();
    for v in secrets {
        out = out.replace(v.as_str(), "[redacted]");
    }
    out
}

fn scrub_deep(secrets: &[String], value: &Value) -> Value {
    match value {
        Value::String(s) => Value::String(scrub_exact(secrets, s)),
        Value::Array(a) => Value::Array(a.iter().map(|x| scrub_deep(secrets, x)).collect()),
        Value::Object(o) => Value::Object(
            o.iter()
                .map(|(k, v)| (k.clone(), scrub_deep(secrets, v)))
                .collect(),
        ),
        _ => value.clone(),
    }
}

#[derive(Debug, Clone)]
pub struct UpOpts {
    pub tiers: Option<Vec<String>>,
    pub seed: Option<String>,
    pub workspace_host_path: Option<String>,
    pub seed_repo: Option<SeedRepo>,
    pub py_deps: Option<String>,
    pub stage: Vec<(String, String)>,
    /// Set when the request carried a malformed tiers/stage entry. The TS core refused such
    /// requests (stage_dir / validateTiers threw); silently narrowing them via filter_map
    /// changed the shape of the work without an error, so from_json records the refusal here
    /// and up() returns it before doing anything.
    pub invalid: Option<String>,
}

impl UpOpts {
    pub fn from_json(a: &Value) -> UpOpts {
        let mut invalid: Option<String> = None;
        let tiers = match a.get("tiers") {
            None => None,
            Some(Value::Array(arr)) => {
                let mut out = Vec::new();
                for x in arr {
                    match x.as_str() {
                        Some(s) => out.push(s.to_string()),
                        None => {
                            invalid = Some(format!("tiers entries must be strings, got {x}"));
                            break;
                        }
                    }
                }
                Some(out)
            }
            Some(other) => {
                invalid = Some(format!("tiers must be an array of strings, got {other}"));
                None
            }
        };
        let mut stage: Vec<(String, String)> = Vec::new();
        match a.get("stage") {
            None => {}
            Some(Value::Array(arr)) => {
                for x in arr {
                    match (
                        x.get("from").and_then(|v| v.as_str()),
                        x.get("to").and_then(|v| v.as_str()),
                    ) {
                        (Some(f), Some(t)) => stage.push((f.to_string(), t.to_string())),
                        _ => {
                            invalid =
                                Some(format!("stage entries must carry string from/to, got {x}"));
                            break;
                        }
                    }
                }
            }
            Some(other) => invalid = Some(format!("stage must be an array, got {other}")),
        }
        // seed / workspace_host_path / py_deps: present-but-non-string is a refusal too,
        // not a silent drop to None (F-25, same rule as tiers/stage above).
        let str_field = |name: &str, invalid: &mut Option<String>| -> Option<String> {
            match a.get(name) {
                None | Some(Value::Null) => None,
                Some(Value::String(s)) => Some(s.clone()),
                Some(other) => {
                    if invalid.is_none() {
                        *invalid = Some(format!("{name} must be a string, got {other}"));
                    }
                    None
                }
            }
        };
        let seed = str_field("seed", &mut invalid);
        let workspace_host_path = str_field("workspace_host_path", &mut invalid);
        let py_deps = str_field("py_deps", &mut invalid);
        UpOpts {
            tiers,
            seed,
            workspace_host_path,
            seed_repo: a.get("seed_repo").map(SeedRepo::from_json),
            py_deps,
            stage,
            invalid,
        }
    }
}

const PASS_ENV_NAME: &str = r"^(ZAI|ZHIPU|OPENROUTER)_API_KEY$";

/// Opt-in env passthrough: OMP_SANDBOX_PASS_ENV names allowlisted host *_API_KEY vars whose values go into the sandbox's
/// 0600 env file over exec stdin. Only names are ever recorded; values never reach argv, logs or receipts.
pub fn pass_env(src: &HashMap<String, String>) -> (Vec<String>, Vec<(String, String)>) {
    let re = regex::Regex::new(PASS_ENV_NAME).unwrap();
    let names: Vec<String> = src
        .get("OMP_SANDBOX_PASS_ENV")
        .map(|v| {
            v.split(',')
                .map(|n| n.trim().to_string())
                .filter(|n| re.is_match(n) && src.get(n).map(|v| !v.is_empty()).unwrap_or(false))
                .collect()
        })
        .unwrap_or_default();
    let env: Vec<(String, String)> = names
        .iter()
        .map(|n| (n.clone(), src.get(n).cloned().unwrap_or_default()))
        .collect();
    (names, env)
}

pub fn pass_env_process() -> (Vec<String>, Vec<(String, String)>) {
    pass_env(&std::env::vars().collect())
}

pub const TERMINAL: [&str; 3] = ["completed", "failed", "aborted"];

pub struct StageRec {
    pub id: String,
    pub stage: String,
    pub plan: String,
    pub fallback_model: Option<String>,
    pub command: String,
    pub model_requested: String,
    pub status: String,
    pub client: Option<Arc<OmpRpcClient>>,
    pub started_at: String,
    pub ended_at: Option<String>,
    pub error: Option<String>,
    pub fallback_from: Option<String>,
    pub questions: Vec<QuestionRec>,
    pub last_text: String,
    pub settled: bool,
    pub done: Arc<(Mutex<bool>, Condvar)>,
}

#[derive(Clone)]
pub struct QuestionRec {
    pub request_id: String,
    pub asked: String,
    pub answered: Option<AnswerInput>,
    pub answered_at: Option<String>,
    pub method: String,
}

pub struct DownReport {
    pub leftovers: Vec<String>,
    pub owned_before: Option<Value>,
    pub broker_stopped: bool,
    pub attestation: String,
}

impl DownReport {
    pub fn to_json(&self) -> Value {
        json!({"leftovers": self.leftovers, "ownedBefore": self.owned_before, "brokerStopped": self.broker_stopped, "attestation": self.attestation})
    }
}

pub struct Core {
    pub broker: AuthBroker,
    pub tier: Option<TierArc>,
    pub skipped: Vec<Value>,
    pub vm: Option<Vm>,
    pub attestation: Option<Value>,
    /// Who reached the core: set per request by the Anda access layer ({via:"anda", caller:<principal>}).
    pub access: Option<Value>,
    pub up_: Value,
    pub stages: HashMap<String, Arc<Mutex<StageRec>>>,
    receipts_dir: PathBuf,
    /// Set when `up` seeded a real repo (seed_repo): host path, ref, and the sandbox-side base commit.
    pub repo: Option<(String, String, String)>,
    ready: bool,
    stopping: bool,
    /// Set by shutdown(): the process is exiting, nothing may be started again.
    closed: bool,
    /// Held across a whole up or teardown, so the two never overlap; the Core lock is not.
    lifecycle: Arc<Mutex<()>>,
    /// The "run_check" or "export" using the workdir, at most one at a time.
    workdir_user: Option<&'static str>,
    pydeps: Option<String>,
    unsettled: Option<String>,
    pub events: Arc<EventBus>,
}

impl Default for Core {
    fn default() -> Self {
        Core::new()
    }
}

impl Core {
    pub fn new() -> Core {
        Core {
            broker: AuthBroker::new(),
            tier: None,
            skipped: Vec::new(),
            vm: None,
            attestation: None,
            access: None,
            up_: Value::Null,
            stages: HashMap::new(),
            receipts_dir: config::state().join("receipts"),
            repo: None,
            ready: false,
            stopping: false,
            closed: false,
            lifecycle: Arc::new(Mutex::new(())),
            workdir_user: None,
            pydeps: None,
            unsettled: None,
            events: EventBus::new(),
        }
    }

    pub fn shared() -> Arc<Mutex<Core>> {
        Arc::new(Mutex::new(Core::new()))
    }

    fn secrets(&self) -> Vec<String> {
        self.events.secrets.lock().unwrap().clone()
    }

    fn set_secrets(&self, secrets: Vec<String>) {
        self.events.set_secrets(secrets);
    }

    /// Exact secret values first (they may not look like credentials), then credential-shaped text.
    fn scrub(&self, text: &str) -> String {
        redact_secrets(&scrub_exact(&self.secrets(), text))
    }

    fn scrub_exact(&self, text: &str) -> String {
        scrub_exact(&self.secrets(), text)
    }

    fn emit_event(&self, body: Value) {
        self.events.emit(body);
    }

    fn receipt(&self, name: &str, body: &Value) -> Result<PathBuf, String> {
        // Receipts carry scrubbed-but-sensitive run detail: create them 0600 from the first
        // byte (the TS core created with mode 0o600; creating with default permissions and
        // chmodding after the write leaves a world-readable window), and surface write
        // failures to the caller — the TS write threw, so a failed receipt was never
        // indistinguishable from success.
        use std::os::unix::fs::OpenOptionsExt;
        std::fs::create_dir_all(&self.receipts_dir).map_err(|e| format!("receipt dir: {e}"))?;
        let _ =
            std::fs::set_permissions(&self.receipts_dir, std::fs::Permissions::from_mode(0o700));
        let p = self.receipts_dir.join(format!("{name}.json"));
        let mut obj = body.as_object().cloned().unwrap_or_default();
        obj.insert("access".into(), self.access.clone().unwrap_or(Value::Null));
        obj.insert("attestation".into(), json!("mock"));
        obj.insert(
            "tee".into(),
            json!("none: mock attestation, no TEE hardware on this host"),
        );
        obj.insert("writtenAt".into(), json!(aedt()));
        let text = serde_json::to_string_pretty(&Value::Object(obj)).unwrap();
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&p)
            .map_err(|e| format!("receipt {}: {e}", p.display()))?;
        f.write_all(text.as_bytes())
            .map_err(|e| format!("receipt {}: {e}", p.display()))?;
        // Tighten a pre-existing receipt created before this fix (mode applies at create only).
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o600))
            .map_err(|e| format!("receipt {}: {e}", p.display()))?;
        Ok(p)
    }

    fn tier_arc(&self) -> Option<TierArc> {
        self.tier.clone()
    }

    /// A private Core over the same tier, events and receipts, for work that must not hold the shared lock.
    fn detached(&self) -> Core {
        let mut c = Core::new();
        c.tier = self.tier.clone();
        c.events = self.events.clone();
        c.access = self.access.clone();
        c.repo = self.repo.clone();
        c.pydeps = self.pydeps.clone();
        c.receipts_dir = self.receipts_dir.clone();
        c
    }

    /// Bring the sandbox up once. A failed startup tears down everything it acquired (broker, tier,
    /// VM) so the next `up` retries from scratch. Ready only after every check passed.
    /// The startup runs on a private Core and is moved into the shared one when it succeeds, so the
    /// shared lock stays free meanwhile.
    pub fn up_shared(
        core: &Arc<Mutex<Core>>,
        opts: &UpOpts,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        if let Some(e) = &opts.invalid {
            return Err(e.clone().into());
        }
        let lifecycle = core.lock().unwrap().lifecycle.clone();
        let _turn = lifecycle.lock().unwrap_or_else(|e| e.into_inner());
        let mut starting = {
            let g = core.lock().unwrap();
            if g.stopping || g.closed {
                return Err("shutting down; call up again after down finishes".into());
            }
            if g.ready {
                return Ok(g.up_.clone());
            }
            g.detached()
        };
        let up = starting.do_up(opts)?;
        let mut g = core.lock().unwrap();
        g.broker = starting.broker;
        g.tier = starting.tier;
        g.vm = starting.vm;
        g.skipped = starting.skipped;
        g.attestation = starting.attestation;
        g.up_ = starting.up_;
        g.repo = starting.repo;
        g.pydeps = starting.pydeps;
        g.ready = true;
        Ok(up)
    }

    fn do_up(&mut self, opts: &UpOpts) -> Result<Value, Box<dyn std::error::Error>> {
        let given = [
            opts.seed.is_some(),
            opts.workspace_host_path.is_some(),
            opts.seed_repo.is_some(),
        ]
        .iter()
        .filter(|x| **x)
        .count();
        if given > 1 {
            return Err(Box::new(PathRefused(
                "seed, seed_repo and workspace_host_path are mutually exclusive".into(),
            )));
        }
        let seed_repo = match &opts.seed_repo {
            Some(s) => {
                let mut s = s.clone();
                s.path = allowed_dir(
                    &json!(s.path),
                    &crate::paths::workspace_roots(),
                    "seed_repo.path",
                )?;
                Some(s)
            }
            None => None,
        };
        let workspace = match &opts.workspace_host_path {
            Some(w) => Some(allowed_dir(
                &json!(w),
                &crate::paths::workspace_roots(),
                "workspace_host_path",
            )?),
            None => None,
        };
        let seed_src = match &opts.seed {
            Some(s) => Some(allowed_dir(&json!(s), &crate::paths::seed_roots(), "seed")?),
            None => None,
        };
        let _ = std::fs::create_dir_all(&self.receipts_dir);
        let _ =
            std::fs::set_permissions(&self.receipts_dir, std::fs::Permissions::from_mode(0o700));
        // A panic must reach the teardown below too: nothing else holds what this startup has acquired.
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<Value, Box<dyn std::error::Error>> {
            self.broker.start().map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            let (passed_names, passed_env) = pass_env_process();
            let mut tier_env = self.broker.env();
            tier_env.extend(passed_env);
            self.set_secrets(tier_env.iter().map(|(_, v)| v.clone()).filter(|v| v.len() >= 8).collect());
            let (tier, skipped) = start_tier(&tier_env, opts.tiers.clone(), &TierOptions { workspace_host_path: workspace.clone() }).map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            let tier: TierArc = Arc::from(tier);
            self.tier = Some(tier.clone());
            self.skipped = skipped;
            let (vm, boot_ms) = boot_vm(tier.as_ref()).map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            self.vm = Some(vm);
            let round_trip = vm_round_trip(self.vm.as_ref().unwrap(), tier.as_ref()).map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            if round_trip.get("match").and_then(|x| x.as_bool()) != Some(true) || round_trip.get("hostFnExit").and_then(|x| x.as_i64()) != Some(0) {
                return Err(format!(
                    "agentOS VM <-> sandbox round trip failed (match={}, hostFnExit={})",
                    round_trip.get("match").cloned().unwrap_or(Value::Null),
                    round_trip.get("hostFnExit").cloned().unwrap_or(Value::Null)
                )
                .into());
            }
            let gsd = ensure_gsd(tier.as_ref()).map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            let seeded = if let Some(s) = &seed_repo {
                Some(self.seed_repo_impl(s)?)
            } else if let Some(src) = &seed_src {
                Some(self.seed_impl(src)?)
            } else {
                None
            };
            if let Some(s) = &seeded {
                if let Some(g) = s.get("gitExit") {
                    if g.as_i64() != Some(0) {
                        return Err(format!("seeding failed: git exit {}", g).into());
                    }
                }
            }
            let py_deps = match &opts.py_deps {
                Some(d) => Some(self.stage_py_deps(d)?),
                None => None,
            };
            let mut staged = Vec::new();
            for (from, to) in &opts.stage {
                staged.push(self.stage_dir(from, to)?);
            }
            let probe = self.probe_omp()?;
            let (tier_name, tier_isolation, tier_id, workdir) = (tier.name().to_string(), tier.isolation().to_string(), tier.id().to_string(), tier.workdir());
            self.attestation = Some(mock_attestation(&tier_name, json!({"isolation": tier_isolation})));
            self.up_ = json!({
                "tier": tier_name, "isolation": tier_isolation, "skippedTiers": self.skipped, "passedEnv": passed_names,
                "agentosBootMs": boot_ms, "roundTrip": round_trip, "gsd": gsd, "seeded": seeded, "pyDeps": py_deps, "staged": staged,
                "workspace": workspace.as_ref().map(|w| json!({"hostPath": w, "sandboxPath": workdir, "mode": "bind-rw"})),
                "omp": probe, "attestation": "mock", "attestationDoc": self.attestation,
            });
            self.ready = true;
            let up = self.up_.clone();
            self.receipt(&format!("up-{tier_id}"), &up)?;
            Ok(up)
        }))
        .unwrap_or_else(|_| Err("up panicked (see stderr)".into()));
        match result {
            Ok(v) => Ok(v),
            Err(e) => {
                let (leftovers, _) = self.teardown();
                if !leftovers.is_empty() {
                    return Err(format!("{e} [leftovers: {}]", leftovers.join("; ")).into());
                }
                Err(e)
            }
        }
    }

    /// Test seam: treat an already-started tier as up (no broker, VM or probes). Not reachable over the API.
    /// With `seed`, mirrors #up's seeding sequence — the allowedDir(seed_repo.path, WORKSPACE_ROOTS) pre-check, then
    /// seed_repo / stage_py_deps / stage_dir.
    pub fn attach_tier_for_tests(
        &mut self,
        tier: Box<dyn SandboxTier + Send>,
        seed: Option<&UpOpts>,
        secrets: Vec<String>,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let name = tier.name().to_string();
        self.tier = Some(Arc::from(tier));
        self.ready = true;
        self.up_ = json!({"tier": name});
        self.set_secrets(secrets);
        if seed.is_none() {
            return Ok(self.up_.clone());
        }
        let seed = seed.unwrap();
        let seed_repo = match &seed.seed_repo {
            Some(s) => {
                let mut s = s.clone();
                s.path = allowed_dir(
                    &json!(s.path),
                    &crate::paths::workspace_roots(),
                    "seed_repo.path",
                )?;
                Some(s)
            }
            None => None,
        };
        let seeded = match &seed_repo {
            Some(s) => Some(self.seed_repo_impl(s)?),
            None => None,
        };
        let py_deps = match &seed.py_deps {
            Some(d) => Some(self.stage_py_deps(d)?),
            None => None,
        };
        let mut staged = Vec::new();
        for (from, to) in &seed.stage {
            staged.push(self.stage_dir(from, to)?);
        }
        self.up_ = json!({"tier": name, "seeded": seeded, "pyDeps": py_deps, "staged": staged});
        Ok(self.up_.clone())
    }

    fn tier_exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, Box<dyn std::error::Error>> {
        let t = self.tier_arc().ok_or("not up")?;
        t.exec(argv, opts)
            .map_err(|e| -> Box<dyn std::error::Error> { format!("{e}").into() })
    }

    /// Copy a fixture project (already allowlist-resolved) into the sandbox workdir THROUGH the agentOS VM mount as raw bytes, then git-init it inside the sandbox.
    fn seed_impl(&mut self, src: &str) -> Result<Value, Box<dyn std::error::Error>> {
        let t = self.tier_arc().ok_or("not up")?;
        let (workdir, sandbox_root) = (t.workdir(), t.sandbox_root());
        let rel = workdir[sandbox_root.len()..]
            .trim_start_matches('/')
            .to_string();
        let out = {
            let vm = self.vm.as_mut().unwrap();
            copy_seed(src, &format!("{SANDBOX_MOUNT}/{rel}"), vm)?
        };
        let g = self.tier_exec(
            &["sh".into(), "-c".into(), "git init -q && git add -A && git -c user.name=omp-sandbox -c user.email=omp-sandbox@local commit -qm 'seed: disposable e2e fixture' && git log --oneline | head -1".into()],
            &ExecOptsTier { timeout_ms: Some(60_000), ..Default::default() },
        )?;
        Ok(
            json!({"fixture": src, "files": out.get("files"), "bytes": out.get("bytes"), "skipped": out.get("skipped"), "viaVm": true, "git": g.stdout.trim(), "gitExit": g.code}),
        )
    }

    /// Seed a real git repo: host `git bundle` -> base64 over the authenticated exec stdin -> fetch + checkout in the sandbox workdir.
    /// Nothing on the host is mounted; the sandbox only ever sees this one ref.
    fn seed_repo_impl(&mut self, s: &SeedRepo) -> Result<Value, Box<dyn std::error::Error>> {
        if s.path.is_empty() || s.ref_.is_empty() {
            return Err("seed_repo needs {path, ref}".into());
        }
        let ref_ = seed_ref(&s.ref_).map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
        let t = self.tier_arc().ok_or("not up")?;
        let (tier_id, sandbox_root) = (t.id().to_string(), t.sandbox_root());
        let home = sandbox_home(&sandbox_root);
        let bundle = seeds_dir()?.join(format!("{tier_id}.bundle"));
        let _cleanup = Artifact(bundle.clone());
        let b = exec_in_checked_dir(
            "git",
            &s.path,
            "seed_repo.path",
            &[
                "bundle".into(),
                "create".into(),
                bundle.to_string_lossy().into_owned(),
                ref_.clone(),
            ],
        )?;
        if b.code != Some(0) {
            return Err(format!("git bundle failed: {}", tail(&b.stderr, 400)).into());
        }
        self.put(&bundle.to_string_lossy(), &format!("{home}/seed.bundle"))?;
        let g = self.tier_exec(
            &[
                "sh".into(),
                "-c".into(),
                repo_seed_script.into(),
                "sh".into(),
                ref_.clone(),
                s.author_name
                    .clone()
                    .unwrap_or_else(|| "omp-sandbox".into()),
                s.author_email
                    .clone()
                    .unwrap_or_else(|| "omp-sandbox@local".into()),
                format!("{home}/seed.bundle"),
            ],
            &ExecOptsTier {
                timeout_ms: Some(300_000),
                ..Default::default()
            },
        )?;
        if g.code != Some(0) {
            return Err(format!(
                "seed checkout failed (exit {}): {}",
                g.code.unwrap_or(-1),
                tail(&g.stderr, 400)
            )
            .into());
        }
        let mut lines = g.stdout.trim().rsplit('\n').map(str::trim);
        let (Some(dirty), Some(base)) = (lines.next(), lines.next()) else {
            return Err(format!(
                "seed checkout printed no base commit: {}",
                tail(&g.stdout, 400)
            )
            .into());
        };
        let (base, dirty) = (base.to_string(), dirty.to_string());
        self.repo = Some((s.path.clone(), ref_.clone(), base.clone()));
        let via = if t.has_upload() {
            "tier upload"
        } else {
            "exec stdin"
        };
        Ok(
            json!({"repo": s.path, "ref": ref_, "base": base, "bundleBytes": std::fs::metadata(&bundle).map(|m| m.len()).unwrap_or(0), "untrackedAfterSeed": dirty.parse::<i64>().unwrap_or(0), "via": format!("git bundle via {via} (verified in-sandbox)")}),
        )
    }

    /// Host file -> sandbox path: OpenShell upload (mTLS gateway) when the tier has it, else exec stdin (small files only).
    fn put(&mut self, local: &str, remote: &str) -> Result<(), Box<dyn std::error::Error>> {
        if let Some(r) = self.tier_arc().ok_or("not up")?.upload(local, remote) {
            let r = r.map_err(|e| -> Box<dyn std::error::Error> { format!("{e}").into() })?;
            if r.code != Some(0) {
                return Err(format!(
                    "upload {remote} failed: {}",
                    tail(
                        if r.stderr.is_empty() {
                            &r.stdout
                        } else {
                            &r.stderr
                        },
                        400
                    )
                )
                .into());
            }
            return Ok(());
        }
        let size = std::fs::metadata(local)?.len();
        if size > MAX_STDIN_COPY {
            return Err(format!(
                "stdin copy {remote} refused: {size} bytes is over the {MAX_STDIN_COPY} byte limit"
            )
            .into());
        }
        let data = std::fs::read(local)?;
        let b64 = crate::vm::base64_encode(&data);
        let w = self.tier_exec(
            &[
                "sh".into(),
                "-c".into(),
                "base64 -d > \"$1\"".into(),
                "sh".into(),
                remote.into(),
            ],
            &ExecOptsTier {
                input: Some(b64),
                timeout_ms: Some(600_000),
                ..Default::default()
            },
        )?;
        if w.code != Some(0) {
            return Err(format!("stdin copy {remote} failed: {}", tail(&w.stderr, 300)).into());
        }
        Ok(())
    }

    /// Stage pure-Python test deps (pre-extracted wheels, a host dir) into the sandbox; PyPI is not in the egress policy.
    fn stage_py_deps(&mut self, dir: &str) -> Result<Value, Box<dyn std::error::Error>> {
        // Everything under `dir` enters the sandbox, so it needs the same allowlist as a seed source.
        let dir = allowed_dir(&json!(dir), &crate::paths::seed_roots(), "py_deps")?;
        let t = self.tier_arc().ok_or("not up")?;
        let (tier_id, sandbox_root) = (t.id().to_string(), t.sandbox_root());
        let home = sandbox_home(&sandbox_root);
        let pydeps = format!("{home}/pydeps");
        let tgz = seeds_dir()?.join(format!("{tier_id}-pydeps.tgz"));
        let _cleanup = Artifact(tgz.clone());
        let tar = exec_in_checked_dir(
            "tar",
            &dir,
            "py_deps",
            &[
                "-czf".into(),
                tgz.to_string_lossy().into_owned(),
                ".".into(),
            ],
        )?;
        if tar.code != Some(0) {
            return Err(format!("py_deps tar failed: {}", tail(&tar.stderr, 300)).into());
        }
        self.put(&tgz.to_string_lossy(), &format!("{home}/pydeps.tgz"))?;
        let x = self.tier_exec(
            &[
                "sh".into(), "-c".into(),
                "mkdir -p \"$1\" && tar -xzf \"$2\" -C \"$1\" && rm -f \"$2\" && echo \"export PYTHONPATH=$1\" >> \"$3\" && python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import pytest, starlette, httpx; print(sys.version.split()[0], pytest.__version__)' \"$1\"".into(),
                "sh".into(), pydeps.clone(), format!("{home}/pydeps.tgz"), format!("{home}/.omp-sandbox.env"),
            ],
            &ExecOptsTier { timeout_ms: Some(300_000), ..Default::default() },
        )?;
        if x.code != Some(0) {
            return Err(format!("py_deps staging failed: {}", tail(&x.stderr, 400)).into());
        }
        self.pydeps = Some(pydeps.clone());
        Ok(json!({"dir": pydeps, "python_pytest": x.stdout.trim()}))
    }

    /// Copy a host directory of reference files (read-only inputs such as specs) to <sandbox home>/<name>.
    /// `to` is the logical `/sandbox/home/<name>`; it lands under the selected tier's own home.
    fn stage_dir(&mut self, from: &str, to: &str) -> Result<Value, Box<dyn std::error::Error>> {
        let name = to.strip_prefix("/sandbox/home/").unwrap_or("");
        if matches!(name, "." | "..")
            || !regex::Regex::new(r"^[A-Za-z0-9._-]+$")
                .unwrap()
                .is_match(name)
        {
            return Err(format!("stage: bad to ({to}); expected /sandbox/home/<name>").into());
        }
        let from = allowed_dir(&json!(from), &crate::paths::seed_roots(), "stage.from")?;
        let t = self.tier_arc().ok_or("not up")?;
        let (tier_id, sandbox_root) = (t.id().to_string(), t.sandbox_root());
        let home = sandbox_home(&sandbox_root);
        let dest = sandbox_path(&sandbox_root, to)
            .map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
        let tgz = seeds_dir()?.join(format!("{tier_id}-stage-{name}.tgz"));
        let _cleanup = Artifact(tgz.clone());
        let tar = exec_in_checked_dir(
            "tar",
            &from,
            "stage.from",
            &[
                "-czf".into(),
                tgz.to_string_lossy().into_owned(),
                ".".into(),
            ],
        )?;
        if tar.code != Some(0) {
            return Err(format!("stage tar failed: {}", tail(&tar.stderr, 300)).into());
        }
        self.put(&tgz.to_string_lossy(), &format!("{home}/stage.tgz"))?;
        let x = self.tier_exec(
            &["sh".into(), "-c".into(), "mkdir -p \"$1\" && tar -xzf \"$2\" -C \"$1\" && rm -f \"$2\" && find \"$1\" -type f | wc -l".into(), "sh".into(), dest.clone(), format!("{home}/stage.tgz")],
            &ExecOptsTier { timeout_ms: Some(300_000), ..Default::default() },
        )?;
        if x.code != Some(0) {
            return Err(format!("stage {to} failed: {}", tail(&x.stderr, 300)).into());
        }
        Ok(json!({"from": from, "to": dest, "files": x.stdout.trim().parse::<i64>().unwrap_or(0)}))
    }

    /// The stage still using the workdir, if any. An aborted stage counts until its omp session has settled.
    fn busy_stage(&self) -> Option<String> {
        self.stages.values().find_map(|r| {
            let rec = r.lock().unwrap();
            if rec.settled {
                return None;
            }
            let why = if TERMINAL.contains(&rec.status.as_str()) {
                format!("winding down ({})", rec.status)
            } else {
                rec.status.clone()
            };
            Some(format!("stage {} is still {why}", rec.id))
        })
    }

    /// Run one build/test command inside the sandbox workdir (allowlisted binaries only; no shell).
    /// Every returned and receipted field is scrubbed: the exact values handed to the sandbox, then credential shapes.
    /// The shared lock is free while the command runs.
    pub fn run_check(
        core: &Arc<Mutex<Core>>,
        a: &Value,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let work = {
            let mut g = core.lock().unwrap();
            if g.stopping {
                return Err("shutting down; no new checks".into());
            }
            if let Some(why) = g.busy_stage() {
                return Err(format!("run_check: {why}; wait for stage_done").into());
            }
            if let Some(u) = &g.unsettled {
                return Err(format!("refusing new work until down/up: {u}").into());
            }
            if let Some(op) = g.workdir_user {
                return Err(format!("run_check: another {op} is in progress").into());
            }
            g.workdir_user = Some("run_check");
            g.detached()
        };
        Core::use_workdir(core, work, |w| w.run_check_inner(a))
    }

    /// Run admitted work on its private Core, then free the workdir. A panic becomes an error, so it cannot
    /// leave the workdir claimed (or the request unanswered).
    fn use_workdir(
        core: &Arc<Mutex<Core>>,
        mut work: Core,
        op: impl FnOnce(&mut Core) -> Result<Value, Box<dyn std::error::Error>>,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| op(&mut work)))
            .unwrap_or_else(|_| Err("operation panicked (see stderr)".into()));
        core.lock().unwrap().workdir_user = None;
        r
    }

    fn run_check_inner(&mut self, a: &Value) -> Result<Value, Box<dyn std::error::Error>> {
        if self.tier.is_none() {
            return Err("not up".into());
        }
        let argv: Option<Vec<String>> = a
            .get("argv")
            .and_then(|x| x.as_array())
            .map(|arr| {
                arr.iter()
                    .map(|x| x.as_str().map(|s| s.to_string()))
                    .collect::<Option<Vec<_>>>()
            })
            .unwrap_or(None);
        let argv = match argv {
            Some(v) if !v.is_empty() => v,
            _ => return Err("argv must be a non-empty string array".into()),
        };
        if !CHECK_BINS.contains(&argv[0].as_str()) {
            return Err(format!(
                "run_check: {} is not allowlisted ({})",
                argv[0],
                CHECK_BINS.join(", ")
            )
            .into());
        }
        let t = self.tier_arc().ok_or("not up")?;
        let workdir = t.workdir();
        let cwd = match a.get("cwd").and_then(|x| x.as_str()) {
            Some(c) => regex::Regex::new(r"/+")
                .unwrap()
                .replace_all(&format!("{workdir}/{c}"), "/")
                .into_owned(),
            None => workdir.clone(),
        };
        if cwd.contains("..") {
            return Err("run_check: cwd must stay inside the workdir".into());
        }
        let started_at = aedt();
        let t0 = Instant::now();
        let mut env: Vec<(String, String)> = vec![("CI".into(), "1".into())];
        if let Some(p) = &self.pydeps {
            env.push(("PYTHONPATH".into(), p.clone()));
        }
        // 0 does not mean "no limit": every check is bounded.
        let timeout_ms = a
            .get("timeout_ms")
            .and_then(|x| x.as_u64())
            .filter(|t| *t > 0)
            .map_or(CHECK_TIMEOUT_MS, |t| t.min(CHECK_TIMEOUT_MS));
        let r = self.tier_exec(
            &argv,
            &ExecOptsTier {
                cwd: Some(cwd.clone()),
                env,
                timeout_ms: Some(timeout_ms),
                ..Default::default()
            },
        )?;
        let label = a
            .get("label")
            .and_then(|x| x.as_str())
            .map(|s| s.to_string())
            .unwrap_or_else(|| argv.join(" ").chars().take(120).collect());
        let tier_name = t.name();
        let out = json!({
            "label": self.scrub(&label), "argv": argv.iter().map(|x| self.scrub(x)).collect::<Vec<_>>(), "cwd": cwd, "code": r.code,
            "ms": t0.elapsed().as_millis() as u64, "startedAt": started_at, "endedAt": aedt(), "tier": tier_name,
            "stdoutTail": self.scrub(&tail(&r.stdout, 20_000)), "stderrTail": self.scrub(&tail(&r.stderr, 8_000)),
        });
        self.receipt(&rid("check"), &out)?;
        Ok(out)
    }

    /// Export the commits made inside the sandbox since the seed base as a git bundle written on the host.
    /// `includeDirty`: first commit any edits the stage left uncommitted (one labelled commit on the seeded branch),
    /// so finished work is never lost when the sandbox is torn down; `dirtyCommitted` lists what that commit took.
    /// Refused while a stage, a run_check or another export is using the workdir; `includeDirty` also needs every
    /// earlier session to have settled. The shared lock is free while the export runs.
    pub fn export_commits(
        core: &Arc<Mutex<Core>>,
        a: &Value,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let include_dirty = a
            .get("includeDirty")
            .and_then(|x| x.as_bool())
            .unwrap_or(false);
        let work = {
            let mut g = core.lock().unwrap();
            if g.stopping {
                return Err("shutting down; no new exports".into());
            }
            if let Some(why) = g.busy_stage() {
                return Err(format!("export: {why}; wait for stage_done").into());
            }
            if let Some(op) = g.workdir_user {
                return Err(format!("export: another {op} is in progress").into());
            }
            if let Some(u) = g.unsettled.as_ref().filter(|_| include_dirty) {
                return Err(format!("export: cannot commit uncommitted edits, {u}").into());
            }
            g.workdir_user = Some("export");
            g.detached()
        };
        Core::use_workdir(core, work, |w| w.export_commits_inner(include_dirty))
    }

    fn export_commits_inner(
        &mut self,
        include_dirty: bool,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let (ref_, base) = match (&self.tier, &self.repo) {
            (Some(_), Some((_, r, b))) => (r.clone(), b.clone()),
            _ => return Err("no seeded repo".into()),
        };
        let t = self.tier_arc().ok_or("not up")?;
        let home = sandbox_home(&t.sandbox_root());
        let mut dirty_committed: Vec<String> = Vec::new();
        if include_dirty {
            let wip = self.tier_exec(
                &["sh".into(), "-c".into(), "git status --porcelain | head -50; [ -z \"$(git status --porcelain)\" ] || { git add -A && git commit -qm \"omp-sandbox: edits the stage left uncommitted\"; }".into()],
                &ExecOptsTier { timeout_ms: Some(120_000), ..Default::default() },
            )?;
            if wip.code != Some(0) {
                return Err(format!(
                    "export: committing uncommitted edits failed: {}",
                    tail(&wip.stderr, 300)
                )
                .into());
            }
            dirty_committed = wip
                .stdout
                .split('\n')
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
                .collect();
        }
        // The work is wherever the stage left HEAD, not necessarily the seeded branch.
        let where_ = self.tier_exec(
            &["sh".into(), "-c".into(), "git symbolic-ref -q --short HEAD || echo \"(detached)\"; if git merge-base --is-ancestor \"refs/heads/$1\" HEAD; then echo extends; else echo diverged; fi".into(), "sh".into(), ref_.clone()],
            &ExecOptsTier { timeout_ms: Some(120_000), ..Default::default() },
        )?;
        if where_.code != Some(0) {
            return Err(
                format!("export: reading HEAD failed: {}", tail(&where_.stderr, 300)).into(),
            );
        }
        let parts: Vec<String> = where_
            .stdout
            .trim()
            .split('\n')
            .map(|x| x.trim().to_string())
            .collect();
        let (on_branch, relation) = (
            parts.first().cloned().unwrap_or_default(),
            parts.get(1).cloned().unwrap_or_default(),
        );
        let mut moved_from: Option<String> = None;
        if on_branch != ref_ {
            if relation != "extends" {
                let keep = format!("{home}/recovery.bundle");
                let rb = self.tier_exec(
                    &[
                        "sh".into(),
                        "-c".into(),
                        "git bundle create -q \"$1\" --all && wc -c < \"$1\"".into(),
                        "sh".into(),
                        keep.clone(),
                    ],
                    &ExecOptsTier {
                        timeout_ms: Some(300_000),
                        ..Default::default()
                    },
                )?;
                let saved = if rb.code == Some(0) {
                    let size: i64 = rb.stdout.trim().parse().unwrap_or(-1);
                    self.fetch(&keep, size, "recovery").ok()
                } else {
                    None
                };
                return Err(format!(
                    "export: the stage left {ref_} for {on_branch} with work that does not extend it; nothing was exported (recovery bundle: {})",
                    saved.unwrap_or_else(|| "unavailable".into())
                )
                .into());
            }
            let mv = self.tier_exec(
                &[
                    "git".into(),
                    "update-ref".into(),
                    format!("refs/heads/{ref_}"),
                    "HEAD".into(),
                ],
                &ExecOptsTier {
                    timeout_ms: Some(60_000),
                    ..Default::default()
                },
            )?;
            if mv.code != Some(0) {
                return Err(format!(
                    "export: moving {ref_} onto the stage's HEAD failed: {}",
                    tail(&mv.stderr, 300)
                )
                .into());
            }
            moved_from = Some(on_branch);
        }
        let info = self.tier_exec(
            &["sh".into(), "-c".into(), "git rev-parse \"$1\" && git log --format=\"%h %s\" \"$2..$1\" && echo \"--\" && git status --porcelain | head -50".into(), "sh".into(), ref_.clone(), base.clone()],
            &ExecOptsTier { timeout_ms: Some(120_000), ..Default::default() },
        )?;
        if info.code != Some(0) {
            return Err(format!("export: git log failed: {}", tail(&info.stderr, 300)).into());
        }
        let lines: Vec<String> = info
            .stdout
            .trim()
            .split('\n')
            .map(|s| s.to_string())
            .collect();
        let head = lines.first().cloned().unwrap_or_default();
        let rest: &[String] = if lines.len() > 1 { &lines[1..] } else { &[] };
        let sep = rest.iter().position(|x| x == "--").unwrap_or(rest.len());
        let commits: Vec<String> = rest[..sep].to_vec();
        let dirty: Vec<String> = if sep < rest.len() {
            rest[sep + 1..]
                .iter()
                .filter(|s| !s.is_empty())
                .cloned()
                .collect()
        } else {
            Vec::new()
        };
        if commits.is_empty() {
            return Ok(
                json!({"head": head, "base": base, "commits": [], "dirty": dirty, "dirtyCommitted": dirty_committed, "movedFrom": moved_from, "bundle": null}),
            );
        }
        let remote = format!("{home}/export.bundle");
        let mk = self.tier_exec(
            &[
                "sh".into(),
                "-c".into(),
                "git bundle create -q \"$3\" \"$2..$1\" && wc -c < \"$3\"".into(),
                "sh".into(),
                ref_.clone(),
                base.clone(),
                remote.clone(),
            ],
            &ExecOptsTier {
                timeout_ms: Some(300_000),
                ..Default::default()
            },
        )?;
        if mk.code != Some(0) {
            return Err(format!("export: git bundle failed: {}", tail(&mk.stderr, 300)).into());
        }
        let size: i64 = mk.stdout.trim().parse().unwrap_or(0);
        let out = self.fetch(&remote, size, "exports")?;
        let tier_name = t.name();
        let res = json!({"head": head, "base": base, "ref": ref_, "commits": commits, "dirty": dirty, "dirtyCommitted": dirty_committed, "movedFrom": moved_from, "bundle": out, "bytes": size, "via": format!("git bundle + {tier_name} download")});
        self.receipt(&rid("export"), &res)?;
        Ok(res)
    }

    /// Download one sandbox file into a fresh owner-only STATE/<kind> folder, size-checked against the in-sandbox `wc -c`.
    fn fetch(
        &mut self,
        remote: &str,
        size: i64,
        kind: &str,
    ) -> Result<String, Box<dyn std::error::Error>> {
        let t = self.tier_arc().ok_or("not up")?;
        let tier_id = t.id().to_string();
        let dir = config::state()
            .join(kind)
            .join(format!("{tier_id}-{}", config::base36(config::now_ms())));
        // The bundle carries whole history, which may hold secrets the sandbox was given.
        private_dir(&dir)?;
        let dl = t.download(remote, &dir.to_string_lossy());
        match dl {
            Some(Ok(dl)) if dl.code == Some(0) => {}
            Some(Ok(dl)) => {
                return Err(format!("{kind} download failed: {}", tail(&dl.stderr, 300)).into())
            }
            Some(Err(e)) => return Err(format!("{kind} download failed: {e}").into()),
            None => return Err(format!("{kind} download failed: tier has no download").into()),
        }
        let name = remote.split('/').next_back().unwrap_or("");
        let joined = dir.join(name);
        let out = if joined.exists() {
            joined
        } else {
            let entries: Vec<PathBuf> = std::fs::read_dir(&dir)?
                .flatten()
                .map(|e| e.path())
                .collect();
            entries
                .into_iter()
                .next()
                .ok_or("download produced no file")?
        };
        let actual = std::fs::metadata(&out)?.len() as i64;
        if actual != size {
            return Err(format!("{kind} size mismatch {actual} != {size}").into());
        }
        Ok(out.to_string_lossy().into_owned())
    }

    fn probe_omp(&mut self) -> Result<Value, Box<dyn std::error::Error>> {
        let (primary, _) = STAGE_MODELS_PLAN;
        let c = spawn_omp(&self.tier_arc().ok_or("not up")?, primary, "high")?;
        let result = (|| -> Result<Value, Box<dyn std::error::Error>> {
            let state = c.command("get_state", json!({}), 60_000)?;
            let cmds = c.command("get_available_commands", json!({}), 60_000)?;
            let names: Vec<String> = cmds
                .get("data")
                .and_then(|d| d.get("commands"))
                .and_then(|x| x.as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(|x| {
                            x.get("name")
                                .and_then(|n| n.as_str())
                                .map(|s| s.to_string())
                        })
                        .collect()
                })
                .unwrap_or_default();
            let gsd: Vec<String> = names
                .iter()
                .filter(|n| n.starts_with("gsd-"))
                .cloned()
                .collect();
            if !gsd.contains(&"gsd-plan-phase".to_string())
                || !gsd.contains(&"gsd-execute-phase".to_string())
            {
                return Err(format!(
                    "GSD commands not visible to sandboxed omp (saw {})",
                    gsd.len()
                )
                .into());
            }
            let model = state.get("data").and_then(|d| d.get("model")).map(|m| {
                format!(
                    "{}/{}",
                    m.get("provider").and_then(|x| x.as_str()).unwrap_or(""),
                    m.get("id").and_then(|x| x.as_str()).unwrap_or("")
                )
            });
            Ok(
                json!({"version": VERSIONS_OMP, "gsdCommands": gsd.len(), "sample": gsd.iter().filter(|n| ["gsd-plan-phase", "gsd-execute-phase", "gsd-autonomous", "gsd-new-project"].contains(&n.as_str())).collect::<Vec<_>>(), "model": model}),
            )
        })();
        c.close(5000);
        settle_client(self, &c, None)?;
        result
    }

    /// Start a GSD stage. Returns immediately; follow with status()/events.
    /// `fallbackPlan`: when given, the only plan this stage may fall back to (null = no fallback); it must be the
    /// route's own next plan. `fallbackModel`: the caller's resolved model for that approved fallback plan.
    pub fn run_stage(
        core: &Arc<Mutex<Core>>,
        a: &Value,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let (rec, message, model, thinking) = {
            let mut this = core.lock().unwrap();
            if this.stopping {
                return Err("shutting down; no new stages".into());
            }
            if this.tier.is_none() || !this.ready {
                return Err("not up".into());
            }
            if let Some(u) = &this.unsettled {
                return Err(format!("refusing new work until down/up: {u}").into());
            }
            // Every stage runs in the same workdir, so overlapping stages would edit and commit each other's files.
            // An aborted stage is terminal at once but its omp session can still be writing until it settles.
            if let Some(why) = this.busy_stage() {
                return Err(format!(
                    "{why}; one stage at a time per workdir (abort it and wait for stage_done)"
                )
                .into());
            }
            if let Some(op) = this.workdir_user {
                return Err(format!("the {op} in progress is still using the workdir; start the stage after it returns").into());
            }
            let stage = a
                .get("stage")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string();
            let plan = a.get("plan").and_then(|x| x.as_str());
            let route = stage_route(&stage, plan)
                .map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
            let mut fallback_model = route.fallback.clone();
            if let Some(fp) = a.get("fallbackPlan") {
                if fp.is_null() {
                    fallback_model = None;
                } else if fp.as_str() != route.fallback_plan.as_deref() {
                    return Err(format!(
                        "fallback plan {} is not this route's fallback ({})",
                        serde_json::to_string(fp).unwrap(),
                        route.fallback_plan.as_deref().unwrap_or("none")
                    )
                    .into());
                }
            }
            if let Some(fm) = a.get("fallbackModel").and_then(|x| x.as_str()) {
                let fp_given = a.get("fallbackPlan").and_then(|x| x.as_str());
                if fp_given.is_none() || route.fallback_plan.is_none() {
                    return Err("fallback model given without an approved fallback plan".into());
                }
                let fbp = route.fallback_plan.clone().unwrap();
                let provider = config::plan_models(&fbp, &stage)
                    .unwrap_or("")
                    .split('/')
                    .next()
                    .unwrap_or("");
                if !fm.starts_with(&format!("{provider}/")) || fm.len() <= provider.len() + 1 {
                    return Err(format!(
                        "fallback model {} is not a {fbp} model ({provider}/...)",
                        serde_json::to_string(&fm).unwrap()
                    )
                    .into());
                }
                fallback_model = Some(fm.to_string());
            }
            let gsd_command = a
                .get("gsdCommand")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string();
            let task = a
                .get("task")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string();
            let thinking = a
                .get("thinking")
                .and_then(|x| x.as_str())
                .unwrap_or("max")
                .to_string();
            let id = rid(&format!("st-{stage}"));
            let model = a
                .get("model")
                .and_then(|x| x.as_str())
                .map(|s| s.to_string())
                .unwrap_or_else(|| route.primary.clone());
            let message = format!("/{gsd_command} {MAGIC}\n\n{task}");
            let rec = Arc::new(Mutex::new(StageRec {
                id: id.clone(),
                stage: stage.clone(),
                plan: route.plan.clone(),
                fallback_model: fallback_model.clone(),
                command: gsd_command.clone(),
                model_requested: model.clone(),
                status: "starting".into(),
                client: None,
                started_at: aedt(),
                ended_at: None,
                error: None,
                fallback_from: None,
                questions: Vec::new(),
                last_text: String::new(),
                settled: false,
                done: Arc::new((Mutex::new(false), Condvar::new())),
            }));
            this.stages.insert(id.clone(), rec.clone());
            (rec, message, model, thinking)
        };
        let ret = {
            let r = rec.lock().unwrap();
            json!({"stageId": r.id, "plan": r.plan, "model": r.model_requested, "fallback": r.fallback_model, "command": r.command})
        };
        let core2 = core.clone();
        std::thread::spawn(move || drive_stage(&core2, &rec, &message, &model, &thinking));
        Ok(ret)
    }

    pub fn answer(
        &mut self,
        stage_id: &str,
        request_id: &str,
        input: &AnswerInput,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let rec = match self.stages.get(stage_id) {
            Some(r) => r.clone(),
            None => {
                return Err(Box::new(StaleAnswerError::new(
                    request_id,
                    &format!("unknown stage {stage_id}"),
                )))
            }
        };
        let (client, status) = {
            let r = rec.lock().unwrap();
            (r.client.clone(), r.status.clone())
        };
        let client = match client {
            Some(c) if !TERMINAL.contains(&status.as_str()) => c,
            _ => {
                return Err(Box::new(StaleAnswerError::new(
                    request_id,
                    &format!("stage {stage_id} is {status}"),
                )))
            }
        };
        let r = client
            .answer(request_id, input)
            .map_err(|e| -> Box<dyn std::error::Error> { e })?;
        {
            let mut rec_g = rec.lock().unwrap();
            if let Some(q) = rec_g
                .questions
                .iter_mut()
                .find(|x| x.request_id == request_id)
            {
                q.answered = Some(input.clone());
                q.answered_at = Some(aedt());
            }
            if client.pending_questions().is_empty() && rec_g.status == "waiting" {
                rec_g.status = "running".into();
            }
        }
        Ok(r)
    }

    /// Abort a stage WITHOUT holding the Core lock during the settle wait. drive_stage can
    /// only publish settled/done after acquiring the Core mutex, so a caller that holds the
    /// mutex across the wait (the server dispatch did, via `core.lock().unwrap().abort(..)`)
    /// stalls the full 30s on every abort of a live stage. This entry point takes the record
    /// out under a brief lock, then waits lock-free. (Review F-1.)
    pub fn abort_stage(
        core: &Arc<Mutex<Core>>,
        stage_id: &str,
    ) -> Result<Value, Box<dyn std::error::Error>> {
        let rec = {
            let g = core.lock().unwrap();
            match g.stages.get(stage_id) {
                Some(r) => r.clone(),
                None => return Err(format!("unknown stage {stage_id}").into()),
            }
        };
        abort_rec(&rec)
    }

    /// down() without holding the Core lock across the per-stage abort waits (F-2, the
    /// down() twin of F-1): collect the unsettled records under a brief lock, abort them
    /// lock-free, then take the lock for teardown.
    pub fn down_core(core: &Arc<Mutex<Core>>) -> DownReport {
        // An up in progress finishes first, and none starts until the teardown is done.
        let lifecycle = core.lock().unwrap().lifecycle.clone();
        let recs: Vec<Arc<Mutex<StageRec>>> = {
            let mut g = core.lock().unwrap();
            // Refuse new work before the first wait: the core is no longer ready.
            g.stopping = true;
            g.ready = false;
            g.stages
                .values()
                .filter(|r| !r.lock().unwrap().settled)
                .cloned()
                .collect()
        };
        for rec in &recs {
            let _ = abort_rec(rec);
        }
        let _turn = lifecycle.lock().unwrap_or_else(|e| e.into_inner());
        Core::down_finish(core)
    }

    /// down() for a process that is about to exit: nothing may be brought up afterwards.
    pub fn shutdown(core: &Arc<Mutex<Core>>) -> DownReport {
        core.lock().unwrap().closed = true;
        Core::down_core(core)
    }

    pub fn status(&self, stage_id: Option<&str>) -> Result<Value, Box<dyn std::error::Error>> {
        let view = |r: &StageRec| -> Value {
            json!({
                "stageId": r.id, "stage": r.stage, "plan": r.plan, "command": r.command, "status": r.status,
                "modelRequested": r.model_requested, "fallbackFrom": r.fallback_from,
                "modelsSeen": r.client.as_ref().map(|c| c.models()).unwrap_or_default(),
                "pendingQuestions": r.client.as_ref().map(|c| c.pending_questions().iter().map(|q| q.request_id.clone()).collect::<Vec<_>>()).unwrap_or_default(),
                "questions": r.questions.len(), "startedAt": r.started_at, "endedAt": r.ended_at, "error": r.error.as_ref().map(|e| self.scrub(e)),
                "lastText": tail(&self.scrub_exact(&r.last_text), 600),
            })
        };
        if let Some(id) = stage_id {
            let r = self
                .stages
                .get(id)
                .ok_or_else(|| -> Box<dyn std::error::Error> {
                    format!("unknown stage {id}").into()
                })?;
            let rec = r.lock().unwrap();
            let mut v = view(&rec).as_object().unwrap().clone();
            v.insert("finalText".into(), json!(self.scrub_exact(&rec.last_text)));
            return Ok(Value::Object(v));
        }
        let stages: Vec<Value> = self
            .stages
            .values()
            .map(|r| view(&r.lock().unwrap()))
            .collect();
        let (tier_name, isolation, owned) = match &self.tier {
            Some(t) => (Some(t.name()), Some(t.isolation()), Some(t.owned())),
            None => (None, None, None),
        };
        Ok(
            json!({"tier": tier_name, "isolation": isolation, "owned": owned, "attestation": "mock", "stages": stages}),
        )
    }

    fn stage_receipt(&self, r: &StageRec) -> Result<(), String> {
        // Answers are never persisted (only whether and when a question was answered); free text is redacted.
        let questions: Vec<Value> = r
            .questions
            .iter()
            .map(|q| json!({"requestId": q.request_id, "method": q.method, "asked": self.scrub(&q.asked), "answered": q.answered.is_some(), "answeredAt": q.answered_at}))
            .collect();
        let (tier_name, isolation) = match &self.tier {
            Some(t) => (Some(t.name()), Some(t.isolation())),
            None => (None, None),
        };
        self.receipt(
            &r.id,
            &json!({
                "stageId": r.id, "stage": r.stage, "plan": r.plan, "gsdCommand": r.command, "magicKeywords": MAGIC,
                "modelRequested": r.model_requested, "fallbackFrom": r.fallback_from,
                "modelsSeen": r.client.as_ref().map(|c| c.models()).unwrap_or_default(),
                "status": r.status, "error": r.error.as_ref().map(|e| self.scrub(e)), "questions": questions,
                "startedAt": r.started_at, "endedAt": r.ended_at, "tier": tier_name,
                "isolation": isolation, "skippedTiers": self.skipped, "attestation": "mock",
                "attestationDoc": self.attestation, "ompBin": config::omp_bin(), "lastText": tail(&self.scrub(&r.last_text), 1500),
            }),
        )
        .map(|_| ())
    }

    /// Release everything `up` acquired, in reverse order. Safe on a half-started core.
    fn teardown(&mut self) -> (Vec<String>, Option<Value>) {
        let mut leftovers = Vec::new();
        if let Some(vm) = self.vm.take() {
            vm.dispose();
        }
        let owned_before = self.tier.as_ref().map(|t| t.owned());
        if let Some(t) = self.tier.take() {
            leftovers.extend(t.dispose());
        }
        self.ready = false;
        self.up_ = Value::Null;
        self.repo = None;
        self.pydeps = None;
        self.unsettled = None;
        self.broker.stop();
        (leftovers, owned_before)
    }

    /// The teardown half of down(), run once unsettled stages have been aborted. Split out
    /// so down_core can abort without holding the Core lock first (F-2).
    fn down_finish(core: &Arc<Mutex<Core>>) -> DownReport {
        let (mut leftovers, owned_before) = core.lock().unwrap().teardown();
        // Disposing the tier stopped the processes of any check or export still running; wait, without the
        // lock they need to finish, for those calls to return.
        let until = Instant::now() + DRAIN_TIMEOUT;
        let mut this = loop {
            let g = core.lock().unwrap();
            if g.workdir_user.is_none() || Instant::now() >= until {
                break g;
            }
            drop(g);
            std::thread::sleep(Duration::from_millis(20));
        };
        match this.workdir_user {
            // A call that is still running will scrub its output with these.
            Some(op) => leftovers.push(format!("a {op} call is still running after teardown")),
            None => this.set_secrets(Vec::new()),
        }
        this.stopping = false;
        let out = DownReport {
            leftovers,
            owned_before,
            broker_stopped: !this.broker.is_running(),
            attestation: "mock".into(),
        };
        if let Err(e) = this.receipt(
            &format!("down-{}", config::base36(config::now_ms())),
            &out.to_json(),
        ) {
            // The down receipt cannot record its own failure in itself; surface it loudly.
            eprintln!("omp-sandbox: down receipt failed: {e}");
        }
        out
    }
}

/// Abort one stage record: mark it aborted, tell the client, and wait (bounded at 30s) for
/// the drive thread to publish done. Touches only the record and its client — never the Core
/// mutex — so callers must NOT hold the Core lock while it waits (see Core::abort_stage).
fn abort_rec(rec: &Arc<Mutex<StageRec>>) -> Result<Value, Box<dyn std::error::Error>> {
    let (stage_id, status, client, done) = {
        let r = rec.lock().unwrap();
        (
            r.id.clone(),
            r.status.clone(),
            r.client.clone(),
            r.done.clone(),
        )
    };
    if TERMINAL.contains(&status.as_str()) {
        if let Some(c) = &client {
            if !c.closed() {
                c.close(2000);
            }
        }
        return Ok(json!({"stageId": stage_id, "status": status, "note": "already terminal"}));
    }
    // The stage may have finished since the check above: never overwrite a terminal status.
    {
        let mut r = rec.lock().unwrap();
        if !TERMINAL.contains(&r.status.as_str()) {
            r.status = "aborted".into();
        }
    }
    if let Some(c) = &client {
        c.abort();
    }
    // Wait for the stage's drive thread to settle, bounded at 30s.
    {
        let (m, cv) = &*done;
        let mut g = m.lock().unwrap();
        let deadline = Instant::now() + Duration::from_secs(30);
        while !*g && Instant::now() < deadline {
            let (g2, _) = cv.wait_timeout(g, Duration::from_millis(100)).unwrap();
            g = g2;
        }
    }
    if let Some(c) = &client {
        if !c.closed() {
            c.close(2000);
        }
    }
    let status = rec.lock().unwrap().status.clone();
    Ok(json!({"stageId": stage_id, "status": status}))
}

fn spawn_omp(
    tier: &TierArc,
    model: &str,
    thinking: &str,
) -> Result<Arc<OmpRpcClient>, Box<dyn std::error::Error>> {
    let proc = tier.spawn_stdio(
        &[
            "omp".into(),
            "--mode".into(),
            "rpc-ui".into(),
            "--no-title".into(),
            "--no-lsp".into(),
            "--model".into(),
            model.into(),
            "--thinking".into(),
            thinking.into(),
            "--approval-mode".into(),
            "yolo".into(),
        ],
        &SpawnOptsTier {
            cwd: Some(tier.workdir()),
            env: Vec::new(),
        },
    )?;
    Ok(OmpRpcClient::new(proc, &format!("omp[{}]", tier.name())))
}

/// Wait until the session's sandbox-side processes are gone, not just the local client. If the tier cannot confirm
/// that, the workdir may still be edited, so the core refuses new stages until it is torn down.
fn settle_client(
    core: &mut Core,
    c: &Arc<OmpRpcClient>,
    rec: Option<&Arc<Mutex<StageRec>>>,
) -> Result<(), String> {
    let tier = match core.tier_arc() {
        Some(t) => t,
        None => return Ok(()),
    };
    match settle_with_tier(&tier, c) {
        Ok(()) => Ok(()),
        Err(e) => {
            let who = rec
                .map(|r| format!("stage {}", r.lock().unwrap().id))
                .unwrap_or_else(|| "omp session".into());
            core.unsettled = Some(format!("{who}: {e}"));
            Err(e)
        }
    }
}

/// The settle itself, run WITHOUT the core lock held: a tier's settled() may block until the
/// sandbox-side processes are gone, and status()/abort() must stay responsive meanwhile
/// (the TS core is async, so nothing ever blocked its status path).
fn settle_with_tier(tier: &TierArc, c: &Arc<OmpRpcClient>) -> Result<(), String> {
    tier.settled(&c.proc)
}

/// Record a settle failure on the core (refuse-new-work state) under a fresh, brief lock.
fn note_unsettled(core: &Arc<Mutex<Core>>, rec: &Arc<Mutex<StageRec>>, e: &str) {
    let id = rec.lock().unwrap().id.clone();
    let mut g = core.lock().unwrap();
    g.unsettled = Some(format!("stage {id}: {e}"));
}

/// The stage drive loop (TS #drive/#driveWith): spawn omp, wire question/frame events, send the
/// prompt, fall back once if the primary died before doing any work.
fn drive_stage(
    core: &Arc<Mutex<Core>>,
    rec: &Arc<Mutex<StageRec>>,
    message: &str,
    model: &str,
    thinking: &str,
) {
    let result = drive_inner(core, rec, message, model, thinking);
    let core_g = core.lock().unwrap();
    {
        let mut r = rec.lock().unwrap();
        if let Err(e) = &result {
            if r.status != "aborted" {
                r.status = "failed".into();
            }
            if r.error.is_none() {
                r.error = Some(e.clone());
            }
        }
        r.ended_at = Some(aedt());
        r.settled = true;
    }
    {
        let r = rec.lock().unwrap();
        if let Err(e) = core_g.stage_receipt(&r) {
            eprintln!("omp-sandbox: stage receipt failed: {e}");
        }
    }
    let (id, status, error) = {
        let r = rec.lock().unwrap();
        (r.id.clone(), r.status.clone(), r.error.clone())
    };
    core_g.emit_event(
        json!({"event": "stage_done", "stageId": id, "status": status, "error": error}),
    );
    drop(core_g);
    let done = rec.lock().unwrap().done.clone();
    let (m, cv) = &*done;
    *m.lock().unwrap() = true;
    cv.notify_all();
}

fn drive_inner(
    core: &Arc<Mutex<Core>>,
    rec: &Arc<Mutex<StageRec>>,
    message: &str,
    model: &str,
    thinking: &str,
) -> Result<(), String> {
    let tier = {
        let g = core.lock().unwrap();
        g.tier_arc().ok_or("not up")?
    };
    let c = spawn_omp(&tier, model, thinking).map_err(|e| format!("{e}"))?;
    {
        rec.lock().unwrap().client = Some(c.clone());
    }
    let result = drive_with(core, &c, rec, message, model, thinking);
    c.close(5000);
    let settle = settle_with_tier(&tier, &c);
    if let Err(e) = &settle {
        note_unsettled(core, rec, e);
    }
    result.and(settle)
}

fn drive_with(
    core: &Arc<Mutex<Core>>,
    c: &Arc<OmpRpcClient>,
    rec: &Arc<Mutex<StageRec>>,
    message: &str,
    model: &str,
    thinking: &str,
) -> Result<(), String> {
    let events = core.lock().unwrap().events.clone();
    let rec_q = rec.clone();
    let ev = events.clone();
    c.on_question(Arc::new(move |q: PendingQuestion| {
        {
            let mut r = rec_q.lock().unwrap();
            if r.status != "aborted" {
                r.status = "waiting".into();
            }
            let asked = match &q.questions {
                Some(Value::Array(qs)) => {
                    let parts: Vec<String> = qs.iter().filter_map(|x| x.get("question").and_then(|y| y.as_str()).map(|s| s.to_string())).collect();
                    if parts.is_empty() { q.title.clone().unwrap_or_else(|| q.method.clone()) } else { parts.join(" | ") }
                }
                _ => q.title.clone().unwrap_or_else(|| q.method.clone()),
            };
            r.questions.push(QuestionRec { request_id: q.request_id.clone(), asked, answered: None, answered_at: None, method: q.method.clone() });
        }
        let stage_id = rec_q.lock().unwrap().id.clone();
        ev.emit(json!({"event": "question", "stageId": stage_id, "requestId": q.request_id, "method": q.method, "questions": q.questions, "title": q.title, "options": q.options}));
    }));
    let rec_f = rec.clone();
    c.on_frame(Arc::new(move |f: Value| {
        let mut r = rec_f.lock().unwrap();
        if f.get("type").and_then(|x| x.as_str()) == Some("message_end") {
            if let Some(m) = f.get("message") {
                if m.get("role").and_then(|x| x.as_str()) == Some("assistant") {
                    let t = crate::omp_rpc::text_of(m);
                    if !t.is_empty() {
                        r.last_text = t;
                    }
                }
            }
        }
        // Never overwrite a requested abort (frames keep arriving while omp winds down).
        let ty = f.get("type").and_then(|x| x.as_str()).unwrap_or("");
        if (ty == "agent_start" || ty == "turn_start")
            && (r.status == "starting" || r.status == "running")
        {
            r.status = "running".into();
        }
    }));
    // Weak: the client holds this callback.
    let client = Arc::downgrade(c);
    let rec_c = rec.clone();
    c.on_question_cancelled(Arc::new(move |_id| {
        let mut r = rec_c.lock().unwrap();
        if r.status == "waiting"
            && client
                .upgrade()
                .is_some_and(|c| c.pending_questions().is_empty())
        {
            r.status = "running".into();
        }
    }));
    c.command("set_ask_dialog", json!({"enabled": true}), 60_000)?;
    // An abort that landed during setup wins: never send the prompt after cancellation.
    // Checked and set under one lock so an abort cannot fall between them.
    {
        let mut r = rec.lock().unwrap();
        if r.status == "aborted" {
            return Ok(());
        }
        r.status = "running".into();
    }
    let r = c.prompt(message)?;
    let status_now = rec.lock().unwrap().status.clone();
    let failed_early =
        r.get("status").and_then(|x| x.as_str()) != Some("completed") && c.models().is_empty();
    let (fallback_model, fallback_from) = {
        let r = rec.lock().unwrap();
        (r.fallback_model.clone(), r.fallback_from.clone())
    };
    if failed_early && fallback_from.is_none() {
        if let Some(fb) = fallback_model {
            if status_now != "aborted" {
                {
                    let mut r = rec.lock().unwrap();
                    r.fallback_from = Some(model.to_string());
                    r.model_requested = fb.clone();
                }
                c.close(5000);
                {
                    let tier = {
                        let g = core.lock().unwrap();
                        g.tier_arc().ok_or("not up")?
                    };
                    settle_with_tier(&tier, c).inspect_err(|e| {
                        note_unsettled(core, rec, e);
                    })?;
                }
                let reason = r
                    .get("error")
                    .and_then(|e| e.get("message"))
                    .and_then(|x| x.as_str())
                    .map(|s| s.to_string())
                    .unwrap_or_else(|| {
                        r.get("status")
                            .and_then(|x| x.as_str())
                            .unwrap_or("")
                            .to_string()
                    });
                events.emit(json!({"event": "fallback", "stageId": rec.lock().unwrap().id, "from": model, "to": fb, "reason": reason}));
                return drive_inner(core, rec, message, &fb, thinking);
            }
        }
    }
    let rstatus = r
        .get("status")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    {
        let mut rec_g = rec.lock().unwrap();
        if rstatus == "aborted" && rec_g.status != "aborted" {
            rec_g.status = "aborted".into();
        }
        if rec_g.status != "aborted" {
            rec_g.status = if rstatus == "completed" {
                "completed".into()
            } else {
                "failed".into()
            };
        }
        if rstatus != "completed" && rec_g.status != "aborted" {
            rec_g.error = Some(
                r.get("error")
                    .and_then(|e| e.get("message"))
                    .and_then(|x| x.as_str())
                    .map(|s| s.to_string())
                    .unwrap_or_else(|| format!("prompt_result status={rstatus}")),
            );
        }
    }
    c.close(5000);
    Ok(())
}
