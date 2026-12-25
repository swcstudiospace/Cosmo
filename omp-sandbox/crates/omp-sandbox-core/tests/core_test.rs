//! Port of tests/core.test.ts — the omp RPC client's ask/answer lifecycle against the fake omp,
//! mock attestation, and the stage routing table. Same behaviours, driven against the Rust core.
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use omp_sandbox_core::attest::mock_attestation;
use omp_sandbox_core::config::{node_bin, random_hex, stage_route};
use omp_sandbox_core::core::UpOpts;
use omp_sandbox_core::omp_rpc::{AnswerInput, OmpRpcClient};
use omp_sandbox_core::util::{exec_capture, ExecOpts};
use omp_sandbox_core::util::{SpawnCfg, StdioProc};
use serde_json::json;

fn fake_omp(env: Vec<(String, String)>) -> StdioProc {
    let fake = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tests/fake-omp.mjs");
    StdioProc::spawn(
        &node_bin(),
        &[fake.to_string()],
        SpawnCfg {
            env: Some(env),
            env_full: true,
            ..Default::default()
        },
    )
    .expect("spawn fake omp")
}

#[test]
fn ask_answered_once_stale_cancelled_and_unknown_answers_rejected() {
    let c = OmpRpcClient::new(fake_omp(vec![]), "fake");
    c.command("set_ask_dialog", json!({"enabled": true}), 10_000)
        .unwrap();
    let qs: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let qs2 = qs.clone();
    c.on_question(Arc::new(move |q| {
        qs2.lock().unwrap().push(q.request_id.clone())
    }));
    let c2 = c.clone();
    let done = std::thread::spawn(move || c2.prompt("hi"));
    // Wait until both questions have been seen, then let the cancel land.
    let t0 = Instant::now();
    while qs.lock().unwrap().len() < 2 {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "questions never arrived"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
    std::thread::sleep(Duration::from_millis(50));
    assert!(
        c.answer(
            "q2",
            &AnswerInput {
                text: Some("yes".into()),
                ..Default::default()
            }
        )
        .is_err(),
        "cancelled by omp"
    );
    assert!(
        c.answer("nope", &AnswerInput::default()).is_err(),
        "unknown"
    );
    c.answer(
        "q1",
        &AnswerInput {
            selected: Some(vec!["French".into()]),
            ..Default::default()
        },
    )
    .unwrap();
    assert!(
        c.answer(
            "q1",
            &AnswerInput {
                selected: Some(vec!["French".into()]),
                ..Default::default()
            }
        )
        .is_err(),
        "already answered"
    );
    let r = done.join().unwrap().expect("prompt completes");
    assert_eq!(r["status"], json!("completed"));
    assert_eq!(c.models(), ["fake/m1"]);
    c.close(1_000);
    assert!(
        c.answer("q1", &AnswerInput::default()).is_err(),
        "closed session"
    );
}

#[test]
fn up_opts_refuses_malformed_tiers_and_stage_entries() {
    // F-6: the TS core refused these; silently narrowing them changed the work's shape.
    assert!(UpOpts::from_json(&json!({"tiers": ["bwrap", 3]}))
        .invalid
        .is_some());
    assert!(UpOpts::from_json(&json!({"tiers": "bwrap"}))
        .invalid
        .is_some());
    assert!(UpOpts::from_json(&json!({"stage": [{"from": "a"}]}))
        .invalid
        .is_some());
    assert!(
        UpOpts::from_json(&json!({"stage": [{"from": "a", "to": 2}]}))
            .invalid
            .is_some()
    );
    let ok = UpOpts::from_json(&json!({"tiers": ["bwrap"], "stage": [{"from": "a", "to": "b"}]}));
    assert!(ok.invalid.is_none());
    assert_eq!(ok.stage, vec![("a".to_string(), "b".to_string())]);
}

#[test]
fn random_hex_mints_unpredictable_hex() {
    // F-4: fail-closed helper; a healthy run yields full-length distinct hex, never zeros.
    let a = random_hex(16);
    let b = random_hex(16);
    assert_eq!(a.len(), 32);
    assert!(a.chars().all(|c| c.is_ascii_hexdigit()));
    assert_ne!(a, "0".repeat(32));
    assert_ne!(a, b);
}

#[test]
fn exec_capture_huge_timeout_does_not_panic() {
    // F-7: caller-supplied timeout_ms near u64::MAX must not overflow Instant arithmetic.
    let r = exec_capture(
        "sh",
        &["-c".to_string(), "true".to_string()],
        ExecOpts {
            timeout_ms: Some(u64::MAX),
            ..Default::default()
        },
    );
    assert_eq!(r.code, Some(0));
}

#[test]
fn attestation_is_always_mock() {
    let a = mock_attestation("bwrap", json!({}));
    assert_eq!(a["attestation"], json!("mock"));
    assert_eq!(a["hardware"], json!(false));
}

#[test]
fn each_plan_has_its_own_plan_build_pair_zai_can_be_primary() {
    let r = stage_route("plan", None).unwrap();
    assert_eq!(
        (
            r.plan.as_str(),
            r.primary.as_str(),
            r.fallback.as_deref(),
            r.fallback_plan.as_deref()
        ),
        (
            "chatgpt",
            "openai-codex/gpt-6.1-sol",
            Some("zai/glm-5.3"),
            Some("zai")
        )
    );
    let r = stage_route("execute", None).unwrap();
    assert_eq!(
        (
            r.plan.as_str(),
            r.primary.as_str(),
            r.fallback.as_deref(),
            r.fallback_plan.as_deref()
        ),
        (
            "chatgpt",
            "openai-codex/gpt-6-luna",
            Some("zai/glm-5.3-flash"),
            Some("zai")
        )
    );
    let r = stage_route("plan", Some("zai")).unwrap();
    assert_eq!(
        (
            r.plan.as_str(),
            r.primary.as_str(),
            r.fallback.as_deref(),
            r.fallback_plan.as_deref()
        ),
        ("zai", "zai/glm-5.3", None, None)
    );
    let r = stage_route("execute", Some("zai")).unwrap();
    assert_eq!(
        (
            r.plan.as_str(),
            r.primary.as_str(),
            r.fallback.as_deref(),
            r.fallback_plan.as_deref()
        ),
        ("zai", "zai/glm-5.3-flash", None, None)
    );
    assert!(stage_route("plan", Some("anthropic"))
        .unwrap_err()
        .contains("unknown plan"));
    assert!(stage_route("ship", None)
        .unwrap_err()
        .contains("unknown stage"));
}
