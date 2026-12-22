//! Loop-engine scenarios mirroring `omega_prime/tests/test_run_handle.py`
//! (the same scenarios the Python conformance suite runs against both
//! engines through the binding).

use omega_core::errors::CoreError;
use omega_core::scripted::ScriptedModel;
use omega_core::types::{PromptStatus, RunState};
use omega_core::LoopEngine;
use serde_json::json;

const TOKEN: &str = "test-steer-token-00000001";

fn engine() -> LoopEngine {
    LoopEngine::new(None, 3, vec!["operator".into(), "host".into()], Some(TOKEN.into()))
        .expect("engine builds")
}

fn event_kinds(e: &LoopEngine) -> Vec<String> {
    e.poll_events(0, None)
        .into_iter()
        .map(|(_, ev)| ev.kind)
        .collect()
}

#[test]
fn drains_queue_through_scripted_model_and_emits_events() {
    let mut e = engine();
    let mut model = ScriptedModel::from_json(&json!([{"do": "upper"}, {"do": "upper"}]))
        .expect("script parses");
    e.submit("alpha", "prompt", None, None, None).unwrap();
    e.submit("beta", "prompt", None, None, None).unwrap();
    let done = e
        .resume(Some(&mut |item| model.run(item)))
        .expect("resume drains");
    let results: Vec<_> = done.iter().map(|i| i.result.clone()).collect();
    assert_eq!(results, vec![Some(json!("ALPHA")), Some(json!("BETA"))]);
    assert_eq!(model.seen(), ["alpha", "beta"]);
    let kinds = event_kinds(&e);
    assert_eq!(kinds.iter().filter(|k| *k == "prompt_done").count(), 2);
    assert_eq!(e.state(), RunState::Idle);
}

#[test]
fn steer_jumps_ahead_of_queued_prompts_but_not_earlier_steer() {
    let mut e = engine();
    e.submit("work one", "prompt", None, None, None).unwrap();
    e.submit("work two", "prompt", None, None, None).unwrap();
    e.submit("correct course", "steer", None, Some(TOKEN), None)
        .unwrap();
    e.submit("also this", "steer", None, Some(TOKEN), None)
        .unwrap();
    let mut order = Vec::new();
    let done = e
        .resume(Some(&mut |item| {
            order.push(item.text.clone());
            Ok(json!(item.text))
        }))
        .unwrap();
    let texts: Vec<_> = done.iter().map(|i| i.text.as_str()).collect();
    assert_eq!(texts, ["correct course", "also this", "work one", "work two"]);
    assert_eq!(order, texts);
}

#[test]
fn finish_cancels_queued_work_and_is_terminal_and_idempotent() {
    let mut e = engine();
    e.submit("never runs", "prompt", None, None, None).unwrap();
    let outcome = e.finish("operator done");
    assert!(!outcome.already_terminal);
    assert_eq!(outcome.cancelled.len(), 1);
    assert_eq!(outcome.cancelled[0].status, PromptStatus::Cancelled);
    assert!(e.finish("again").already_terminal);
    let err = e.submit("too late", "prompt", None, None, None).unwrap_err();
    assert!(matches!(err, CoreError::Runtime(_)));
    let err = e.resume(None).unwrap_err();
    assert!(matches!(err, CoreError::Runtime(_)));
    let events = e.poll_events(0, None);
    let finished = events.iter().find(|(_, ev)| ev.kind == "run_finished").unwrap();
    assert_eq!(finished.1.detail["reason"], json!("operator done"));
    assert_eq!(finished.1.detail["cancelled"], json!(1));
}

#[test]
fn pause_blocks_delivery_until_resume() {
    let mut e = engine();
    e.submit("held", "prompt", None, None, None).unwrap();
    e.pause();
    assert_eq!(e.state(), RunState::Paused);
    assert!(e.start_next().is_none());
    let done = e
        .resume(Some(&mut |item| Ok(json!(item.text))))
        .unwrap();
    assert_eq!(done.len(), 1);
    assert_eq!(done[0].text, "held");
}

#[test]
fn runner_failure_fails_item_and_run_with_error_recorded() {
    let mut e = engine();
    e.submit("do it", "prompt", None, None, None).unwrap();
    let item = e.start_next().expect("item starts");
    assert_eq!(item.text, "do it");
    let failure = e
        .fail_active("RuntimeError: engine gone".to_string())
        .expect("failure recorded");
    assert_eq!(failure.item.status, PromptStatus::Failed);
    assert!(failure.item.error.as_deref().unwrap().contains("engine gone"));
    assert_eq!(e.state(), RunState::Failed);
}

#[test]
fn steer_requires_credential_not_just_origin_label() {
    let mut e = engine();
    let err = e
        .submit("evil", "steer", Some("operator"), None, None)
        .unwrap_err();
    assert!(matches!(err, CoreError::Permission(_)));
    let err = e
        .submit("evil", "steer", Some("operator"), Some("wrong-token-123456"), None)
        .unwrap_err();
    assert!(matches!(err, CoreError::Permission(_)));
    let err = e
        .submit("evil", "steer", Some("remote"), Some(TOKEN), None)
        .unwrap_err();
    assert!(matches!(err, CoreError::Permission(_)));
    e.submit("correct", "steer", None, Some(TOKEN), None).unwrap();
}

#[test]
fn validation_precedes_steer_authorization() {
    let mut e = engine();
    let err = e
        .submit("", "steer", None, Some("wrong-token-123456"), None)
        .unwrap_err();
    assert!(matches!(err, CoreError::Value(_)));
    let err = e
        .submit("x", "bogus", None, Some("wrong-token-123456"), None)
        .unwrap_err();
    assert!(matches!(err, CoreError::Value(_)));
}

#[test]
fn consecutive_steers_are_bounded_so_prompts_are_not_starved() {
    let mut e = LoopEngine::new(None, 2, vec!["operator".into()], Some(TOKEN.into())).unwrap();
    e.submit("operator work", "prompt", None, None, None)
        .unwrap();
    e.submit("s1", "steer", None, Some(TOKEN), None).unwrap();
    e.submit("s2", "steer", None, Some(TOKEN), None).unwrap();
    e.submit("s3", "steer", None, Some(TOKEN), None).unwrap();
    let done = e
        .resume(Some(&mut |item| Ok(json!(item.text))))
        .unwrap();
    let texts: Vec<_> = done.iter().map(|i| i.text.as_str()).collect();
    // Two steers, then the prompt must be delivered before the third.
    assert_eq!(texts[..3], ["s1", "s2", "operator work"]);
}

#[test]
fn finish_during_runner_cancels_active_and_discards_late_result() {
    // Split-phase equivalent of the Python handle's finish-in-runner
    // path: finish() between start_next and complete_active.
    let mut e = engine();
    e.submit("work", "prompt", None, None, None).unwrap();
    e.submit("queued", "prompt", None, None, None).unwrap();
    let started = e.start_next().expect("item starts");
    assert_eq!(started.text, "work");
    let outcome = e.finish("stop now");
    assert_eq!(outcome.cancelled.len(), 2);
    let completion = e.complete_active(json!("late")).expect("discarded item reported");
    match completion {
        omega_core::Completion::Discarded(item) => {
            assert_eq!(item.status, PromptStatus::Cancelled);
            assert_eq!(item.result, None);
        }
        other => panic!("expected Discarded, got {other:?}"),
    }
    let kinds = event_kinds(&e);
    assert!(!kinds.contains(&"prompt_done".to_string()));
    let cancelled_at = kinds.iter().position(|k| k == "prompt_cancelled").unwrap();
    let finished_at = kinds.iter().position(|k| k == "run_finished").unwrap();
    assert!(cancelled_at < finished_at);
}

#[test]
fn duplicate_item_id_is_refused() {
    let mut e = engine();
    e.submit("one", "prompt", None, None, Some("fixed-id".into()))
        .unwrap();
    let err = e
        .submit("two", "prompt", None, None, Some("fixed-id".into()))
        .unwrap_err();
    assert!(matches!(err, CoreError::Value(_)));
}
