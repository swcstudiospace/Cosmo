//! Replays the phase and cycle step vectors through the library, as `kernel/conformance/run.exs`
//! does through a port.

use std::fs;
use std::path::PathBuf;

use cosmo_kernel::kernel_port::Machines;
use serde_json::{json, Value};

fn replay(file: &str) {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../kernel/conformance")
        .join(file);
    let text = fs::read_to_string(path).expect("a readable vector file");
    let mut machines = Machines::default();
    let mut cases = 0;
    for line in text.lines() {
        if line.trim().is_empty() || line.starts_with('#') {
            continue;
        }
        let case: Value = serde_json::from_str(line).expect("a JSON case on each line");
        let name = &case["name"];
        let reset = json!({"machine": case["machine"], "event": "RESET"});
        machines.handle(reset.to_string().as_bytes());
        for (index, step) in case["steps"].as_array().expect("steps").iter().enumerate() {
            let mut request = step.as_object().expect("a step object").clone();
            let expect = request.remove("expect").expect("an expect object");
            request.insert("machine".to_owned(), case["machine"].clone());
            let reply = machines.handle(Value::Object(request).to_string().as_bytes());
            let reply: Value = serde_json::from_slice(&reply).expect("a JSON reply");
            for (key, value) in expect.as_object().expect("an expect object") {
                assert_eq!(
                    &reply[key],
                    value,
                    "{file} {name} step {}: {key}",
                    index + 1
                );
            }
        }
        cases += 1;
    }
    assert!(cases > 0, "{file} has no cases");
}

#[test]
fn phase_vectors_hold() {
    replay("phase.jsonl");
}

#[test]
fn cycle_vectors_hold() {
    replay("cycle.jsonl");
}

#[test]
fn malformed_requests_are_answered_with_an_error() {
    let mut machines = Machines::default();
    for (request, message) in [
        ("{", "invalid JSON"),
        ("[]", "expected an object"),
        (r#"{"a\n":1}"#, "escaped key"),
        (r#"{"event":"RESET","event":"RESET"}"#, "duplicate key"),
        (r#"{"event":"RESET"}"#, "missing machine"),
        (r#"{"machine":"phase"}"#, "missing event"),
        (r#"{"machine":"x","event":"RESET"}"#, "unknown machine"),
        (
            r#"{"machine":"phase","event":"LAND","evidence":1}"#,
            "expected a boolean",
        ),
        (
            r#"{"machine":"cycle","event":"OPEN","branches":"3"}"#,
            "expected a number",
        ),
        (
            r#"{"machine":"cycle","event":"OPEN","branches":-3}"#,
            "expected a non-negative integer",
        ),
        (
            r#"{"machine":"cycle","event":"OPEN","branches":4294967296}"#,
            "number out of range",
        ),
    ] {
        let reply = machines.handle(request.as_bytes());
        assert_eq!(
            String::from_utf8_lossy(&reply),
            format!(r#"{{"error":"{message}"}}"#),
            "{request}"
        );
    }
}
