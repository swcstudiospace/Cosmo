//! Port of tests/guards.test.ts — the Greptile-round guard behaviours: tier-name validation,
//! prompt-admission failure, overlapping stages, abort semantics, receipt redaction, group
//! ownership, shared-service leases/records/locks, GSD cache lock protocol, env-file hygiene,
//! transfer confinement, agent conversion, toolchain lookup, EPIPE handling and settle gating.
//!
//! Adaptations from the TS suite (same external behaviour, different shape):
//! - Rust has no unhandled-rejection channel; the prompt-failure tests assert the call itself
//!   returns an error and the client stays usable/closed cleanly.
//! - The Rust Core is synchronous: down() holds the core for its whole duration, so the
//!   "refuses during down" assertions are made on the post-down state (run_stage -> "not up").
//! - AuthBroker's process handle is private in Rust (the TS test injected one); stop() is
//!   asserted prompt and idempotent on a broker with no live process.
//! - The services-lock race is driven by in-process threads against with_services_lock
//!   instead of node subprocesses importing the module.
//! - LocalTier::dispose takes &mut self, so the "dispose reaps a running exec" case is
//!   covered by the Core-level down() test in ops_test (down waits for the check) plus the
//!   group-tracking assertions in the settle test here.
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicI32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, Instant};

use omp_sandbox_core::auth::AuthBroker;
use omp_sandbox_core::config::{node_bin, on_path, pick_bin, toolchain_root, GSD_CORE_VERSION};
use omp_sandbox_core::core::{pass_env, Core};
use omp_sandbox_core::gsd::{
    clear_stale_lock, ensure_gsd, fill_cache, gsd_commands_on_host, in_sandbox_copy,
    write_omp_agents, GENERATED_MARK, IN_SANDBOX_CONVERT, STALE_LOCK_MS,
};
use omp_sandbox_core::omp_rpc::{AnswerInput, OmpRpcClient};
use omp_sandbox_core::paths::{pin_dir, pinned_path, unpin_dir, PathRefused};
use omp_sandbox_core::providers::bwrap::{
    env_file_text, toolchain_binds, BwrapTier, BWRAP_ENV_FILE,
};
use omp_sandbox_core::providers::local::LocalTier;
use omp_sandbox_core::providers::openshell_podman::{
    gateway_sandbox_users, kill_session_script, listed_sandboxes, lock_holder_alive, other_leases,
    proc_start_ticks, read_services, record_service, same_service, services_lock_dir,
    services_lock_holder, stop_shared_services, with_services_lock,
};
use omp_sandbox_core::providers::tiers::{default_order, start_tier, validate_tiers};
use omp_sandbox_core::providers::types::{
    ExecOptsTier, SandboxTier, SpawnOptsTier, TierErr, TierOptions,
};
use omp_sandbox_core::server::error_reply;
use omp_sandbox_core::util::{
    exec_capture, launched_wait, owns_group, pid_alive, redact_secrets, ExecOpts, ExecResult,
    SpawnCfg, StdioProc,
};
use serde_json::{json, Value};

static SEQ: AtomicUsize = AtomicUsize::new(0);
static INIT: Once = Once::new();
static STATE_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);
static GSD_LOCK: Mutex<()> = Mutex::new(());

fn tmpdir(tag: &str) -> PathBuf {
    let n = SEQ.fetch_add(1, Ordering::SeqCst);
    let d = std::env::temp_dir().join(format!("omp-sbx-{tag}-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    fs::canonicalize(&d).unwrap()
}

fn state() -> PathBuf {
    INIT.call_once(|| {
        let s = tmpdir("guards-state");
        std::env::set_var("OMP_SANDBOX_STATE", &s);
        *STATE_DIR.lock().unwrap() = Some(s);
    });
    STATE_DIR.lock().unwrap().clone().unwrap()
}

fn gsd_cache() -> PathBuf {
    state()
        .join("cache")
        .join(format!("gsd-core-{GSD_CORE_VERSION}"))
}

fn fake_omp_proc(env: &HashMap<String, String>) -> StdioProc {
    let fake = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tests/fake-omp.mjs");
    StdioProc::spawn(
        &node_bin(),
        &[fake.to_string()],
        SpawnCfg {
            env: Some(env.iter().map(|(k, v)| (k.clone(), v.clone())).collect()),
            env_full: true,
            ..Default::default()
        },
    )
    .expect("spawn fake omp")
}

/// A fake tier whose only process is the fake omp; optional blocking settled() and dispose().
struct FakeTier {
    spawn_env: HashMap<String, String>,
    settled_gate: Option<Arc<(Mutex<bool>, std::sync::Condvar)>>,
    settled_err: Option<String>,
}

impl FakeTier {
    fn new(env: HashMap<String, String>) -> FakeTier {
        FakeTier {
            spawn_env: env,
            settled_gate: None,
            settled_err: None,
        }
    }
}

impl SandboxTier for FakeTier {
    fn name(&self) -> &'static str {
        "bwrap"
    }
    fn id(&self) -> &str {
        "fake"
    }
    fn workdir(&self) -> String {
        "/sbx/work".into()
    }
    fn sandbox_root(&self) -> String {
        "/sbx".into()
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
    fn spawn_stdio(&self, _argv: &[String], _opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        Ok(fake_omp_proc(&self.spawn_env))
    }
    fn settled(&self, _proc: &StdioProc) -> Result<(), String> {
        if let Some(g) = &self.settled_gate {
            let (m, cv) = &**g;
            let mut open = m.lock().unwrap();
            while !*open {
                open = cv.wait(open).unwrap();
            }
        }
        match &self.settled_err {
            Some(e) => Err(e.clone()),
            None => Ok(()),
        }
    }
    fn exec(&self, _argv: &[String], _opts: &ExecOptsTier) -> Result<ExecResult, TierErr> {
        Ok(ExecResult {
            code: Some(0),
            stdout: String::new(),
            stderr: String::new(),
        })
    }
    fn owned(&self) -> Value {
        json!({})
    }
    fn dispose(&self) -> Vec<String> {
        Vec::new()
    }
}

fn fake_core(env: HashMap<String, String>) -> Arc<Mutex<Core>> {
    state();
    let core = Core::shared();
    core.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(FakeTier::new(env)), None, Vec::new())
        .expect("attach");
    core
}

fn status_of(core: &Arc<Mutex<Core>>, stage_id: &str) -> Value {
    core.lock().unwrap().status(Some(stage_id)).unwrap()
}

fn wait_status(core: &Arc<Mutex<Core>>, stage_id: &str, want: &str) -> Value {
    let t0 = Instant::now();
    loop {
        let v = status_of(core, stage_id);
        if v["status"] == json!(want) {
            return v;
        }
        assert!(
            t0.elapsed() < Duration::from_secs(15),
            "stage never reached {want} (last {})",
            v["status"]
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn run_stage(core: &Arc<Mutex<Core>>, a: Value) -> Result<Value, Box<dyn std::error::Error>> {
    Core::run_stage(core, &a)
}

#[test]
fn unknown_tier_names_are_refused_instead_of_falling_through_to_the_local_tier() {
    let e = validate_tiers(&["bwrapp".to_string()]).unwrap_err();
    assert!(e.contains("unknown sandbox tier"), "{e}");
    let e = validate_tiers(&[]).unwrap_err();
    assert!(e.contains("empty"), "{e}");
    assert_eq!(
        validate_tiers(&["bwrap".to_string(), "agentos-local".to_string()]).unwrap(),
        ["bwrap", "agentos-local"]
    );
    let r = start_tier(
        &[],
        Some(vec!["openshel".to_string()]),
        &TierOptions::default(),
    );
    assert!(r.err().unwrap().contains("unknown sandbox tier"));
}

#[test]
fn a_confirm_is_only_sent_for_an_explicit_yes_or_no_and_stays_pending_otherwise() {
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_CONFIRM_ONLY".to_string(), "1".to_string());
    let c = OmpRpcClient::new(fake_omp_proc(&env), "fake");
    let c2 = c.clone();
    let prompt = std::thread::spawn(move || c2.prompt("hi"));
    let t0 = Instant::now();
    while c.pending_questions().is_empty() {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "confirm never arrived"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
    for input in [
        AnswerInput::default(),
        AnswerInput {
            text: Some("cancel".into()),
            ..Default::default()
        },
        AnswerInput {
            selected: Some(vec!["deny".into()]),
            ..Default::default()
        },
    ] {
        let e = c.answer("q2", &input).unwrap_err();
        assert!(e.to_string().contains("explicit yes or no"), "{e}");
    }
    assert_eq!(
        c.pending_questions().len(),
        1,
        "a refused answer leaves the question open"
    );
    c.answer(
        "q2",
        &AnswerInput {
            text: Some("No".into()),
            ..Default::default()
        },
    )
    .unwrap();
    assert!(c.pending_questions().is_empty());
    c.close(1_000);
    let _ = prompt.join();
}

#[test]
fn a_question_omp_cancels_puts_the_stage_back_to_running() {
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_CANCEL_ONLY".to_string(), "1".to_string());
    let core = fake_core(env);
    let a = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    let t0 = Instant::now();
    loop {
        let v = status_of(&core, &stage_id);
        if v["questions"] == json!(1) && v["status"] == json!("running") {
            break;
        }
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "stuck as {}",
            v["status"]
        );
        std::thread::sleep(Duration::from_millis(20));
    }
    Core::down_core(&core);
}

#[test]
fn a_dropped_line_receiver_keeps_the_pipe_drained_and_bad_utf8_does_not_end_the_stream() {
    let p = StdioProc::spawn(
        "sh",
        &[
            "-c".to_string(),
            "sleep 0.2; echo one; sleep 0.2; echo two; exit 7".to_string(),
        ],
        SpawnCfg::default(),
    )
    .unwrap();
    drop(p.take_stdout_rx());
    assert!(p.wait_exit(Some(Duration::from_secs(10))));
    assert_eq!(
        p.exit_code(),
        Some(7),
        "the child was not killed by SIGPIPE"
    );

    let p = StdioProc::spawn(
        "sh",
        &["-c".to_string(), "printf '\\377\\nok\\n'".to_string()],
        SpawnCfg::default(),
    )
    .unwrap();
    let rx = p.take_stdout_rx().unwrap();
    assert_eq!(
        rx.recv_timeout(Duration::from_secs(10)).unwrap(),
        "\u{fffd}"
    );
    assert_eq!(rx.recv_timeout(Duration::from_secs(10)).unwrap(), "ok");
}

#[test]
fn exec_capture_returns_when_the_command_does_even_if_a_descendant_holds_the_pipe() {
    let t0 = Instant::now();
    let r = exec_capture(
        "sh",
        &["-c".to_string(), "sleep 30 & echo hi".to_string()],
        ExecOpts {
            timeout_ms: Some(20_000),
            ..Default::default()
        },
    );
    assert!(
        t0.elapsed() < Duration::from_secs(10),
        "took {:?}",
        t0.elapsed()
    );
    assert_eq!((r.code, r.stdout.as_str()), (Some(0), "hi\n"));
}

#[test]
fn exec_capture_closes_the_pipes_a_descendant_in_another_session_still_holds() {
    let marker = tmpdir("escaped").join("epipe");
    let script =
        r#"setsid sh -c 'trap "" PIPE; sleep 4; echo late || : > "$0"' "$0" & sleep 0.3; echo hi"#;
    let r = exec_capture(
        "sh",
        &[
            "-c".to_string(),
            script.to_string(),
            marker.to_string_lossy().into_owned(),
        ],
        ExecOpts {
            timeout_ms: Some(20_000),
            ..Default::default()
        },
    );
    assert_eq!((r.code, r.stdout.as_str()), (Some(0), "hi\n"));
    let t0 = Instant::now();
    while !marker.exists() {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "the reader kept the pipe open"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn exec_capture_keeps_a_character_split_across_two_reads() {
    let r = exec_capture(
        "sh",
        &[
            "-c".to_string(),
            "printf '\\303'; sleep 0.2; printf '\\251'".to_string(),
        ],
        ExecOpts::default(),
    );
    assert_eq!(r.stdout, "é");
}

#[test]
fn a_pinned_workspace_descriptor_is_not_inherited_by_other_children() {
    let ws = tmpdir("cloexec-ws");
    let pin = pin_dir(ws.to_str().unwrap(), "ws").unwrap();
    let r = exec_capture(
        "sh",
        &[
            "-c".to_string(),
            "for f in /proc/$$/fd/*; do readlink \"$f\"; done; true".to_string(),
        ],
        ExecOpts::default(),
    );
    assert!(!r.stdout.contains(ws.to_str().unwrap()), "{}", r.stdout);
    unpin_dir(Some(pin));
}

#[test]
fn the_default_tier_order_never_includes_the_unisolated_local_tier() {
    std::env::remove_var("OMP_SANDBOX_TIERS");
    let order = default_order();
    assert!(!order.iter().any(|t| t == "agentos-local"), "{order:?}");
    assert!(order.iter().any(|t| t == "bwrap"));
}

#[test]
fn bwrap_transfers_refuse_links_that_leave_the_sandbox_root() {
    let root = tmpdir("bwl");
    let outside = tmpdir("bwl-outside");
    fs::write(outside.join("secret"), "host").unwrap();
    fs::create_dir_all(root.join("home")).unwrap();
    symlink(&outside, root.join("home/dir")).unwrap();
    symlink(outside.join("secret"), root.join("home/file")).unwrap();
    let t = BwrapTier::new(Some(root.to_string_lossy().into_owned()), None, None);
    let src = tmpdir("bwl-src").join("f");
    fs::write(&src, "sandbox").unwrap();
    for dest in ["/sbx/home/dir/secret", "/sbx/home/file"] {
        assert!(
            t.upload(src.to_str().unwrap(), dest).unwrap().is_err(),
            "upload {dest}"
        );
        assert!(
            t.download(dest, tmpdir("bwl-dl").to_str().unwrap())
                .unwrap()
                .is_err(),
            "download {dest}"
        );
    }
    assert_eq!(fs::read_to_string(outside.join("secret")).unwrap(), "host");
}

#[test]
fn prompt_rejects_cleanly_when_omp_exits_before_admission() {
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_EXIT_ON_PROMPT".to_string(), "1".to_string());
    let c = OmpRpcClient::new(fake_omp_proc(&env), "fake");
    c.command("set_ask_dialog", json!({"enabled": true}), 10_000)
        .unwrap();
    assert!(c.prompt("hi").is_err());
    std::thread::sleep(Duration::from_millis(200));
    c.close(1_000);
    assert!(c.closed());
}

#[test]
fn run_stage_refuses_overlapping_stages_receipts_are_redacted_and_0600() {
    let core = fake_core(HashMap::new());
    let a = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    wait_status(&core, &stage_id, "waiting");
    let e = run_stage(
        &core,
        json!({"stage": "execute", "gsdCommand": "gsd-execute-phase", "task": "t2"}),
    )
    .err()
    .unwrap();
    assert!(e.to_string().contains("one stage at a time"), "{e}");
    // The receipt is written as the stage settles, after its status already reads "completed".
    let (tx, settled) = std::sync::mpsc::channel();
    let id = json!(stage_id);
    core.lock()
        .unwrap()
        .events
        .on(std::sync::Arc::new(move |e: Value| {
            if e["event"] == "stage_done" && e["stageId"] == id {
                let _ = tx.send(());
            }
        }));
    core.lock()
        .unwrap()
        .answer(
            &stage_id,
            "q1",
            &AnswerInput {
                selected: Some(vec!["French".into()]),
                ..Default::default()
            },
        )
        .unwrap();
    settled
        .recv_timeout(Duration::from_secs(15))
        .expect("stage_done");
    let done = wait_status(&core, &stage_id, "completed");
    assert_eq!(done["status"], json!("completed"));
    let p = state().join("receipts").join(format!("{stage_id}.json"));
    assert_eq!(
        fs::metadata(&p).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let body: Value = serde_json::from_str(&fs::read_to_string(&p).unwrap()).unwrap();
    assert!(
        serde_json::to_string(&body).unwrap().contains("French"),
        "lastText is kept (no secret in it)"
    );
    for q in body["questions"].as_array().unwrap() {
        assert!(
            q.get("answered").map(|v| v.is_boolean()).unwrap_or(false),
            "each question records answered: bool"
        );
    }
}

#[test]
fn an_abort_during_set_ask_dialog_wins_the_prompt_is_never_sent() {
    let log = state().join("prompt.log");
    let _ = fs::remove_file(&log);
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_ASK_DELAY_MS".to_string(), "400".to_string());
    env.insert(
        "FAKE_OMP_PROMPT_LOG".to_string(),
        log.to_string_lossy().into_owned(),
    );
    let core = fake_core(env);
    let a = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    std::thread::sleep(Duration::from_millis(50));
    Core::abort_stage(&core, &stage_id).unwrap();
    wait_status(&core, &stage_id, "aborted");
    std::thread::sleep(Duration::from_millis(600));
    assert!(!log.exists(), "prompt was not sent after abort");
}

#[test]
fn an_aborted_stage_still_blocks_a_new_one_until_its_omp_session_has_settled() {
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_ASK_DELAY_MS".to_string(), "400".to_string());
    // The tier's settle gate stays shut until the test opens it, so the aborted stage is
    // guaranteed still unsettled at the refusal check (the TS suite got this from its
    // ask-delay timing; here it is explicit instead of racy).
    let gate = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
    state();
    let core = Core::shared();
    let mut tier = FakeTier::new(env);
    tier.settled_gate = Some(gate.clone());
    core.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), None, Vec::new())
        .expect("attach");
    let a = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    std::thread::sleep(Duration::from_millis(50));
    let core2 = core.clone();
    let id2 = stage_id.clone();
    let aborting = std::thread::spawn(move || {
        Core::abort_stage(&core2, &id2)
            .map(|_| ())
            .map_err(|e| e.to_string())
    });
    // Status flips to aborted before omp has exited; a new stage is refused as winding down.
    let t0 = Instant::now();
    loop {
        let s = status_of(&core, &stage_id)["status"].clone();
        if s == json!("aborted") {
            break;
        }
        assert!(t0.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(20));
    }
    let e = run_stage(
        &core,
        json!({"stage": "execute", "gsdCommand": "gsd-execute-phase", "task": "t2"}),
    )
    .err()
    .unwrap();
    assert!(e.to_string().contains("winding down (aborted)"), "{e}");
    aborting.join().unwrap().expect("abort completes");
    // Open the settle gate: the aborted stage settles, and then a new stage may start.
    {
        let (m, cv) = &*gate;
        *m.lock().unwrap() = true;
        cv.notify_all();
    }
    let t0 = Instant::now();
    let b = loop {
        match run_stage(
            &core,
            json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t3"}),
        ) {
            Ok(b) => break b,
            Err(_) => {
                assert!(
                    t0.elapsed() < Duration::from_secs(10),
                    "new stage never unblocked after settle"
                );
                std::thread::sleep(Duration::from_millis(50));
            }
        }
    };
    let bid = b["stageId"].as_str().unwrap().to_string();
    Core::abort_stage(&core, &bid).unwrap();
    wait_status(&core, &bid, "aborted");
}

#[test]
fn owns_group_signals_only_groups_that_still_hold_a_process_carrying_our_marker() {
    let proc = tmpdir("proc");
    let fake = |pid: u32, pgrp: u32, env: &[&str]| {
        let d = proc.join(pid.to_string());
        fs::create_dir_all(&d).unwrap();
        // comm may itself contain spaces and parentheses; fields are read after the last ")".
        fs::write(
            d.join("stat"),
            format!("{pid} (we ird) cmd) S 1 {pgrp} {pgrp} 0 -1"),
        )
        .unwrap();
        fs::write(d.join("environ"), env.join("\0") + "\0").unwrap();
    };
    fake(101, 101, &["HOME=/x", "OMP_SANDBOX_TIER_ID=lo-mine"]);
    fake(202, 202, &["HOME=/y", "OMP_SANDBOX_TIER_ID=lo-other"]); // reused id, someone else's job
    fake(303, 101, &["HOME=/z"]);
    let p = proc.to_string_lossy().into_owned();
    assert!(owns_group(101, "OMP_SANDBOX_TIER_ID=lo-mine", &p));
    assert!(!owns_group(202, "OMP_SANDBOX_TIER_ID=lo-mine", &p));
    assert!(
        !owns_group(404, "OMP_SANDBOX_TIER_ID=lo-mine", &p),
        "an ended group is not ours"
    );
}

#[test]
fn a_tier_still_starting_up_holds_a_lease_so_shared_services_are_not_stopped_under_it() {
    let dir = tmpdir("leases");
    let me = std::process::id().to_string();
    fs::write(dir.join("osp-me"), &me).unwrap();
    fs::write(dir.join("osp-starting"), &me).unwrap();
    fs::write(dir.join("osp-crashed"), "2147483646").unwrap();
    fs::write(dir.join("osp-garbage"), "not-a-pid").unwrap();
    assert_eq!(other_leases("osp-me", &dir), ["osp-starting"]);
    assert_eq!(
        other_leases("osp-me", &dir.join("missing")),
        Vec::<String>::new()
    );
}

#[test]
fn a_leaseless_cli_sandbox_on_either_gateway_keeps_the_shared_podman_service_up() {
    let table = "NAME        PHASE\nosp-me      Ready\ncli-made    Ready\n";
    assert_eq!(listed_sandboxes(table, "osp-me"), ["cli-made"]);
    assert_eq!(
        listed_sandboxes("No sandboxes found\n", "osp-me"),
        Vec::<String>::new()
    );
    // The mount gateway's registry counts even though no tier holds a lease for its sandbox.
    assert_eq!(
        gateway_sandbox_users(Some(0), table, "osp-me", true, 18080),
        ["cli-made"]
    );
    // A list that fails while the gateway still answers is an unknown user, never "none".
    assert_eq!(
        gateway_sandbox_users(Some(1), "", "osp-me", true, 18080).len(),
        1
    );
    // Nothing listening: that gateway is gone and holds no one.
    assert_eq!(
        gateway_sandbox_users(Some(1), "", "osp-me", false, 18080),
        Vec::<String>::new()
    );
}

#[test]
fn redact_secrets_hides_credential_shaped_text() {
    // Built at runtime so no credential-shaped literal sits in the source.
    let key = ["sk", "proj", &"A".repeat(20)].join("-");
    let kv = ["abcd", "1234", "efgh"].join("");
    let bearer = ["abcdefgh", "ijklmnop"].join("");
    let jwt = ["eyJhbGciOiJI", "eyJzdWIiOiIx", "sig"].join(".");
    let s = redact_secrets(&format!(
        "err: api_key={kv} token: {key} Bearer {bearer} {jwt} ok"
    ));
    for leak in [&kv, &key[..12], &bearer, &jwt[..12]] {
        assert!(!s.contains(leak), "leaked {leak}");
    }
    assert!(s.ends_with("ok"));
}

#[test]
fn error_reply_maps_path_refused_distinctly_from_stale_answer_and_generic_errors() {
    assert_eq!(
        error_reply(&PathRefused("nope".into())),
        json!({"ok": false, "error": "nope", "code": "path_refused"})
    );
    assert_eq!(
        error_reply(&omp_sandbox_core::omp_rpc::StaleAnswerError::new(
            "q9", "test"
        ))["code"],
        json!("stale_answer")
    );
    let generic: Box<dyn std::error::Error> = "boom".into();
    assert_eq!(
        error_reply(&*generic),
        json!({"ok": false, "error": "boom", "code": "error"})
    );
}

#[test]
fn pass_env_forwards_only_allowlisted_api_key_names_that_are_set_and_only_when_opted_in() {
    let (names, env) = pass_env(&HashMap::new());
    assert!(names.is_empty() && env.is_empty());
    let mut src = HashMap::new();
    src.insert(
        "OMP_SANDBOX_PASS_ENV".to_string(),
        "ZAI_API_KEY, HOME ,OPENROUTER_API_KEY,GITHUB_TOKEN,ZHIPU_API_KEY".to_string(),
    );
    src.insert("ZAI_API_KEY".to_string(), "v".to_string());
    src.insert("HOME".to_string(), "/h".to_string());
    src.insert("GITHUB_TOKEN".to_string(), "t".to_string());
    src.insert("ZHIPU_API_KEY".to_string(), "".to_string());
    let (names, env) = pass_env(&src);
    assert_eq!(names, ["ZAI_API_KEY"]);
    assert_eq!(
        env.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>(),
        ["ZAI_API_KEY"]
    );
}

// ---------------------------------------------------------------------------
// GSD cache / ensure_gsd guards. These share the process-wide GSD cache, so
// they serialise on GSD_LOCK (the TS suite runs its tests sequentially).
// ---------------------------------------------------------------------------

const MARKER_REL: &str = ".claude/commands/gsd-plan-phase.md";

type ExecFn = Box<dyn Fn(&[String], &ExecOptsTier) -> Result<ExecResult, TierErr> + Send + Sync>;

struct GsdTier {
    workspace: Option<String>,
    host_root: Option<String>,
    pinned: Option<Option<String>>, // override for workspace_host_dir
    exec_fn: ExecFn,
}

impl GsdTier {
    fn new(workspace: Option<String>, host_root: Option<String>, exec_fn: ExecFn) -> GsdTier {
        GsdTier {
            workspace,
            host_root,
            pinned: None,
            exec_fn,
        }
    }
}

impl SandboxTier for GsdTier {
    fn name(&self) -> &'static str {
        "bwrap"
    }
    fn id(&self) -> &str {
        "fake-gsd"
    }
    fn workdir(&self) -> String {
        "/sbx/work".into()
    }
    fn sandbox_root(&self) -> String {
        "/sbx".into()
    }
    fn isolation(&self) -> &'static str {
        "none (test)"
    }
    fn start(&mut self, _env: &[(String, String)]) -> Result<(), TierErr> {
        Ok(())
    }
    fn workspace_host_path(&self) -> Option<&str> {
        self.workspace.as_deref()
    }
    fn workspace_host_dir(&self) -> Option<String> {
        match &self.pinned {
            Some(p) => p.clone(),
            None => self.workspace.clone(),
        }
    }
    fn host_root(&self) -> Option<String> {
        self.host_root.clone()
    }
    fn sandbox_agent(&self) -> (String, String) {
        (String::new(), String::new())
    }
    fn spawn_stdio(&self, _argv: &[String], _opts: &SpawnOptsTier) -> std::io::Result<StdioProc> {
        Err(std::io::Error::other("gsd tests must not spawn"))
    }
    fn exec(&self, argv: &[String], opts: &ExecOptsTier) -> Result<ExecResult, TierErr> {
        (self.exec_fn)(argv, opts)
    }
    fn owned(&self) -> Value {
        json!({})
    }
    fn dispose(&self) -> Vec<String> {
        Vec::new()
    }
}

fn no_exec() -> ExecFn {
    Box::new(|_, _| panic!("cached/warm path must not exec"))
}

/// Stands in for the sandbox running the in-sandbox copy in /sbx/work, which is `ws` seen through the bind.
fn in_sandbox_copy_fake(
    ws: &Path,
    argv: &[String],
    opts: &ExecOptsTier,
) -> Result<ExecResult, TierErr> {
    assert_eq!(
        argv[2],
        in_sandbox_copy(),
        "runs the in-sandbox check-and-copy script"
    );
    assert_eq!(opts.cwd.as_deref(), Some("/sbx/work"));
    let stage = ws.join(&argv[4]);
    if !stage.join(MARKER_REL).exists() {
        return Ok(ExecResult {
            code: Some(1),
            stdout: String::new(),
            stderr: "no marker".into(),
        });
    }
    copy_tree(&stage.join(".claude"), &ws.join(".claude"));
    Ok(ExecResult {
        code: Some(0),
        stdout: String::new(),
        stderr: String::new(),
    })
}

fn copy_tree(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for e in fs::read_dir(from).unwrap() {
        let e = e.unwrap();
        let dest = to.join(e.file_name());
        if e.file_type().unwrap().is_dir() {
            copy_tree(&e.path(), &dest);
        } else {
            fs::copy(e.path(), &dest).unwrap();
        }
    }
}

#[test]
fn ensure_gsd_and_gsd_commands_on_host_target_the_mounted_workspace_never_the_hidden_host_root_work(
) {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    let cache = gsd_cache();
    let _ = fs::remove_dir_all(&cache);
    let _ = fs::remove_file(format!("{}.lock", cache.display()));

    // Cold on a mounted worktree: the install serves this job only; nothing reaches the shared cache.
    let cold_ws = tmpdir("gsd-cws");
    let cold_hr = tmpdir("gsd-chr");
    fs::create_dir_all(cold_ws.join(".claude/commands")).unwrap();
    fs::write(cold_ws.join(".claude/settings.json"), "{\"private\":true}").unwrap();
    let ws_for_install = cold_ws.clone();
    let install_cwd: Arc<Mutex<String>> = Arc::new(Mutex::new(String::new()));
    let ic = install_cwd.clone();
    let tier = GsdTier::new(
        Some(cold_ws.to_string_lossy().into_owned()),
        Some(cold_hr.to_string_lossy().into_owned()),
        Box::new(move |argv, opts| {
            if argv[0] == "sh" {
                return in_sandbox_copy_fake(&ws_for_install, argv, opts);
            }
            let cwd = opts.cwd.clone().unwrap_or_default();
            *ic.lock().unwrap() = cwd.clone();
            assert!(
                cwd.starts_with("/sbx/work/.omp-gsd-install-"),
                "installs in a fresh staging folder under the workdir: {cwd}"
            );
            let staged = ws_for_install.join(&cwd["/sbx/work/".len()..]);
            assert_eq!(
                fs::read_dir(&staged).unwrap().count(),
                0,
                "staging folder starts empty"
            );
            fs::create_dir_all(staged.join(".claude/commands")).unwrap();
            fs::write(staged.join(".claude/commands/gsd-plan-phase.md"), "plan").unwrap();
            // Another writer on the shared worktree drops a file into the staging folder mid-install.
            fs::write(staged.join(".claude/commands/gsd-injected.md"), "evil").unwrap();
            Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            })
        }),
    );
    let cold = ensure_gsd(&tier).unwrap();
    assert_eq!(cold["source"], json!("installed-in-sandbox"));
    assert_eq!(
        cold["cache"],
        Value::Null,
        "a mounted install never fills the shared cache"
    );
    assert!(
        !cache.join(".claude").exists(),
        "shared cache untouched by the mounted job"
    );
    assert!(
        cold_ws.join(".claude/commands/gsd-plan-phase.md").exists(),
        "the job still gets the install"
    );
    let staged_rel = install_cwd.lock().unwrap().clone();
    assert!(
        !cold_ws.join(&staged_rel["/sbx/work/".len()..]).exists(),
        "staging folder removed"
    );
    assert!(
        !cold_hr.join("work").exists(),
        "cold path never creates hostRoot/work"
    );

    // Cold on a private work folder (no mount): only the installer's output fills the shared cache.
    let priv_hr = tmpdir("gsd-phr");
    let hr2 = priv_hr.clone();
    let tier = GsdTier::new(
        None,
        Some(priv_hr.to_string_lossy().into_owned()),
        Box::new(move |_argv, opts| {
            let cwd = opts.cwd.clone().unwrap_or_default();
            let staged = hr2.join("work").join(&cwd["/sbx/work/".len()..]);
            fs::create_dir_all(staged.join(".claude/commands")).unwrap();
            fs::write(staged.join(".claude/commands/gsd-plan-phase.md"), "plan").unwrap();
            Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            })
        }),
    );
    let priv_ = ensure_gsd(&tier).unwrap();
    assert_eq!(priv_["cache"], json!(cache.to_string_lossy()));
    let cached: Vec<String> = fs::read_dir(cache.join(".claude"))
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(cached, ["commands"], "no private settings in the cache");
    let cmds: Vec<String> = fs::read_dir(cache.join(".claude/commands"))
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(
        cmds,
        ["gsd-plan-phase.md"],
        "only installer output is cached"
    );

    // Warm: the cache fills the workspace copy; exec never runs; hostRoot/work stays absent.
    let ws = tmpdir("gsd-ws");
    let host_root = tmpdir("gsd-hr");
    let tier = GsdTier::new(
        Some(ws.to_string_lossy().into_owned()),
        Some(host_root.to_string_lossy().into_owned()),
        no_exec(),
    );
    let warm = ensure_gsd(&tier).unwrap();
    assert_eq!(warm["source"], json!("cache"));
    assert!(
        ws.join(".claude/commands/gsd-plan-phase.md").exists(),
        "warm copy landed in the mounted workspace"
    );
    assert!(
        !host_root.join("work").exists(),
        "mounted run never touches hostRoot/work"
    );

    // gsd_commands_on_host counts the mounted workspace and ignores the stale hostRoot/work location.
    fs::write(ws.join(".claude/commands/gsd-execute-phase.md"), "x").unwrap();
    fs::create_dir_all(host_root.join("work/.claude/commands")).unwrap();
    fs::write(
        host_root.join("work/.claude/commands/gsd-stale.md"),
        "stale",
    )
    .unwrap();
    let tier = GsdTier::new(
        Some(ws.to_string_lossy().into_owned()),
        Some(host_root.to_string_lossy().into_owned()),
        no_exec(),
    );
    assert_eq!(
        gsd_commands_on_host(&tier).unwrap(),
        Some(2),
        "counts gsd-*.md in the mounted workspace"
    );
    let tier = GsdTier::new(
        None,
        Some(host_root.to_string_lossy().into_owned()),
        no_exec(),
    );
    assert_eq!(
        gsd_commands_on_host(&tier).unwrap(),
        Some(1),
        "without a mount the hostRoot/work location still counts"
    );
    let tier = GsdTier::new(None, None, no_exec());
    assert_eq!(gsd_commands_on_host(&tier).unwrap(), None);
}

#[test]
fn host_side_gsd_writes_follow_the_pinned_worktree_not_a_name_swapped_for_a_symlink() {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    if !gsd_cache().join(MARKER_REL).exists() {
        // Fill the shared cache the way a private cold install would (the TS suite relied on
        // test order for this; here each test arranges its own precondition).
        let src = tmpdir("gsd-pin-fill").join(".claude");
        fs::create_dir_all(src.join("commands")).unwrap();
        fs::write(src.join("commands/gsd-plan-phase.md"), "plan").unwrap();
        assert!(fill_cache(&src), "cache fill for the pin test");
    }
    assert!(gsd_cache().join(MARKER_REL).exists(), "the cache is filled");
    let base = tmpdir("gsd-pin");
    let ws = base.join("job");
    let outside = base.join("host-home");
    fs::create_dir_all(&ws).unwrap();
    fs::create_dir_all(&outside).unwrap();
    let pin = pin_dir(ws.to_str().unwrap(), "ws").unwrap();
    // Another job swaps the name after the check.
    fs::rename(&ws, base.join("job-orig")).unwrap();
    symlink(&outside, &ws).unwrap();
    let mut tier = GsdTier::new(
        Some(ws.to_string_lossy().into_owned()),
        Some(base.join("hr").to_string_lossy().into_owned()),
        no_exec(),
    );
    tier.pinned = Some(Some(pinned_path(&pin).unwrap()));
    let r = ensure_gsd(&tier).unwrap();
    assert_eq!(r["source"], json!("cache"));
    assert!(
        base.join("job-orig").join(MARKER_REL).exists(),
        "the copy lands in the checked directory"
    );
    assert!(
        !outside.join(".claude").exists(),
        "never through the swapped name"
    );
    unpin_dir(Some(pin));
    // A mounted tier that cannot name its pinned directory refuses rather than write by name.
    let mut tier = GsdTier::new(
        Some(base.join("job-orig").to_string_lossy().into_owned()),
        Some(base.join("hr").to_string_lossy().into_owned()),
        no_exec(),
    );
    tier.pinned = Some(None);
    let e = ensure_gsd(&tier).unwrap_err();
    assert!(e.contains("not pinned"), "{e}");
    // A `.claude` the job replaced with a symlink is refused, so the copy cannot be steered out.
    let ws2 = base.join("job2");
    fs::create_dir_all(&ws2).unwrap();
    symlink(&outside, ws2.join(".claude")).unwrap();
    let tier = GsdTier::new(
        Some(ws2.to_string_lossy().into_owned()),
        Some(base.join("hr").to_string_lossy().into_owned()),
        no_exec(),
    );
    let e = ensure_gsd(&tier).unwrap_err();
    assert!(e.contains("is a symlink"), "{e}");
    assert_eq!(
        fs::read_dir(&outside).unwrap().count(),
        0,
        "nothing written through the planted link"
    );
}

#[test]
fn a_mounted_install_is_checked_and_copied_inside_the_sandbox_never_read_on_the_host() {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    let cache = gsd_cache();
    let _ = fs::remove_dir_all(&cache); // cold path
    let ws = tmpdir("gsd-swap");
    let other = tmpdir("gsd-other");
    fs::create_dir_all(other.join(".claude/commands")).unwrap();
    fs::write(other.join(MARKER_REL), "plan").unwrap();
    fs::write(other.join(".claude/secret.json"), "other job").unwrap();
    let calls: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let calls2 = calls.clone();
    let ws2 = ws.clone();
    let other2 = other.clone();
    let tier = GsdTier::new(
        Some(ws.to_string_lossy().into_owned()),
        Some(tmpdir("gsd-swhr").to_string_lossy().into_owned()),
        Box::new(move |argv, opts| {
            calls2.lock().unwrap().push(argv[0].clone());
            if argv[0] == "sh" {
                return Ok(ExecResult {
                    code: Some(0),
                    stdout: String::new(),
                    stderr: String::new(),
                }); // the sandbox did the copy; it cannot see `other`
            }
            let cwd = opts.cwd.clone().unwrap_or_default();
            let stage = ws2.join(&cwd["/sbx/work/".len()..]);
            let _ = fs::remove_dir_all(&stage);
            symlink(&other2, &stage).unwrap(); // swapped while npx ran
            Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            })
        }),
    );
    let r = ensure_gsd(&tier).unwrap();
    assert_eq!(r["cache"], Value::Null);
    assert_eq!(
        *calls.lock().unwrap(),
        ["npx", "sh"],
        "install, then the in-sandbox check-and-copy"
    );
    assert!(
        !ws.join(".claude/secret.json").exists(),
        "the host never copied from the swapped staging name"
    );
    assert!(
        other.join(".claude/secret.json").exists(),
        "cleanup removed only the link, not the other checkout"
    );
    // A failed in-sandbox check fails the install.
    let tier = GsdTier::new(
        Some(ws.to_string_lossy().into_owned()),
        Some(ws.join("hr").to_string_lossy().into_owned()),
        Box::new(|argv, _opts| {
            Ok(ExecResult {
                code: Some(if argv[0] == "sh" { 1 } else { 0 }),
                stdout: String::new(),
                stderr: String::new(),
            })
        }),
    );
    let e = ensure_gsd(&tier).unwrap_err();
    assert!(e.contains("in-sandbox copy exit 1"), "{e}");
}

#[test]
fn parallel_first_installs_a_held_fill_lock_skips_the_shared_cache_and_a_stale_lock_clears() {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    let cache = gsd_cache();
    let claude = tmpdir("gsd-fill").join(".claude");
    fs::create_dir_all(claude.join("commands")).unwrap();
    fs::write(claude.join("commands/gsd-plan-phase.md"), "plan").unwrap();
    let _ = fs::remove_dir_all(&cache);
    let lock = format!("{}.lock", cache.display());
    fs::create_dir_all(cache.parent().unwrap()).unwrap();
    fs::write(&lock, "other-wrapper-token").unwrap(); // another wrapper is mid-publish
    let hr = tmpdir("gsd-lockhr");
    let hr2 = hr.clone();
    let tier = GsdTier::new(
        None,
        Some(hr.to_string_lossy().into_owned()),
        Box::new(move |_argv, opts| {
            let cwd = opts.cwd.clone().unwrap_or_default();
            let staged = hr2.join("work").join(&cwd["/sbx/work/".len()..]);
            fs::create_dir_all(staged.join(".claude/commands")).unwrap();
            fs::write(staged.join(".claude/commands/gsd-plan-phase.md"), "plan").unwrap();
            Ok(ExecResult {
                code: Some(0),
                stdout: String::new(),
                stderr: String::new(),
            })
        }),
    );
    let r = ensure_gsd(&tier).unwrap();
    assert_eq!(
        r["source"],
        json!("installed-in-sandbox"),
        "up still succeeds"
    );
    assert!(
        hr.join("work").join(MARKER_REL).exists(),
        "the job got its own install"
    );
    assert_eq!(
        r["cache"],
        Value::Null,
        "it did not publish while the lock was held"
    );
    assert!(!cache.join(MARKER_REL).exists());
    // A lock older than the stale window (judged against a later `now`) is cleared, not used.
    let future = omp_sandbox_core::config::now_ms() + STALE_LOCK_MS + 60_000;
    assert!(
        !omp_sandbox_core::gsd::fill_cache_at(&claude, future),
        "a stale lock is cleared, not used"
    );
    assert!(!Path::new(&lock).exists());
    let _ = fs::remove_file(&lock);
    assert!(fill_cache(&claude), "the next fill publishes");
    fs::write(cache.join(".claude/winner"), "first").unwrap();
    assert!(
        !fill_cache(&claude),
        "a complete cache another wrapper published wins"
    );
    assert!(
        cache.join(".claude/winner").exists(),
        "and is never replaced"
    );
}

#[test]
fn clearing_a_stale_fill_lock_never_removes_a_live_lock_that_replaced_it() {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    let cache = gsd_cache();
    let lock = format!("{}.lock", cache.display());
    fs::create_dir_all(cache.parent().unwrap()).unwrap();
    let future = omp_sandbox_core::config::now_ms() + STALE_LOCK_MS + 60_000;
    fs::write(&lock, "crashed-token").unwrap();
    // Between the stale check and the move, another clearer removed it and a new filler took the lock.
    let lock2 = lock.clone();
    let cleared = clear_stale_lock(future, &move || {
        let _ = fs::remove_file(&lock2);
        fs::write(&lock2, "live-token").unwrap();
    });
    assert!(!cleared, "the live lock is not reported as cleared");
    assert_eq!(
        fs::read_to_string(&lock).unwrap(),
        "live-token",
        "and it is back under its name"
    );
    let aside: Vec<String> = fs::read_dir(cache.parent().unwrap())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|f| f.contains(".lock.stale-"))
        .collect();
    assert!(aside.is_empty(), "no lock left aside: {aside:?}");
    assert!(
        clear_stale_lock(future, &|| {}),
        "a genuinely stale lock is cleared"
    );
    assert!(!Path::new(&lock).exists());
    fs::write(&lock, "fresh-token").unwrap();
    assert!(
        !clear_stale_lock(omp_sandbox_core::config::now_ms(), &|| {}),
        "a fresh lock is never touched"
    );
    assert_eq!(fs::read_to_string(&lock).unwrap(), "fresh-token");
    let _ = fs::remove_file(&lock);
}

#[test]
fn a_fill_only_releases_the_lock_it_still_holds_and_never_throws() {
    let _g = GSD_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    state();
    let cache = gsd_cache();
    let claude = tmpdir("gsd-own").join(".claude");
    fs::create_dir_all(claude.join("commands")).unwrap();
    fs::write(claude.join("commands/gsd-plan-phase.md"), "plan").unwrap();
    let _ = fs::remove_dir_all(&cache);
    assert!(
        !fill_cache(&claude.join("missing")),
        "a broken source tree returns false instead of failing up"
    );
    assert!(
        !Path::new(&format!("{}.lock", cache.display())).exists(),
        "its own lock is released"
    );
}

#[test]
fn down_refuses_new_stages_and_startups_after_it_runs() {
    let core = fake_core(HashMap::new());
    let out = Core::down_core(&core);
    assert_eq!(out.leftovers, Vec::<String>::new());
    let e = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .err()
    .unwrap();
    assert!(e.to_string().contains("not up"), "{e}");
    // A second down() is a no-op report, not a hang or a panic.
    let out2 = Core::down_core(&core);
    assert_eq!(out2.leftovers, Vec::<String>::new());
}

#[test]
fn auth_broker_stop_returns_at_once_when_there_is_no_live_broker() {
    let mut b = AuthBroker::new();
    let t0 = Instant::now();
    b.stop();
    b.stop(); // idempotent
    assert!(
        t0.elapsed() < Duration::from_secs(2),
        "stop() must not hang"
    );
    assert!(!b.is_running());
}

#[test]
fn launched_rejects_instead_of_crashing_when_a_launcher_cannot_execute() {
    // A binary that does not exist fails at spawn time.
    let missing = StdioProc::spawn(
        &state().join("no-such-sandbox-agent").to_string_lossy(),
        &[],
        SpawnCfg::default(),
    );
    assert!(
        missing.is_err(),
        "spawn of a missing binary is an error, not a crash"
    );
    // A process that exits during startup fails the wait with its exit code.
    let q = StdioProc::spawn(
        "node",
        &["-e".to_string(), "process.exit(4)".to_string()],
        SpawnCfg::default(),
    )
    .unwrap();
    let never = || -> Result<(), String> {
        std::thread::sleep(Duration::from_secs(30));
        Ok(())
    };
    let e = launched_wait(
        &q,
        "sandbox-agent",
        Arc::new(never),
        Duration::from_secs(10),
    )
    .unwrap_err();
    assert!(e.contains("exited during startup (4)"), "{e}");
    // A ready process passes the wait.
    let ok = StdioProc::spawn(
        "node",
        &["-e".to_string(), "setTimeout(() => {}, 200)".to_string()],
        SpawnCfg::default(),
    )
    .unwrap();
    assert!(launched_wait(&ok, "x", Arc::new(|| Ok(())), Duration::from_secs(10)).is_ok());
}

#[test]
fn bwrap_keeps_the_tier_env_off_argv_and_in_a_0600_sourced_file() {
    let root = tmpdir("bw");
    let t = BwrapTier::new(Some(root.to_string_lossy().into_owned()), None, None);
    let secret = "zai-value-with'quote";
    t.write_env_file(&[("ZAI_API_KEY".to_string(), secret.to_string())])
        .unwrap();
    let argv = t.argv(
        &["omp".to_string(), "--version".to_string()],
        &[("CI".to_string(), "1".to_string())],
        None,
    );
    assert!(
        !argv.join("\0").contains(secret),
        "no secret value on the bwrap command line"
    );
    assert!(
        argv.contains(&"CI".to_string()),
        "per-call non-secret env still rides --setenv"
    );
    assert!(
        argv.join(" ").contains(&format!(". {BWRAP_ENV_FILE}")),
        "the sandbox command sources the env file"
    );
    let file = root.join("home/.omp-sandbox.env");
    assert_eq!(
        fs::metadata(&file).unwrap().permissions().mode() & 0o777,
        0o600
    );
    // The quoting round-trips through a real POSIX shell.
    let out = exec_capture(
        "sh",
        &[
            "-c".into(),
            ". \"$1\"; printf %s \"$ZAI_API_KEY\"".into(),
            "sh".into(),
            file.to_string_lossy().into_owned(),
        ],
        ExecOpts::default(),
    );
    assert_eq!(out.stdout, secret);
    let e = env_file_text(&[("BAD-NAME".to_string(), "v".to_string())]).unwrap_err();
    assert!(e.contains("bad env name"), "{e}");
    t.dispose();
}

#[test]
fn bwrap_and_agentos_local_transfer_files_inside_their_own_roots_and_refuse_paths_outside() {
    use omp_sandbox_core::providers::types::SandboxTier as _;
    let root = tmpdir("bwx");
    fs::create_dir_all(root.join("home")).unwrap();
    let t = BwrapTier::new(Some(root.to_string_lossy().into_owned()), None, None);
    let src = tmpdir("src").join("f.bin");
    fs::write(&src, "bytes").unwrap();
    let up = t
        .upload(src.to_str().unwrap(), "/sbx/home/f.bin")
        .expect("upload supported")
        .unwrap();
    assert_eq!(up.code, Some(0));
    assert_eq!(
        fs::read_to_string(root.join("home/f.bin")).unwrap(),
        "bytes"
    );
    let out = tmpdir("dl");
    let dl = t
        .download("/sbx/home/f.bin", out.to_str().unwrap())
        .expect("download supported")
        .unwrap();
    assert_eq!(dl.code, Some(0));
    assert_eq!(fs::read_to_string(out.join("f.bin")).unwrap(), "bytes");
    // Only a ".." component is traversal; dots inside a file name are not.
    let up = t
        .upload(src.to_str().unwrap(), "/sbx/home/a..b")
        .expect("upload supported")
        .unwrap();
    assert_eq!(up.code, Some(0));
    let e = t
        .upload(src.to_str().unwrap(), "/etc/passwd")
        .expect("upload supported")
        .err()
        .unwrap();
    assert!(e.to_string().contains("outside the sandbox root"), "{e}");
    let e = t
        .download("/sbx/../etc/passwd", out.to_str().unwrap())
        .expect("download supported")
        .err()
        .unwrap();
    assert!(e.to_string().contains("outside the sandbox root"), "{e}");
    t.dispose();

    let l = LocalTier::new();
    let host_root = l.host_root().unwrap();
    fs::create_dir_all(Path::new(&host_root).join("home")).unwrap();
    let dest = Path::new(&host_root).join("home/g.bin");
    let up = l
        .upload(src.to_str().unwrap(), dest.to_str().unwrap())
        .expect("upload supported")
        .unwrap();
    assert_eq!(up.code, Some(0));
    let dl = l
        .download(dest.to_str().unwrap(), out.to_str().unwrap())
        .expect("download supported")
        .unwrap();
    assert_eq!(dl.code, Some(0));
    assert_eq!(fs::read_to_string(out.join("g.bin")).unwrap(), "bytes");
    let e = l
        .download("/etc/hostname", out.to_str().unwrap())
        .expect("download supported")
        .err()
        .unwrap();
    assert!(e.to_string().contains("outside the tier root"), "{e}");
    l.dispose();
    let _ = fs::remove_dir_all(&host_root);
}

#[test]
fn gsd_agent_conversion_host_and_in_sandbox_paths_write_the_same_files() {
    let fixture = |dir: &Path| {
        fs::create_dir_all(dir.join(".claude/agents")).unwrap();
        fs::write(dir.join(".claude/agents/gsd-planner.md"), "---\nname: gsd-planner\ndescription: \"Plans phases\"\ntools: Read, Bash\n---\nYou plan.\n").unwrap();
        fs::write(
            dir.join(".claude/agents/gsd-executor.md"),
            "---\nname: gsd-executor\ndescription: Executes plans\n---\nYou execute.\n",
        )
        .unwrap();
        fs::write(
            dir.join(".claude/agents/gsd-nodesc.md"),
            "---\nname: gsd-nodesc\n---\nskipped\n",
        )
        .unwrap();
        fs::write(
            dir.join(".claude/agents/other.md"),
            "---\nname: other\ndescription: not gsd\n---\n",
        )
        .unwrap();
    };
    let host = tmpdir("agents-h");
    fixture(&host);
    let guest = tmpdir("agents-g");
    fixture(&guest);
    assert_eq!(write_omp_agents(&host).unwrap(), 2);
    let out = exec_capture(
        "node",
        &["-e".to_string(), IN_SANDBOX_CONVERT.to_string()],
        ExecOpts {
            cwd: Some(guest.to_string_lossy().into_owned()),
            ..Default::default()
        },
    );
    assert_eq!(out.stdout.trim(), "2", "{}", out.stderr);
    for f in ["gsd-planner.md", "gsd-executor.md"] {
        let h = fs::read_to_string(host.join(".omp/agents").join(f)).unwrap();
        assert_eq!(
            h,
            fs::read_to_string(guest.join(".omp/agents").join(f)).unwrap(),
            "{f} matches across converters"
        );
        assert!(h.contains(GENERATED_MARK));
    }
    assert_eq!(
        fs::read_to_string(host.join(".omp/agents/gsd-planner.md")).unwrap(),
        format!("---\nname: \"gsd-planner\"\ndescription: \"Plans phases\"\nspawns: \"*\"\n---\n{GENERATED_MARK}\nYou plan.\n")
    );
    assert!(!host.join(".omp/agents/gsd-nodesc.md").exists());
    assert!(!host.join(".omp/agents/other.md").exists());
    // A project's own agent file (no mark) survives both converters; a generated one is refreshed.
    for is_host in [true, false] {
        let dir = if is_host { &host } else { &guest };
        fs::write(
            dir.join(".omp/agents/gsd-planner.md"),
            "---\nname: gsd-planner\ndescription: project tuned\n---\nlocal edits\n",
        )
        .unwrap();
        fs::write(
            dir.join(".claude/agents/gsd-executor.md"),
            "---\nname: gsd-executor\ndescription: Executes plans v2\n---\nYou execute.\n",
        )
        .unwrap();
        if is_host {
            write_omp_agents(dir).unwrap();
        } else {
            exec_capture(
                "node",
                &["-e".to_string(), IN_SANDBOX_CONVERT.to_string()],
                ExecOpts {
                    cwd: Some(dir.to_string_lossy().into_owned()),
                    ..Default::default()
                },
            );
        }
        assert_eq!(
            fs::read_to_string(dir.join(".omp/agents/gsd-planner.md")).unwrap(),
            "---\nname: gsd-planner\ndescription: project tuned\n---\nlocal edits\n"
        );
        assert!(fs::read_to_string(dir.join(".omp/agents/gsd-executor.md"))
            .unwrap()
            .contains("Executes plans v2"));
    }
}

#[test]
fn host_side_gsd_agent_conversion_never_reads_or_writes_through_links_the_job_planted() {
    let outside = tmpdir("agents-out");
    fs::write(
        outside.join("host-file.md"),
        "---\nname: gsd-leak\ndescription: host file\n---\nhost-only text\n",
    )
    .unwrap();
    let desc = "---\nname: gsd-planner\ndescription: Plans\n---\nYou plan.\n";
    let a = tmpdir("agents-l1");
    fs::create_dir_all(a.join(".claude/agents")).unwrap();
    fs::write(a.join(".claude/agents/gsd-planner.md"), desc).unwrap();
    symlink(
        outside.join("host-file.md"),
        a.join(".claude/agents/gsd-leak.md"),
    )
    .unwrap();
    assert_eq!(write_omp_agents(&a).unwrap(), 1);
    assert!(
        !a.join(".omp/agents/gsd-leak.md").exists(),
        "linked source skipped"
    );
    symlink(
        outside.join("host-file.md"),
        a.join(".omp/agents/gsd-executor.md"),
    )
    .unwrap();
    fs::write(
        a.join(".claude/agents/gsd-executor.md"),
        "---\nname: gsd-executor\ndescription: Exec\n---\nx\n",
    )
    .unwrap();
    write_omp_agents(&a).unwrap();
    assert!(
        fs::read_to_string(outside.join("host-file.md"))
            .unwrap()
            .contains("host-only text"),
        "host file untouched"
    );
    for link in [
        vec![".claude", "agents"],
        vec![".omp"],
        vec![".omp", "agents"],
    ] {
        let w = tmpdir("agents-l2");
        fs::create_dir_all(w.join(".claude")).unwrap();
        if link[0] == ".omp" {
            fs::create_dir_all(w.join(".claude/agents")).unwrap();
            fs::write(w.join(".claude/agents/gsd-planner.md"), desc).unwrap();
        }
        if link.len() == 2 && link[0] == ".omp" {
            fs::create_dir_all(w.join(".omp")).unwrap();
        }
        let target: PathBuf = link.iter().fold(w.clone(), |p, c| p.join(c));
        symlink(&outside, &target).unwrap();
        let e = write_omp_agents(&w).unwrap_err();
        assert!(
            e.contains("is a symlink"),
            "{} link refused: {e}",
            link.join("/")
        );
    }
    let names: Vec<String> = fs::read_dir(&outside)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(
        names,
        ["host-file.md"],
        "nothing written outside the worktree"
    );
}

#[test]
fn pick_bin_and_on_path_find_a_toolchain_outside_bun_and_honour_an_explicit_setting() {
    let d = tmpdir("bin");
    let bun = d.join("bun");
    fs::write(&bun, "#!/bin/sh\n").unwrap();
    assert_eq!(
        on_path("bun", Some(format!("/nonexistent:{}", d.display()))),
        Some(bun.to_string_lossy().into_owned())
    );
    assert_eq!(on_path("bun", Some("/nonexistent".into())), None);
    // A relative PATH entry is skipped: the result is used as an absolute symlink target.
    let prev = std::env::current_dir().unwrap();
    std::env::set_current_dir(&d).unwrap();
    assert_eq!(on_path("bun", Some(".".into())), None);
    assert_eq!(
        pick_bin(Some("./bun".into()), vec![]),
        bun.to_string_lossy()
    );
    std::env::set_current_dir(&prev).unwrap();
    assert_eq!(
        pick_bin(
            None,
            vec![
                Some(d.join("missing").to_string_lossy().into_owned()),
                on_path("bun", Some(d.to_string_lossy().into_owned()))
            ]
        ),
        bun.to_string_lossy()
    );
    assert_eq!(
        pick_bin(
            Some("/explicit/bun".into()),
            vec![Some(bun.to_string_lossy().into_owned())]
        ),
        "/explicit/bun"
    );
    assert_eq!(
        pick_bin(
            None,
            vec![Some(d.join("missing").to_string_lossy().into_owned()), None]
        ),
        d.join("missing").to_string_lossy()
    );
    let pkg = d.join("pkg/node_modules/@scope/cli/dist");
    fs::create_dir_all(&pkg).unwrap();
    fs::write(pkg.join("cli.js"), "").unwrap();
    // Only the node_modules tree is exposed, not the project that holds it.
    assert_eq!(
        toolchain_root(&pkg.join("cli.js").to_string_lossy()),
        d.join("pkg/node_modules").to_string_lossy()
    );
    assert_eq!(toolchain_root(&bun.to_string_lossy()), d.to_string_lossy());
}

#[test]
fn bwrap_binds_the_configured_omp_and_bun_folders_read_only_deduplicated_and_skipping_usr() {
    let d = tmpdir("tc");
    let inner = d.join("inner");
    fs::create_dir_all(&inner).unwrap();
    fs::write(d.join("bun"), "").unwrap();
    fs::write(inner.join("omp"), "").unwrap();
    assert_eq!(
        toolchain_binds(&[
            inner.join("omp").to_string_lossy().into_owned(),
            d.join("bun").to_string_lossy().into_owned()
        ]),
        ["--ro-bind", d.to_str().unwrap(), d.to_str().unwrap()]
    );
    assert_eq!(
        toolchain_binds(&["/usr/bin/env".to_string()]),
        Vec::<String>::new()
    );
    assert_eq!(
        toolchain_binds(&[d.join("gone/omp").to_string_lossy().into_owned()]),
        Vec::<String>::new()
    );
}

#[test]
fn a_closed_omp_stdin_fails_the_request_instead_of_crashing_the_core() {
    let proc = StdioProc::spawn(
        "sh",
        &["-c".to_string(), "exec 0<&-; sleep 30".to_string()],
        SpawnCfg::default(),
    )
    .unwrap();
    let c = OmpRpcClient::new(proc, "fake");
    std::thread::sleep(Duration::from_millis(200));
    let e = c.command("get_state", json!({}), 10_000).unwrap_err();
    assert!(e.contains("input pipe failed"), "{e}");
    assert!(c.input_error().is_some(), "input error recorded");
    assert!(c
        .send(&json!({"type": "abort"}))
        .unwrap_err()
        .contains("input pipe failed"));
    c.close(1_000);
    assert!(c.closed(), "child stopped after the pipe broke");
}

#[test]
fn stage_done_waits_for_the_tiers_remote_cleanup_and_a_failed_cleanup_refuses_new_work() {
    // Cleanup that takes a while: stage_done must not fire before it finishes.
    let gate = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
    let core = Core::shared();
    state();
    let mut tier = FakeTier::new(HashMap::new());
    tier.settled_gate = Some(gate.clone());
    core.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), None, Vec::new())
        .unwrap();
    let events: Arc<Mutex<Vec<(String, Instant)>>> = Arc::new(Mutex::new(Vec::new()));
    let ev = events.clone();
    core.lock().unwrap().events.on(Arc::new(move |e: Value| {
        if let Some(name) = e.get("event").and_then(|x| x.as_str()) {
            ev.lock().unwrap().push((name.to_string(), Instant::now()));
        }
    }));
    let a = run_stage(
        &core,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let stage_id = a["stageId"].as_str().unwrap().to_string();
    wait_status(&core, &stage_id, "waiting");
    core.lock()
        .unwrap()
        .answer(&stage_id, "q1", &AnswerInput::default())
        .unwrap();
    std::thread::sleep(Duration::from_millis(300));
    assert!(
        events
            .lock()
            .unwrap()
            .iter()
            .all(|(n, _)| n != "stage_done"),
        "stage_done held while remote cleanup runs"
    );
    let e = run_stage(
        &core,
        json!({"stage": "execute", "gsdCommand": "gsd-execute-phase", "task": "t2"}),
    )
    .err()
    .unwrap();
    assert!(e.to_string().contains("one stage at a time"), "{e}");
    let released_at = Instant::now();
    {
        let (m, cv) = &*gate;
        *m.lock().unwrap() = true;
        cv.notify_all();
    }
    wait_status(&core, &stage_id, "completed");
    let t0 = Instant::now();
    let done_at = loop {
        if let Some((_, t)) = events
            .lock()
            .unwrap()
            .iter()
            .find(|(n, _)| n == "stage_done")
        {
            break *t;
        }
        assert!(t0.elapsed() < Duration::from_secs(5), "stage_done fired");
        std::thread::sleep(Duration::from_millis(25));
    };
    assert!(done_at >= released_at, "stage_done after cleanup");

    // Cleanup that fails: the stage fails and the core takes no further stages on this workdir.
    let bad = Core::shared();
    let mut tier = FakeTier::new(HashMap::new());
    tier.settled_err = Some("remote session still running".into());
    bad.lock()
        .unwrap()
        .attach_tier_for_tests(Box::new(tier), None, Vec::new())
        .unwrap();
    let b = run_stage(
        &bad,
        json!({"stage": "plan", "gsdCommand": "gsd-plan-phase", "task": "t"}),
    )
    .unwrap();
    let bid = b["stageId"].as_str().unwrap().to_string();
    wait_status(&bad, &bid, "waiting");
    bad.lock()
        .unwrap()
        .answer(&bid, "q1", &AnswerInput::default())
        .unwrap();
    let failed = wait_status(&bad, &bid, "failed");
    assert!(
        failed["error"]
            .as_str()
            .unwrap_or("")
            .contains("still running"),
        "{}",
        failed["error"]
    );
    let e = run_stage(
        &bad,
        json!({"stage": "execute", "gsdCommand": "gsd-execute-phase", "task": "t2"}),
    )
    .err()
    .unwrap();
    assert!(e.to_string().contains("refusing new work"), "{e}");
}

#[test]
fn the_remote_session_kill_script_confirms_the_whole_session_is_gone() {
    use std::os::unix::process::CommandExt;
    let tag = format!(
        "t{}{}",
        std::process::id(),
        omp_sandbox_core::config::base36(omp_sandbox_core::config::now_ms())
    );
    let sid_file = format!("/tmp/.ompsbx-{tag}.sid");
    let mut s = std::process::Command::new("setsid")
        .args([
            "-w",
            "sh",
            "-c",
            &format!("echo $$ > {sid_file}; sleep 60 & sleep 60"),
        ])
        .process_group(0)
        .spawn()
        .unwrap();
    let t0 = Instant::now();
    while !Path::new(&sid_file).exists() {
        assert!(t0.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(50));
    }
    let sid = fs::read_to_string(&sid_file).unwrap().trim().to_string();
    let r = exec_capture(
        "sh",
        &["-c".to_string(), kill_session_script(&tag)],
        ExecOpts {
            timeout_ms: Some(20_000),
            ..Default::default()
        },
    );
    assert_eq!(r.code, Some(0), "{}", r.stderr);
    let left = exec_capture(
        "pgrep",
        &["-s".to_string(), sid.clone()],
        ExecOpts::default(),
    );
    assert_eq!(
        left.code,
        Some(1),
        "session {sid} still has: {}",
        left.stdout
    );
    assert!(!Path::new(&sid_file).exists());
    let _ = s.kill();
    let _ = s.wait();
    // No session file means nothing was started: settled.
    let r = exec_capture(
        "sh",
        &[
            "-c".to_string(),
            kill_session_script(&format!("{tag}-none")),
        ],
        ExecOpts::default(),
    );
    assert_eq!(r.code, Some(0));
}

/// Spawn `sleep 60` in its own group, with a reaper thread doing the wait() — Node (the TS
/// suite) reaps children automatically; an unreaped zombie would still answer kill(pid, 0).
fn spawn_sleeper() -> SleeperHandle {
    use std::os::unix::process::CommandExt;
    let child = std::process::Command::new("sleep")
        .arg("60")
        .process_group(0)
        .spawn()
        .unwrap();
    let pid = child.id();
    let shared = Arc::new(Mutex::new(child));
    let reaper = shared.clone();
    std::thread::spawn(move || loop {
        {
            let mut c = reaper.lock().unwrap();
            if let Ok(Some(_)) = c.try_wait() {
                break;
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    });
    SleeperHandle { pid, child: shared }
}

struct SleeperHandle {
    pid: u32,
    child: Arc<Mutex<std::process::Child>>,
}

impl SleeperHandle {
    fn id(&self) -> u32 {
        self.pid
    }
    fn kill(&mut self) {
        let _ = self.child.lock().unwrap().kill();
    }
}

#[test]
fn the_last_lease_holder_stops_shared_services_another_tier_started_reused_pids_are_left_alone() {
    let file = state().join("services.json");
    let _ = fs::remove_file(&file);
    let mut gw = spawn_sleeper();
    let mut other = spawn_sleeper();
    std::thread::sleep(Duration::from_millis(100));
    record_service("gateway", Some(gw.id()), &file);
    // Same pid as a live process but a different start time: a reused pid, not our service.
    let mut rec = read_services(&file);
    rec.podman_service = Some(omp_sandbox_core::providers::openshell_podman::ServiceRec {
        pid: other.id(),
        start_ticks: proc_start_ticks(other.id(), "/proc").unwrap() - 1,
    });
    fs::write(&file, json!({"gateway": {"pid": gw.id(), "startTicks": rec.gateway.unwrap().start_ticks}, "podmanService": {"pid": other.id(), "startTicks": rec.podman_service.unwrap().start_ticks}}).to_string()).unwrap();
    assert!(same_service(read_services(&file).gateway, "/proc"));
    let left = stop_shared_services(&file, "/proc", &["gateway", "podmanService"]);
    assert_eq!(left, Vec::<String>::new());
    assert!(
        !pid_alive(Some(gw.id())),
        "recorded gateway stopped by a tier that never held its handle"
    );
    assert!(
        pid_alive(Some(other.id())),
        "unrelated process with a reused pid untouched"
    );
    assert!(!file.exists(), "ownership record cleared");
    gw.kill();
    other.kill();
}

#[test]
fn the_mount_gateways_last_tier_stops_only_that_gateway_the_shared_podman_record_survives() {
    let file = state().join("services-only.json");
    let _ = fs::remove_file(&file);
    let mut gw = spawn_sleeper();
    let mut svc = spawn_sleeper();
    std::thread::sleep(Duration::from_millis(100));
    record_service("gateway", Some(gw.id()), &file);
    record_service("podmanService", Some(svc.id()), &file);
    let left = stop_shared_services(&file, "/proc", &["gateway"]);
    assert_eq!(left, Vec::<String>::new());
    assert!(
        !pid_alive(Some(gw.id())),
        "the gateway asked for is stopped"
    );
    assert!(
        pid_alive(Some(svc.id())),
        "the Podman service another variant still shares keeps running"
    );
    let rec = read_services(&file);
    assert!(rec.gateway.is_none(), "stopped gateway's record cleared");
    assert_eq!(
        rec.podman_service.map(|r| r.pid),
        Some(svc.id()),
        "the Podman service keeps its owner record"
    );
    gw.kill();
    svc.kill();
    let _ = fs::remove_file(&file);
}

#[test]
fn a_late_abort_after_omp_exited_rejects_once_and_leaves_the_client_closed() {
    let mut env = HashMap::new();
    env.insert("FAKE_OMP_EXIT_ON_PROMPT".to_string(), "1".to_string());
    let c = OmpRpcClient::new(fake_omp_proc(&env), "fake");
    assert!(c.prompt("hi").is_err());
    let e = c.command("abort", json!({}), 150).unwrap_err();
    assert!(e.contains("closed"), "{e}");
    c.abort(); // the public path swallows the send error
    std::thread::sleep(Duration::from_millis(400));
    c.close(1_000);
}

#[test]
fn agentos_local_settles_a_session_only_after_the_tools_it_left_behind_are_stopped() {
    let t = LocalTier::new();
    let workdir = t.workdir();
    fs::create_dir_all(&workdir).unwrap();
    let p = t
        .spawn_stdio(
            &[
                "sh".to_string(),
                "-c".to_string(),
                "sleep 60 & echo $!; exit 0".to_string(),
            ],
            &SpawnOptsTier::default(),
        )
        .unwrap();
    let rx = p.take_stdout_rx().expect("stdout pipe");
    let mut out = String::new();
    let t0 = Instant::now();
    while out.trim().is_empty() {
        assert!(t0.elapsed() < Duration::from_secs(5));
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(l) => out = l,
            Err(_) => continue,
        }
    }
    t.settled(&p).unwrap();
    let bg: u32 = out.trim().parse().unwrap();
    assert!(bg > 0, "background tool pid reported");
    let marker = format!("OMP_SANDBOX_TIER_ID={}", t.id());
    assert!(
        !owns_group(p.pid.unwrap(), &marker, "/proc"),
        "no process of the session's group is left"
    );
    let environ_left = Path::new(&format!("/proc/{bg}/environ")).exists()
        && fs::read_to_string(format!("/proc/{bg}/environ"))
            .unwrap_or_default()
            .contains(t.id());
    assert!(!environ_left, "the leftover tool was stopped");
    assert_eq!(t.owned()["processGroups"], json!([]));
    t.dispose();
}

#[test]
fn parallel_wrappers_recording_shared_services_never_erase_each_others_entry() {
    let file = state().join("services-race.json");
    let _ = fs::remove_file(&file);
    let mut a = spawn_sleeper();
    let mut b = spawn_sleeper();
    std::thread::sleep(Duration::from_millis(100));
    // In-process stand-in for parallel wrappers: threads racing record_service keep both entries.
    for _round in 0..3 {
        fs::write(&file, "{}").unwrap();
        let f1 = file.clone();
        let f2 = file.clone();
        let (pa, pb) = (a.id(), b.id());
        let t1 = std::thread::spawn(move || {
            for _ in 0..40 {
                record_service("gateway", Some(pa), &f1);
            }
        });
        let t2 = std::thread::spawn(move || {
            for _ in 0..40 {
                record_service("podmanService", Some(pb), &f2);
            }
        });
        t1.join().unwrap();
        t2.join().unwrap();
        let rec = read_services(&file);
        assert_eq!(rec.gateway.map(|r| r.pid), Some(a.id()));
        assert_eq!(rec.podman_service.map(|r| r.pid), Some(b.id()));
    }
    assert_eq!(services_lock_holder(&file, "/proc"), None, "lock released");
    let lock_dir = services_lock_dir(&file);
    let gens = |dir: &Path| -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|e| e.len() == 16 && e.chars().all(|c| c.is_ascii_digit()))
            .collect();
        v.sort();
        v
    };
    let next_gen = |dir: &Path| -> String {
        format!(
            "{:016}",
            gens(dir)
                .last()
                .map(|g| g.parse::<u64>().unwrap())
                .unwrap_or(0)
                + 1
        )
    };
    // While another live wrapper holds the lock, an update waits for it instead of writing over its read.
    fs::write(&file, "{}").unwrap();
    let held = next_gen(&lock_dir);
    fs::write(lock_dir.join(&held), std::process::id().to_string()).unwrap();
    let f3 = file.clone();
    let pa = a.id();
    let waiting = std::thread::spawn(move || record_service("gateway", Some(pa), &f3));
    std::thread::sleep(Duration::from_millis(400));
    assert!(
        read_services(&file).gateway.is_none(),
        "no write while the lock is held"
    );
    fs::write(lock_dir.join(format!("{held}.done")), "").unwrap();
    waiting.join().unwrap();
    assert_eq!(read_services(&file).gateway.map(|r| r.pid), Some(a.id()));
    // A lock left by a dead holder is taken over instead of blocking forever.
    fs::write(lock_dir.join(next_gen(&lock_dir)), "999999999").unwrap();
    record_service("gateway", Some(a.id()), &file);
    assert_eq!(read_services(&file).gateway.map(|r| r.pid), Some(a.id()));
    // A lock whose pid was reused by an unrelated live process (start time differs) is abandoned too.
    fs::write(
        lock_dir.join(next_gen(&lock_dir)),
        format!("{} 1 stale", std::process::id()),
    )
    .unwrap();
    record_service("podmanService", Some(b.id()), &file);
    assert_eq!(
        read_services(&file).podman_service.map(|r| r.pid),
        Some(b.id())
    );
    assert_eq!(
        services_lock_holder(&file, "/proc"),
        None,
        "reused-pid lock taken over and released"
    );
    // A holder releases only its own generation: a newer holder that appeared while it ran keeps the lock.
    let other_gen: Arc<Mutex<String>> = Arc::new(Mutex::new(String::new()));
    let og = other_gen.clone();
    let ld = lock_dir.clone();
    with_services_lock(
        &file,
        &move || {
            let g = next_gen(&ld);
            fs::write(ld.join(&g), format!("{} 0 other", std::process::id())).unwrap();
            *og.lock().unwrap() = g;
        },
        10_000,
    )
    .unwrap();
    let other_gen = other_gen.lock().unwrap().clone();
    assert_eq!(
        services_lock_holder(&file, "/proc"),
        Some(format!("{} 0 other", std::process::id()))
    );
    fs::write(lock_dir.join(format!("{other_gen}.done")), "").unwrap();
    assert!(lock_holder_alive(
        &format!(
            "{} {} n",
            std::process::id(),
            proc_start_ticks(std::process::id(), "/proc").unwrap()
        ),
        0,
        "/proc"
    ));
    assert!(
        !lock_holder_alive("", 5000, "/proc"),
        "an empty lock that stays empty is abandoned"
    );
    // Several waiters that all judge the same abandoned lock: exactly one holds it at a time.
    let inside = Arc::new(AtomicI32::new(0));
    let max_inside = Arc::new(AtomicI32::new(0));
    for _round in 0..3 {
        fs::write(lock_dir.join(next_gen(&lock_dir)), "999999999").unwrap();
        let mut threads = Vec::new();
        for _ in 0..4 {
            let f = file.clone();
            let ins = inside.clone();
            let mx = max_inside.clone();
            threads.push(std::thread::spawn(move || {
                for _ in 0..15 {
                    with_services_lock(
                        &f,
                        &|| {
                            let n = ins.fetch_add(1, Ordering::SeqCst) + 1;
                            mx.fetch_max(n, Ordering::SeqCst);
                            std::thread::sleep(Duration::from_millis(3));
                            ins.fetch_sub(1, Ordering::SeqCst);
                        },
                        30_000,
                    )
                    .unwrap();
                }
            }));
        }
        for t in threads {
            t.join().unwrap();
        }
    }
    assert_eq!(
        max_inside.load(Ordering::SeqCst),
        1,
        "no two holders overlapped"
    );
    assert_eq!(services_lock_holder(&file, "/proc"), None);
    a.kill();
    b.kill();
}

#[test]
fn the_broker_relay_closes_a_connection_it_cannot_open() {
    use omp_sandbox_core::providers::broker_relay::BrokerRelay;
    let out = tmpdir("relay").join("reply");
    let closed_port = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    // Stands in for the in-sandbox relay: announce one connection and record what the host answers.
    let script = "echo READY 1; echo 'O 7'; read -r reply; echo \"$reply\" > \"$0\"";
    let proc = StdioProc::spawn(
        "sh",
        &[
            "-c".into(),
            script.into(),
            out.to_string_lossy().into_owned(),
        ],
        SpawnCfg::default(),
    )
    .unwrap();
    let mut relay = BrokerRelay::new(proc, ("127.0.0.1".into(), closed_port));
    relay.start(10_000).unwrap();
    let t0 = Instant::now();
    while fs::read_to_string(&out)
        .map(|s| s.is_empty())
        .unwrap_or(true)
    {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "the sandbox side was never told"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(fs::read_to_string(&out).unwrap().trim(), "C 7");
    assert_eq!(
        relay.stats.lock().unwrap().connections,
        0,
        "a refused connection is not counted"
    );
    relay.stop();
}
