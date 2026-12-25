//! Port of tests/ops.test.ts — folded standalone ops (seed_repo, export_commits, run_check,
//! py_deps staging, runStage routing) against the test-only attach_tier_for_tests seam and a
//! path-mapping fake tier whose exec runs REAL git/tar/sh locally. Every /sandbox path is
//! rewritten under one tmp dir, so no podman, no network, nothing lands outside tmp state.
//!
//! Adaptations from the TS suite (same external behaviour, different concurrency shape):
//! - The Rust Core is synchronous and stages settle on a drive thread, so tests poll
//!   status() instead of awaiting a `done` promise, and stage completion is read from status().
//! - The TS "down() waits for a running check" choreography relies on async interleaving;
//!   here the check runs on its own thread (holding the core lock, as a caller would) and
//!   down() is observed to wait for it before returning.
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, Instant};

use omp_sandbox_core::config::node_bin;
use omp_sandbox_core::core::{Core, UpOpts};
use omp_sandbox_core::omp_rpc::AnswerInput;
use omp_sandbox_core::paths::PathRefused;
use omp_sandbox_core::providers::types::{ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr};
use omp_sandbox_core::repo::{seed_ref, CHECK_TIMEOUT_MS, REPO_SEED_SCRIPT};
use omp_sandbox_core::util::{exec_capture, ExecOpts, ExecResult, SpawnCfg, StdioProc};
use serde_json::{json, Value};

static SEQ: AtomicUsize = AtomicUsize::new(0);
static INIT: Once = Once::new();
static STATE_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);
static WS_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);

fn tmpdir(tag: &str) -> PathBuf {
    let n = SEQ.fetch_add(1, Ordering::SeqCst);
    let d = std::env::temp_dir().join(format!("omp-sbx-{tag}-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    fs::canonicalize(&d).unwrap()
}

fn dirs() -> (PathBuf, PathBuf) {
    INIT.call_once(|| {
        let s = tmpdir("ops-state");
        let w = tmpdir("ops-ws");
        std::env::set_var("OMP_SANDBOX_STATE", &s);
        std::env::set_var("OMP_SANDBOX_WORKSPACE_ROOTS", &w);
        *STATE_DIR.lock().unwrap() = Some(s);
        *WS_DIR.lock().unwrap() = Some(w);
    });
    (
        STATE_DIR.lock().unwrap().clone().unwrap(),
        WS_DIR.lock().unwrap().clone().unwrap(),
    )
}

/// A fresh folder under the allowlisted workspace root (py_deps and stage sources must be).
fn ws_dir(name: &str) -> PathBuf {
    let d = dirs().1.join(name);
    fs::create_dir_all(&d).unwrap();
    d
}

fn git(args: &[&str], cwd: &Path) -> String {
    let r = exec_capture(
        "git",
        &args.iter().map(|s| s.to_string()).collect::<Vec<_>>(),
        ExecOpts {
            cwd: Some(cwd.to_string_lossy().into_owned()),
            ..Default::default()
        },
    );
    assert_eq!(r.code, Some(0), "git {args:?}: {}", r.stderr);
    r.stdout
}

/// A fake tier: sandbox-side /sandbox paths map onto a per-tier tmp dir; exec runs the command
/// locally. NO upload method, so Core's put exercises its exec-stdin base64 fallback; download
/// copies the mapped file.
struct MappedTier {
    id: String,
    root: String,
    host_root: PathBuf,
    spawn_env: HashMap<String, String>,
    /// The seed checkout script "succeeds" without printing anything.
    silent_seed: bool,
    /// Running `node` panics inside the tier.
    panic_on_node: bool,
}

impl MappedTier {
    fn map(&self, s: &str) -> String {
        s.replace(
            &format!("{}/", self.root),
            &format!("{}{}/", self.host_root.display(), self.root),
        )
    }
    fn host_home(&self) -> PathBuf {
        self.host_root
            .join(self.root.trim_start_matches('/'))
            .join("home")
    }
    fn host_work(&self) -> PathBuf {
        self.host_root
            .join(self.root.trim_start_matches('/'))
            .join("work")
    }
}

impl SandboxTier for MappedTier {
    fn name(&self) -> &'static str {
        "bwrap"
    }
    fn id(&self) -> &str {
        &self.id
    }
    fn workdir(&self) -> String {
        format!("{}/work", self.root)
    }
    fn sandbox_root(&self) -> String {
        self.root.clone()
    }
    fn isolation(&self) -> &'static str {
        "none (test)"
    }
    fn start(&mut self, _env: &[(String, String)]) -> Result<(), TierErr> {
        Ok(())
    }
    fn sandbox_agent(&self) -> (String, String) {
        (String::new(), String::new())
    }
    fn spawn_stdio(&self, _argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        let fake = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tests/fake-omp.mjs");
        let mut env: Vec<(String, String)> = self
            .spawn_env
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        env.extend(opts.env.iter().cloned());
        StdioProc::spawn(
            &node_bin(),
            &[fake.to_string()],
            SpawnCfg {
                cwd: opts.cwd.as_ref().map(|c| self.map(c)),
                env: Some(env),
                env_full: true,
                ..Default::default()
            },
        )
    }
    fn exec(&self, argv: &[String], opts: &ExecOptsTier) -> Result<ExecResult, TierErr> {
        assert!(!(self.panic_on_node && argv[0] == "node"), "tier panic");
        if self.silent_seed && argv.get(2).is_some_and(|s| s == REPO_SEED_SCRIPT) {
            return Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            });
        }
        let mapped: Vec<String> = argv.iter().map(|a| self.map(a)).collect();
        let cwd = self.map(
            opts.cwd
                .as_deref()
                .unwrap_or(&format!("{}/work", self.root)),
        );
        let mut env: Vec<(String, String)> = opts.env.clone();
        env.push(("OMP_SANDBOX_TIER_ID".into(), self.id.clone()));
        Ok(exec_capture(
            &mapped[0],
            &mapped[1..],
            ExecOpts {
                cwd: Some(cwd),
                env: Some(env),
                env_full: false,
                timeout_ms: opts.timeout_ms,
                input: opts.input.as_ref().map(|s| s.as_bytes().to_vec()),
                ..Default::default()
            },
        ))
    }
    fn download(&self, remote: &str, dir: &str) -> Option<Result<ExecResult, TierErr>> {
        let src = self.map(remote);
        let name = remote.rsplit('/').next().unwrap_or("");
        match fs::copy(&src, Path::new(dir).join(name)) {
            Ok(_) => Some(Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            })),
            Err(e) => Some(Ok(ExecResult {
                code: Some(1),
                stdout: String::new(),
                stderr: e.to_string(),
            })),
        }
    }
    fn owned(&self) -> Value {
        json!({})
    }
    fn dispose(&self) -> Vec<String> {
        Vec::new()
    }
}

fn mapped_tier(spawn_env: HashMap<String, String>, root: &str) -> MappedTier {
    let host_root = tmpdir("ops-sbx");
    let n = SEQ.fetch_add(1, Ordering::SeqCst);
    let t = MappedTier {
        id: format!("ops-{n}"),
        root: root.to_string(),
        host_root,
        spawn_env,
        silent_seed: false,
        panic_on_node: false,
    };
    fs::create_dir_all(t.host_home()).unwrap();
    fs::create_dir_all(t.host_work()).unwrap();
    t
}

/// A real one-commit git repo under the tmp workspace root (allowed_dir's allowlist points there).
fn make_seed_repo(name: &str) -> PathBuf {
    let (_, ws) = dirs();
    let repo = ws.join(name);
    fs::create_dir_all(&repo).unwrap();
    git(&["init", "-q", "-b", "main"], &repo);
    fs::write(repo.join("README.md"), "seed fixture\n").unwrap();
    git(&["add", "-A"], &repo);
    git(
        &[
            "-c",
            "user.name=ops-test",
            "-c",
            "user.email=ops-test@local",
            "commit",
            "-qm",
            "seed: fixture",
        ],
        &repo,
    );
    repo
}

fn shared() -> Arc<Mutex<Core>> {
    dirs();
    Core::shared()
}

fn attach(core: &Arc<Mutex<Core>>, tier: MappedTier, seed: Option<&UpOpts>) -> Value {
    attach_secrets(core, tier, seed, Vec::new())
}

fn attach_secrets(
    core: &Arc<Mutex<Core>>,
    tier: MappedTier,
    seed: Option<&UpOpts>,
    secrets: Vec<String>,
) -> Value {
    core.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), seed, secrets)
        .expect("attach")
}

fn up_opts(v: Value) -> UpOpts {
    UpOpts::from_json(&v)
}

fn wait_status(core: &Arc<Mutex<Core>>, stage_id: &str, want: &str) -> Value {
    let t0 = Instant::now();
    loop {
        let v = core.lock().unwrap().status(Some(stage_id)).unwrap();
        if v["status"] == json!(want) {
            return v;
        }
        assert!(
            t0.elapsed() < Duration::from_secs(15),
            "stage {stage_id} never reached {want} (last: {})",
            v["status"]
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn answer_and_finish(core: &Arc<Mutex<Core>>, stage_id: &str) {
    answer_with(core, stage_id, "French");
}

/// Answers and waits for `stage_done`: the status turns "completed" before the session settles, and only a
/// settled stage lets the next one start.
fn answer_with(core: &Arc<Mutex<Core>>, stage_id: &str, selected: &str) {
    wait_status(core, stage_id, "waiting");
    let (tx, done) = std::sync::mpsc::channel();
    let id = json!(stage_id);
    core.lock().unwrap().events.on(Arc::new(move |e: Value| {
        if e["event"] == "stage_done" && e["stageId"] == id {
            let _ = tx.send(());
        }
    }));
    core.lock()
        .unwrap()
        .answer(
            stage_id,
            "q1",
            &AnswerInput {
                selected: Some(vec![selected.into()]),
                ..Default::default()
            },
        )
        .unwrap();
    done.recv_timeout(Duration::from_secs(15))
        .expect("stage_done");
    wait_status(core, stage_id, "completed");
}

#[test]
fn seed_repo_ships_a_real_git_bundle_through_the_seam() {
    let (state, _) = dirs();
    let repo = make_seed_repo("seed-src");
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let tier_id = tier.id.clone();
    let host_work = tier.host_work();
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    let up = attach(&core, tier, Some(&opts));
    assert_eq!(up["tier"], json!("bwrap"));
    let seeded = &up["seeded"];
    assert_eq!(seeded["repo"], json!(repo.to_string_lossy()));
    assert_eq!(seeded["ref"], json!("main"));
    let base = seeded["base"].as_str().unwrap();
    assert_eq!(base.len(), 40);
    assert!(base.chars().all(|c| c.is_ascii_hexdigit()));
    assert!(seeded["bundleBytes"].as_u64().unwrap() > 0);
    assert!(seeded["untrackedAfterSeed"].is_number());
    assert!(
        !state
            .join("seeds")
            .join(format!("{tier_id}.bundle"))
            .exists(),
        "host bundle removed once uploaded"
    );
    assert_eq!(
        core.lock().unwrap().repo,
        Some((
            repo.to_string_lossy().into_owned(),
            "main".to_string(),
            base.to_string()
        ))
    );
    assert_eq!(git(&["rev-parse", "HEAD"], &host_work).trim(), base);
    assert_eq!(
        fs::read_to_string(host_work.join("README.md")).unwrap(),
        "seed fixture\n"
    );
}

#[test]
fn seed_repo_refuses_paths_outside_the_workspace_roots_before_any_git_runs() {
    let (state, _) = dirs();
    let outside = tmpdir("ops-outside");
    let outside_repo = outside.join("r");
    fs::create_dir_all(&outside_repo).unwrap();
    git(&["init", "-q", "-b", "main"], &outside_repo);
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let tier_id = tier.id.clone();
    let core = shared();
    let opts =
        up_opts(json!({"seed_repo": {"path": outside_repo.to_string_lossy(), "ref": "main"}}));
    let r = core
        .lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), Some(&opts), Vec::new());
    let e = r.expect_err("outside seed must be refused");
    assert!(
        e.downcast_ref::<PathRefused>().is_some(),
        "PathRefused, got {e}"
    );
    assert!(e.to_string().contains("allowlisted root"), "{e}");
    assert!(
        !state
            .join("seeds")
            .join(format!("{tier_id}.bundle"))
            .exists(),
        "refusal fired before any bundle was created"
    );
    assert_eq!(core.lock().unwrap().repo, None);
}

#[test]
fn export_commits_returns_a_size_verified_bundle_and_refuses_unseeded_cores() {
    let (state, _) = dirs();
    let repo = make_seed_repo("export-src");
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_root = tier.host_root.clone();
    let host_work = tier.host_work();
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    let up = attach(&core, tier, Some(&opts));
    let base = up["seeded"]["base"].as_str().unwrap().to_string();

    fs::write(host_work.join("new.txt"), "exported\n").unwrap();
    git(&["add", "-A"], &host_work);
    git(
        &[
            "-c",
            "user.name=ops-test",
            "-c",
            "user.email=ops-test@local",
            "commit",
            "-qm",
            "ops: export me",
        ],
        &host_work,
    );
    let head = git(&["rev-parse", "HEAD"], &host_work).trim().to_string();

    let exports_dir = state.join("exports");
    let ex = Core::export_commits(&core, &json!({})).unwrap();
    assert_eq!(ex["head"], json!(head));
    assert_eq!(ex["base"], json!(base));
    assert_eq!(ex["ref"], json!("main"));
    assert!(!ex["commits"].as_array().unwrap().is_empty());
    assert!(ex["commits"][0]
        .as_str()
        .unwrap()
        .ends_with(" ops: export me"));
    assert_eq!(ex["dirty"], json!([]));
    let bundle = ex["bundle"].as_str().unwrap();
    assert!(
        bundle.starts_with(&format!("{}/", exports_dir.display())),
        "bundle lands under STATE/exports"
    );
    let folder = Path::new(bundle).parent().unwrap();
    assert_eq!(
        fs::metadata(folder).unwrap().permissions().mode() & 0o777,
        0o700,
        "the export folder is owner-only"
    );
    let bytes = ex["bytes"].as_u64().unwrap();
    assert_eq!(fs::metadata(bundle).unwrap().len(), bytes);
    assert_eq!(
        fs::metadata(host_root.join("sandbox/home/export.bundle"))
            .unwrap()
            .len(),
        bytes
    );

    // A core with a tier of the same shape but NO seed refuses without side effects.
    // Export dirs are named {tier_id}-{ts} and the suite's tests run in parallel against
    // one STATE, so a full before/after listing comparison races other tests' exports
    // (observed in CI: an ops-9-* dir landed mid-assertion). Assert on the bare core's
    // own tier id instead — the same attribution receipts_since uses for receipts.
    let bare = shared();
    let bare_tier = mapped_tier(HashMap::new(), "/sandbox");
    let bare_id = bare_tier.id.clone();
    attach(&bare, bare_tier, None);
    assert_eq!(bare.lock().unwrap().repo, None);
    let e = Core::export_commits(&bare, &json!({})).expect_err("unseeded export refused");
    assert!(e.to_string().contains("no seeded repo"), "{e}");
    let after: Vec<String> = fs::read_dir(&exports_dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert!(
        after.iter().all(|n| !n.starts_with(&format!("{bare_id}-"))),
        "the refusal created no export directory: {after:?}"
    );
}

/// Find the one receipt a check run wrote, matched by its (scrubbed) label — the suite's
/// tests run in parallel against one STATE, so new-file counting would race other tests'
/// receipts; content matching asserts the same behaviour without the race.
fn receipts_since(state: &Path, before: &[String], label: &str) -> PathBuf {
    let dir = state.join("receipts");
    let now: Vec<String> = if dir.exists() {
        fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect()
    } else {
        Vec::new()
    };
    let mut hits: Vec<PathBuf> = Vec::new();
    for f in now.iter().filter(|f| !before.contains(f)) {
        let p = dir.join(f);
        if let Ok(text) = fs::read_to_string(&p) {
            if let Ok(v) = serde_json::from_str::<Value>(&text) {
                if v.get("label").and_then(|x| x.as_str()) == Some(label) {
                    hits.push(p);
                }
            }
        }
    }
    assert_eq!(
        hits.len(),
        1,
        "exactly one receipt per check run with label {label:?} (saw {})",
        hits.len()
    );
    hits.pop().unwrap()
}

/// All receipt bodies currently in the receipts dir (for absence assertions by content).
fn receipt_bodies(state: &Path) -> Vec<Value> {
    let dir = state.join("receipts");
    if !dir.exists() {
        return Vec::new();
    }
    fs::read_dir(&dir)
        .unwrap()
        .filter_map(|e| {
            let p = e.unwrap().path();
            serde_json::from_str::<Value>(&fs::read_to_string(p).ok()?).ok()
        })
        .collect()
}

fn receipt_names(state: &Path) -> Vec<String> {
    let dir = state.join("receipts");
    if dir.exists() {
        fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect()
    } else {
        Vec::new()
    }
}

#[test]
fn run_check_gates_argv_and_cwd_runs_confined_and_receipts_every_run_at_0600() {
    let (state, _) = dirs();
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_work = tier.host_work();
    let core = shared();
    attach(&core, tier, None);

    // (1) argv[0] outside CHECK_BINS is refused — with the allowlist named — and writes no receipt.
    let e = Core::run_check(&core, &json!({"argv": ["curl", "http://example.invalid"]}))
        .err()
        .unwrap();
    assert!(
        e.to_string()
            .contains("run_check: curl is not allowlisted (npm, npx, node, python3, git)"),
        "{e}"
    );
    assert!(
        receipt_bodies(&state).iter().all(|b| b
            .get("argv")
            .and_then(|a| a.as_array())
            .map(|a| a[0] != json!("curl"))
            .unwrap_or(true)),
        "a refused argv writes no receipt"
    );

    // (2) a cwd escaping the workdir is refused before anything runs.
    let e = Core::run_check(
        &core,
        &json!({"argv": ["node", "-e", "process.stdout.write('hi')"], "cwd": "../escape"}),
    )
    .err()
    .unwrap();
    assert!(
        e.to_string()
            .contains("run_check: cwd must stay inside the workdir"),
        "{e}"
    );

    // (3) allowlisted run: confined to the tier workdir, receipted at 0600.
    let argv = [
        "node",
        "-e",
        "console.log('ops-ok'); console.log(process.cwd())",
    ];
    let before = receipt_names(&state);
    let ok = Core::run_check(
        &core,
        &json!({"argv": argv, "label": "node probe", "cwd": "."}),
    )
    .unwrap();
    assert_eq!(ok["code"], json!(0));
    assert_eq!(ok["cwd"], json!("/sandbox/work/."));
    assert_eq!(ok["tier"], json!("bwrap"));
    assert!(ok["stdoutTail"].as_str().unwrap().contains("ops-ok"));
    assert_eq!(
        ok["stdoutTail"]
            .as_str()
            .unwrap()
            .trim()
            .split('\n')
            .nth(1)
            .unwrap(),
        host_work.to_string_lossy()
    );
    let receipt = receipts_since(&state, &before, "node probe");
    assert_eq!(
        fs::metadata(&receipt).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let body: Value = serde_json::from_str(&fs::read_to_string(&receipt).unwrap()).unwrap();
    assert_eq!(body["label"], json!("node probe"));
    assert_eq!(body["argv"], json!(argv));
    assert_eq!(body["cwd"], json!("/sandbox/work/."));
    assert_eq!(body["code"], json!(0));
    assert!(body["ms"].is_number());
    assert!(body["stdoutTail"].as_str().unwrap().contains("ops-ok"));
    assert!(body["stderrTail"].is_string());
    assert!(body["startedAt"].is_string());
    assert!(body["endedAt"].is_string());
    assert_eq!(body["tier"], json!("bwrap"));

    // python3 variant with the default cwd.
    let before = receipt_names(&state);
    let py = Core::run_check(&core, &json!({"argv": ["python3", "-c", "print('py-ok')"]})).unwrap();
    assert_eq!(py["code"], json!(0));
    assert_eq!(py["cwd"], json!("/sandbox/work"));
    assert!(py["stdoutTail"].as_str().unwrap().contains("py-ok"));
    let py_body: Value = serde_json::from_str(
        &fs::read_to_string(receipts_since(&state, &before, "python3 -c print('py-ok')")).unwrap(),
    )
    .unwrap();
    assert_eq!(py_body["label"], json!("python3 -c print('py-ok')"));
    assert_eq!(py_body["cwd"], json!("/sandbox/work"));

    // (4) non-zero exits are reported in the result (not thrown) and receipted with the exit code.
    let before = receipt_names(&state);
    let fail = Core::run_check(&core, &json!({"argv": ["node", "-e", "process.exit(7)"]})).unwrap();
    assert_eq!(fail["code"], json!(7));
    let fail_body: Value = serde_json::from_str(
        &fs::read_to_string(receipts_since(&state, &before, "node -e process.exit(7)")).unwrap(),
    )
    .unwrap();
    assert_eq!(fail_body["code"], json!(7));
}

#[test]
fn py_deps_stages_importable_stubs_and_wires_pythonpath_through_the_sandbox_env_file() {
    let repo = make_seed_repo("pydeps-src");
    let fixture = ws_dir("ops-pydeps");
    fs::write(fixture.join("pytest.py"), "__version__ = '8.0.0-fixture'\n").unwrap();
    for m in ["starlette", "httpx"] {
        fs::create_dir_all(fixture.join(m)).unwrap();
        fs::write(
            fixture.join(m).join("__init__.py"),
            format!("{m} = 'fixture'\n"),
        )
        .unwrap();
    }
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_home = tier.host_home();
    let host_root = tier.host_root.clone();
    let core = shared();
    let opts = up_opts(
        json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}, "py_deps": fixture.to_string_lossy()}),
    );
    let up = attach(&core, tier, Some(&opts));
    assert_eq!(
        up["seeded"]["repo"],
        json!(repo.to_string_lossy()),
        "the seed part still ran in the same attach"
    );
    assert_eq!(up["pyDeps"]["dir"], json!("/sandbox/home/pydeps"));
    let pp = up["pyDeps"]["python_pytest"].as_str().unwrap();
    assert!(
        pp.ends_with(" 8.0.0-fixture"),
        "python version + stub pytest version: {pp}"
    );
    assert!(host_home.join("pydeps/pytest.py").exists());
    assert!(host_home.join("pydeps/starlette/__init__.py").exists());
    assert!(host_home.join("pydeps/httpx/__init__.py").exists());
    let env_text = fs::read_to_string(host_home.join(".omp-sandbox.env")).unwrap();
    let mapped = format!("{}/sandbox/home/pydeps", host_root.display());
    assert!(
        env_text
            .lines()
            .any(|l| l == format!("export PYTHONPATH={mapped}")),
        "PYTHONPATH export lands in .omp-sandbox.env:\n{env_text}"
    );
}

#[test]
fn run_stage_routes_plan_zai_and_sends_the_exact_gsd_prompt() {
    let (state, _) = dirs();
    let log = state.join("prompt-zai-plan.log");
    let mut env = HashMap::new();
    env.insert(
        "FAKE_OMP_PROMPT_LOG".to_string(),
        log.to_string_lossy().into_owned(),
    );
    let core = shared();
    attach(&core, mapped_tier(env, "/sandbox"), None);
    let a = Core::run_stage(
        &core,
        &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T1", "plan": "zai"}),
    )
    .unwrap();
    assert_eq!(a["plan"], json!("zai"));
    assert_eq!(a["model"], json!("zai/glm-5.3"));
    assert_eq!(a["fallback"], Value::Null);
    assert_eq!(a["command"], json!("gsd-plan-phase"));
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    answer_and_finish(&core, &stage_id);
    assert_eq!(
        fs::read_to_string(&log).unwrap(),
        "/gsd-plan-phase orchestrate workflowz ultrathink\n\nT1\n"
    );
}

#[test]
fn run_stage_routes_execute_zai_to_flash_with_no_fallback() {
    let core = shared();
    attach(&core, mapped_tier(HashMap::new(), "/sandbox"), None);
    let a = Core::run_stage(&core, &json!({"stage": "execute", "gsdCommand": "gsd-execute-phase", "task": "T2", "plan": "zai"})).unwrap();
    assert_eq!(a["plan"], json!("zai"));
    assert_eq!(a["model"], json!("zai/glm-5.3-flash"));
    assert_eq!(a["fallback"], Value::Null);
    answer_and_finish(&core, a["stageId"].as_str().unwrap());
}

#[test]
fn run_stage_keeps_chatgpt_default_with_zai_fallback_and_explicit_model_wins() {
    let core = shared();
    attach(&core, mapped_tier(HashMap::new(), "/sandbox"), None);
    let d = Core::run_stage(
        &core,
        &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T3"}),
    )
    .unwrap();
    assert_eq!(d["plan"], json!("chatgpt"));
    assert_eq!(d["model"], json!("openai-codex/gpt-6.1-sol"));
    assert_eq!(d["fallback"], json!("zai/glm-5.3"));
    answer_and_finish(&core, d["stageId"].as_str().unwrap());
    let m = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T4", "model": "zai/glm-5.3-flash"})).unwrap();
    assert_eq!(m["plan"], json!("chatgpt"));
    assert_eq!(m["model"], json!("zai/glm-5.3-flash"));
    assert_eq!(m["fallback"], json!("zai/glm-5.3"));
    answer_and_finish(&core, m["stageId"].as_str().unwrap());
}

#[test]
fn a_full_refs_heads_ref_seeds_a_real_branch_so_commits_are_exported() {
    let repo = make_seed_repo("full-ref-src");
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_work = tier.host_work();
    let core = shared();
    let opts =
        up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "refs/heads/main"}}));
    let up = attach(&core, tier, Some(&opts));
    assert_eq!(
        up["seeded"]["ref"],
        json!("main"),
        "refs/heads/<b> is shortened to the branch"
    );
    assert_eq!(
        git(&["symbolic-ref", "HEAD"], &host_work).trim(),
        "refs/heads/main"
    );
    fs::write(host_work.join("new.txt"), "work\n").unwrap();
    git(&["add", "new.txt"], &host_work);
    git(
        &[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@local",
            "commit",
            "-qm",
            "sandbox work",
        ],
        &host_work,
    );
    let ex = Core::export_commits(&core, &json!({})).unwrap();
    assert_eq!(ex["commits"].as_array().unwrap().len(), 1);
    assert_eq!(
        ex["head"],
        json!(git(&["rev-parse", "HEAD"], &host_work).trim())
    );
}

#[test]
fn export_commits_with_include_dirty_commits_uncommitted_edits() {
    let repo = make_seed_repo("dirty-export-src");
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_work = tier.host_work();
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    attach(&core, tier, Some(&opts));
    fs::write(host_work.join("left.txt"), "uncommitted\n").unwrap();
    let plain = Core::export_commits(&core, &json!({})).unwrap();
    assert_eq!(plain["bundle"], Value::Null);
    assert_eq!(plain["dirty"], json!(["?? left.txt"]));
    assert_eq!(plain["dirtyCommitted"], json!([]));
    let ex = Core::export_commits(&core, &json!({"includeDirty": true})).unwrap();
    assert_eq!(ex["dirtyCommitted"], json!(["?? left.txt"]));
    assert_eq!(ex["dirty"], json!([]));
    assert_eq!(ex["commits"].as_array().unwrap().len(), 1);
    assert!(ex["commits"][0]
        .as_str()
        .unwrap()
        .ends_with("omp-sandbox: edits the stage left uncommitted"));
    assert_eq!(
        git(&["show", "--name-only", "--format=", "HEAD"], &host_work).trim(),
        "left.txt"
    );
    let again = Core::export_commits(&core, &json!({"includeDirty": true})).unwrap();
    assert_eq!(again["dirtyCommitted"], json!([]));
    assert_eq!(again["commits"].as_array().unwrap().len(), 1);
}

#[test]
fn export_commits_follows_a_moved_branch_and_refuses_diverged_work_with_a_recovery_bundle() {
    let repo = make_seed_repo("moved-branch-src");
    let tier = mapped_tier(HashMap::new(), "/sandbox");
    let host_work = tier.host_work();
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    attach(&core, tier, Some(&opts));
    git(&["checkout", "-q", "-b", "feature/x"], &host_work);
    fs::write(host_work.join("feat.txt"), "feature work\n").unwrap();
    git(&["add", "feat.txt"], &host_work);
    git(
        &[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@local",
            "commit",
            "-qm",
            "feature work",
        ],
        &host_work,
    );
    let ex = Core::export_commits(&core, &json!({})).unwrap();
    assert_eq!(ex["movedFrom"], json!("feature/x"));
    assert_eq!(ex["commits"].as_array().unwrap().len(), 1);
    assert!(ex["commits"][0].as_str().unwrap().ends_with("feature work"));
    assert_eq!(
        ex["head"],
        json!(git(&["rev-parse", "HEAD"], &host_work).trim())
    );
    assert_eq!(
        git(&["rev-parse", "refs/heads/main"], &host_work).trim(),
        ex["head"].as_str().unwrap()
    );

    // Work that does not extend the seeded ref is refused, never reported as nothing new.
    let other = shared();
    let tier2 = mapped_tier(HashMap::new(), "/sandbox");
    let host_work2 = tier2.host_work();
    attach(&other, tier2, Some(&opts));
    git(&["checkout", "-q", "--orphan", "elsewhere"], &host_work2);
    fs::write(host_work2.join("lone.txt"), "unrelated\n").unwrap();
    git(&["add", "-A"], &host_work2);
    git(
        &[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@local",
            "commit",
            "-qm",
            "unrelated",
        ],
        &host_work2,
    );
    let e = Core::export_commits(&other, &json!({})).expect_err("diverged work refused");
    let msg = e.to_string();
    assert!(msg.contains("left main for elsewhere with work that does not extend it; nothing was exported (recovery bundle: /"), "{msg}");
    assert!(msg.contains("recovery.bundle)"), "{msg}");
}

#[test]
fn seed_refs_that_are_not_plain_branch_names_are_refused_before_any_git_runs() {
    assert_eq!(seed_ref("feature/x").unwrap(), "feature/x");
    assert_eq!(seed_ref("refs/heads/feature/x").unwrap(), "feature/x");
    for bad in [
        "refs/tags/v1",
        "refs/remotes/origin/main",
        "HEAD",
        "-x",
        "a..b",
        "a/.hidden",
        "x.lock",
        "a//b",
        "",
    ] {
        let e = seed_ref(bad).unwrap_err();
        assert!(e.contains("must be a branch name"), "{bad}: {e}");
    }
}

#[test]
fn seeding_py_deps_staging_and_export_use_the_tiers_own_home() {
    let repo = make_seed_repo("sbx-root-src");
    let fixture = ws_dir("ops-pydeps-sbx");
    fs::write(fixture.join("pytest.py"), "__version__ = '8.0.0-fixture'\n").unwrap();
    for m in ["starlette", "httpx"] {
        fs::create_dir_all(fixture.join(m)).unwrap();
        fs::write(fixture.join(m).join("__init__.py"), "").unwrap();
    }
    let refs = ws_dir("ops-refs");
    fs::write(refs.join("spec.md"), "spec\n").unwrap();
    let tier = mapped_tier(HashMap::new(), "/sbx");
    let tier_id = tier.id.clone();
    let host_root = tier.host_root.clone();
    let host_home = tier.host_home();
    let host_work = tier.host_work();
    let core = shared();
    let opts = up_opts(json!({
        "seed_repo": {"path": repo.to_string_lossy(), "ref": "main"},
        "py_deps": fixture.to_string_lossy(),
        "stage": [{"from": refs.to_string_lossy(), "to": "/sandbox/home/refs"}],
    }));
    let up = attach(&core, tier, Some(&opts));
    assert_eq!(
        git(&["rev-parse", "HEAD"], &host_work).trim(),
        up["seeded"]["base"].as_str().unwrap()
    );
    assert_eq!(up["pyDeps"]["dir"], json!("/sbx/home/pydeps"));
    assert!(host_home.join("pydeps/pytest.py").exists());
    let staged = up["staged"].as_array().unwrap();
    assert_eq!(staged.len(), 1);
    assert_eq!(staged[0]["to"], json!("/sbx/home/refs"));
    assert_eq!(staged[0]["files"], json!(1));
    assert_eq!(
        fs::read_to_string(host_home.join("refs/spec.md")).unwrap(),
        "spec\n"
    );
    let seeds = dirs().0.join("seeds");
    assert_eq!(
        fs::metadata(&seeds).unwrap().permissions().mode() & 0o777,
        0o700
    );
    let left: Vec<String> = fs::read_dir(&seeds)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with(&format!("{tier_id}-")) || n.starts_with(&format!("{tier_id}.")))
        .collect();
    assert!(
        left.is_empty(),
        "bundles and tarballs are removed once uploaded: {left:?}"
    );
    fs::write(host_work.join("b.txt"), "b\n").unwrap();
    git(&["add", "b.txt"], &host_work);
    git(
        &[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@local",
            "commit",
            "-qm",
            "b",
        ],
        &host_work,
    );
    let ex = Core::export_commits(&core, &json!({})).unwrap();
    assert_eq!(ex["commits"].as_array().unwrap().len(), 1);
    assert!(Path::new(ex["bundle"].as_str().unwrap()).exists());
    assert!(
        !host_root.join("sandbox").exists(),
        "nothing was written under a /sandbox path on this tier"
    );
}

#[test]
fn run_check_scrubs_the_exact_sandbox_secrets_and_credential_shapes() {
    let (state, _) = dirs();
    let core = shared();
    let plain = "plain-value-1234567"; // looks like nothing, but was handed to the sandbox
    let shaped = "sk-abcdefghijklmnopqrstuvwx"; // credential-shaped
    attach_secrets(
        &core,
        mapped_tier(HashMap::new(), "/sandbox"),
        None,
        vec![plain.to_string()],
    );
    let before = receipt_names(&state);
    let r = Core::run_check(&core, &json!({
        "argv": ["node", "-e", format!("console.log({}); console.error({})", serde_json::to_string(plain).unwrap(), serde_json::to_string(shaped).unwrap())],
        "label": format!("probe {plain}"),
    })).unwrap();
    let receipt = fs::read_to_string(receipts_since(&state, &before, "probe [redacted]")).unwrap();
    for text in [serde_json::to_string(&r).unwrap(), receipt] {
        assert!(!text.contains(plain), "exact secret value scrubbed");
        assert!(!text.contains(shaped), "credential-shaped value scrubbed");
    }
    assert!(r["stdoutTail"].as_str().unwrap().contains("[redacted]"));
}

#[test]
fn run_stage_only_falls_back_to_the_plan_the_caller_approved() {
    let core = shared();
    attach(&core, mapped_tier(HashMap::new(), "/sandbox"), None);
    let none = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "fallbackPlan": null})).unwrap();
    assert_eq!(none["fallback"], Value::Null, "null approves no fallback");
    answer_with(&core, none["stageId"].as_str().unwrap(), "French");
    let zai = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "fallbackPlan": "zai"})).unwrap();
    assert_eq!(zai["fallback"], json!("zai/glm-5.3"));
    answer_with(&core, zai["stageId"].as_str().unwrap(), "French");
    let e = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "plan": "zai", "fallbackPlan": "chatgpt"})).err().unwrap();
    assert!(e.to_string().contains("not this route's fallback"), "{e}");
    let tuned = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "fallbackPlan": "zai", "fallbackModel": "zai/glm-5.3-tuned"})).unwrap();
    assert_eq!(tuned["fallback"], json!("zai/glm-5.3-tuned"));
    answer_with(&core, tuned["stageId"].as_str().unwrap(), "French");
    let e = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "fallbackPlan": "zai", "fallbackModel": "openai-codex/gpt-6.1-sol"})).err().unwrap();
    assert!(e.to_string().contains("is not a zai model"), "{e}");
    let e = Core::run_stage(&core, &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "fallbackPlan": null, "fallbackModel": "zai/glm-5.3"})).err().unwrap();
    assert!(
        e.to_string().contains("without an approved fallback plan"),
        "{e}"
    );
}

#[test]
fn stage_text_errors_and_events_are_scrubbed_of_the_exact_passed_secret_values() {
    let core = shared();
    let secret = "plainvalue-q7Zr4kLm";
    attach_secrets(
        &core,
        mapped_tier(HashMap::new(), "/sandbox"),
        None,
        vec![secret.to_string()],
    );
    let events: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let ev = events.clone();
    core.lock()
        .unwrap()
        .events
        .on(Arc::new(move |e: Value| ev.lock().unwrap().push(e)));
    let a = Core::run_stage(
        &core,
        &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "plan": "zai"}),
    )
    .unwrap();
    answer_with(&core, a["stageId"].as_str().unwrap(), secret);
    let one = core
        .lock()
        .unwrap()
        .status(Some(a["stageId"].as_str().unwrap()))
        .unwrap();
    assert_eq!(one["finalText"], json!("picked [redacted]"));
    assert_eq!(one["lastText"], json!("picked [redacted]"));
    assert!(!serde_json::to_string(&*events.lock().unwrap())
        .unwrap()
        .contains(secret));
}

#[test]
fn status_carries_the_full_final_text_the_listing_keeps_the_short_preview() {
    let core = shared();
    attach(&core, mapped_tier(HashMap::new(), "/sandbox"), None);
    let long = format!("{}END", "x".repeat(5000));
    let a = Core::run_stage(
        &core,
        &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T", "plan": "zai"}),
    )
    .unwrap();
    answer_with(&core, a["stageId"].as_str().unwrap(), &long);
    let one = core
        .lock()
        .unwrap()
        .status(Some(a["stageId"].as_str().unwrap()))
        .unwrap();
    assert_eq!(
        one["finalText"],
        json!(format!("picked {long}")),
        "nothing dropped from the start of a long answer"
    );
    assert_eq!(one["lastText"].as_str().unwrap().chars().count(), 600);
    let all = core.lock().unwrap().status(None).unwrap();
    assert!(
        all["stages"][0].get("finalText").is_none(),
        "the listing has no finalText"
    );
}

#[test]
fn py_deps_and_stage_sources_outside_the_allowlist_never_enter_the_sandbox() {
    let outside = tmpdir("ops-outside");
    fs::write(outside.join("token"), "secret").unwrap();
    let inside = ws_dir("ops-inside");
    for opts in [
        json!({"py_deps": outside.to_string_lossy()}),
        json!({"stage": [{"from": outside.to_string_lossy(), "to": "/sandbox/home/x"}]}),
        json!({"stage": [{"from": inside.to_string_lossy(), "to": "/sandbox/home/.."}]}),
    ] {
        let tier = mapped_tier(HashMap::new(), "/sandbox");
        let host_home = tier.host_home();
        let core = shared();
        let r = core.lock().unwrap().attach_tier_for_tests(
            Box::new(tier),
            Some(&up_opts(opts.clone())),
            Vec::new(),
        );
        assert!(r.is_err(), "{opts} must be refused");
        assert!(!host_home.join("x/token").exists() && !host_home.join("pydeps/token").exists());
    }
}

#[test]
fn a_seed_checkout_that_prints_nothing_is_an_error_not_a_panic() {
    let repo = make_seed_repo("silent-src");
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    let mut tier = mapped_tier(HashMap::new(), "/sandbox");
    tier.silent_seed = true;
    let e = core
        .lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), Some(&opts), Vec::new())
        .expect_err("seed without output");
    assert!(
        e.to_string()
            .contains("seed checkout printed no base commit"),
        "{e}"
    );
}

#[test]
fn a_check_that_panics_is_an_error_and_frees_the_workdir() {
    let core = shared();
    let mut tier = mapped_tier(HashMap::new(), "/sandbox");
    tier.panic_on_node = true;
    attach(&core, tier, None);
    let e = Core::run_check(&core, &json!({"argv": ["node", "-v"]})).expect_err("panicking check");
    assert!(e.to_string().contains("panicked"), "{e}");
    Core::run_check(&core, &json!({"argv": ["git", "--version"]}))
        .expect("the workdir is free again");
}

#[test]
fn export_and_check_refuse_a_workdir_a_stage_is_still_using() {
    let repo = make_seed_repo("busy-src");
    let core = shared();
    let opts = up_opts(json!({"seed_repo": {"path": repo.to_string_lossy(), "ref": "main"}}));
    attach(&core, mapped_tier(HashMap::new(), "/sandbox"), Some(&opts));
    let a = Core::run_stage(
        &core,
        &json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "T"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap();
    wait_status(&core, stage_id, "waiting");
    let e = Core::export_commits(&core, &json!({"includeDirty": true}))
        .expect_err("export during a stage");
    assert!(e.to_string().contains("still waiting"), "{e}");
    let e =
        Core::run_check(&core, &json!({"argv": ["node", "-v"]})).expect_err("check during a stage");
    assert!(e.to_string().contains("still waiting"), "{e}");
    answer_and_finish(&core, stage_id);
}

#[test]
fn a_running_check_blocks_neither_status_nor_down_and_is_always_bounded() {
    // The fake tier's exec for node blocks until the tier is disposed, as a real check would.
    struct LatchTier {
        inner: MappedTier,
        latch: Arc<(Mutex<bool>, std::sync::Condvar)>,
        timeout_seen: Arc<Mutex<Option<u64>>>,
    }
    impl SandboxTier for LatchTier {
        fn name(&self) -> &'static str {
            "bwrap"
        }
        fn id(&self) -> &str {
            self.inner.id()
        }
        fn workdir(&self) -> String {
            self.inner.workdir()
        }
        fn sandbox_root(&self) -> String {
            self.inner.sandbox_root()
        }
        fn isolation(&self) -> &'static str {
            "none (test)"
        }
        fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr> {
            self.inner.start(env)
        }
        fn sandbox_agent(&self) -> (String, String) {
            self.inner.sandbox_agent()
        }
        fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
            self.inner.spawn_stdio(argv, opts)
        }
        fn exec(&self, argv: &[String], opts: &ExecOptsTier) -> Result<ExecResult, TierErr> {
            if argv[0] == "node" {
                *self.timeout_seen.lock().unwrap() = opts.timeout_ms;
                let (m, cv) = &*self.latch;
                let mut g = m.lock().unwrap();
                while !*g {
                    g = cv.wait(g).unwrap();
                }
                return Ok(ExecResult {
                    code: None,
                    stdout: String::new(),
                    stderr: "killed".into(),
                });
            }
            self.inner.exec(argv, opts)
        }
        fn download(&self, remote: &str, dir: &str) -> Option<Result<ExecResult, TierErr>> {
            self.inner.download(remote, dir)
        }
        fn owned(&self) -> Value {
            json!({})
        }
        fn dispose(&self) -> Vec<String> {
            let (m, cv) = &*self.latch;
            *m.lock().unwrap() = true;
            cv.notify_all();
            Vec::new()
        }
    }
    let latch = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
    let timeout_seen = Arc::new(Mutex::new(None));
    let tier = LatchTier {
        inner: mapped_tier(HashMap::new(), "/sandbox"),
        latch,
        timeout_seen: timeout_seen.clone(),
    };
    let core = shared();
    core.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), None, Vec::new())
        .expect("attach");
    let core2 = core.clone();
    let check = std::thread::spawn(move || {
        Core::run_check(
            &core2,
            &json!({"argv": ["node", "-e", "setInterval(() => {}, 1000)"], "timeout_ms": 0}),
        )
        .map_err(|e| e.to_string())
    });
    let t0 = Instant::now();
    while timeout_seen.lock().unwrap().is_none() {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "check never started"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(
        *timeout_seen.lock().unwrap(),
        Some(CHECK_TIMEOUT_MS),
        "0 is not 'no limit'"
    );
    assert_eq!(
        core.lock().unwrap().status(None).unwrap()["tier"],
        json!("bwrap"),
        "status answers during a check"
    );
    let e = Core::run_check(&core, &json!({"argv": ["git", "status"]})).expect_err("second check");
    assert!(
        e.to_string().contains("another run_check is in progress"),
        "{e}"
    );
    let e = Core::export_commits(&core, &json!({})).expect_err("export during a check");
    assert!(
        e.to_string().contains("another run_check is in progress"),
        "{e}"
    );
    let out = Core::down_core(&core);
    assert_eq!(out.leftovers, Vec::<String>::new());
    let r = check.join().unwrap().expect("check completes");
    assert_eq!(
        r["code"],
        Value::Null,
        "the check settled with the tier teardown"
    );
}
