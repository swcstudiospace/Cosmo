//! Replays every turn transcript under `kernel/conformance/turn` through the library.
//!
//! A transcript is one JSON object per line: `{"in": …}` is an event that the host sends, and the
//! `{"out": …}` lines after it are all that the core answers, in order. Lines that start with `#`
//! say what the transcript shows.

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;

use cosmo_kernel::protocol::{Answer, Session};
use serde_json::value::RawValue;
use serde_json::{json, Value};

const RUN_ID: &str = "run-1";

struct Step {
    line: usize,
    /// The event's frame, with its members as written so that the arguments stay unchanged.
    frame: String,
    run_id: String,
    expected: Vec<Value>,
}

fn transcripts() -> Vec<PathBuf> {
    let directory =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../kernel/conformance/turn");
    let mut paths: Vec<PathBuf> = fs::read_dir(directory)
        .expect("the transcript directory")
        .map(|entry| entry.expect("a directory entry").path())
        .filter(|path| {
            path.extension()
                .is_some_and(|extension| extension == "jsonl")
        })
        .collect();
    paths.sort();
    paths
}

fn steps(path: &PathBuf) -> Vec<Step> {
    let text = fs::read_to_string(path).expect("a readable transcript");
    let mut steps: Vec<Step> = Vec::new();
    for (number, line) in text.lines().enumerate() {
        if line.trim().is_empty() || line.starts_with('#') {
            continue;
        }
        let object: BTreeMap<&str, &RawValue> =
            serde_json::from_str(line).expect("a JSON object on each line");
        if let Some(event) = object.get("in") {
            let members: BTreeMap<&str, &RawValue> =
                serde_json::from_str(event.get()).expect("an event object");
            let run_id = members.get("run_id").map_or_else(
                || RUN_ID.to_owned(),
                |id| serde_json::from_str(id.get()).expect("a run_id string"),
            );
            let seq = steps.len();
            let frame = format!(
                r#"{{"v":1,"seq":{seq},"type":{},"run_id":"{run_id}","body":{}}}"#,
                members["type"].get(),
                members["body"].get()
            );
            steps.push(Step {
                line: number + 1,
                frame,
                run_id,
                expected: Vec::new(),
            });
        } else {
            let effect = object.get("out").expect("an \"in\" or an \"out\" line");
            steps
                .last_mut()
                .expect("an \"out\" after an \"in\"")
                .expected
                .push(serde_json::from_str(effect.get()).expect("an effect object"));
        }
    }
    steps
}

fn frames(session: &mut Session, payload: &str) -> Vec<Vec<u8>> {
    match session.handle(payload.as_bytes()) {
        Answer::Reply(frames) => frames,
        Answer::Fatal(frame) | Answer::TooLarge(frame) => vec![frame],
        Answer::Echo => vec![payload.as_bytes().to_vec()],
    }
}

/// Every frame that the core writes while it is given the events.
fn play(steps: &[Step]) -> Vec<Vec<Vec<u8>>> {
    let mut session = Session::new();
    steps
        .iter()
        .map(|step| frames(&mut session, &step.frame))
        .collect()
}

#[test]
fn every_transcript_holds_and_replays_to_the_same_bytes() {
    let paths = transcripts();
    for number in 1..=12 {
        let prefix = format!("{number:02}-");
        assert!(
            paths.iter().any(|path| path
                .file_name()
                .is_some_and(|name| name.to_string_lossy().starts_with(&prefix))),
            "no transcript {prefix}"
        );
    }
    let mut failures = Vec::new();
    for path in &paths {
        let name = path.display();
        let steps = steps(path);
        let played = play(&steps);
        let mut seq = 0u64;
        let mut ends = 0;
        for (step, answered) in steps.iter().zip(&played) {
            let mut got = Vec::new();
            for frame in answered {
                let frame: Value = serde_json::from_slice(frame).expect("a JSON frame");
                assert_eq!(frame["v"], 1, "{name}:{}", step.line);
                assert_eq!(frame["seq"], seq, "{name}:{}", step.line);
                assert_eq!(frame["run_id"], step.run_id, "{name}:{}", step.line);
                seq += 1;
                ends += usize::from(frame["type"] == "turn.end");
                got.push(json!({"type": frame["type"], "body": frame["body"]}));
            }
            if got != step.expected {
                failures.push(format!(
                    "{name}:{}: expected {:?}, got {got:?}",
                    step.line, step.expected
                ));
                break;
            }
        }
        if ends != 1 {
            failures.push(format!("{name}: {ends} turn.end frames"));
        }
        if play(&steps) != played {
            failures.push(format!("{name}: a second replay differs"));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

fn frame(kind: &str, body: &str) -> String {
    format!(r#"{{"v":1,"seq":0,"type":"{kind}","run_id":"r","body":{body}}}"#)
}

fn answer(session: &mut Session, payload: &str) -> Vec<Value> {
    frames(session, payload)
        .iter()
        .map(|frame| serde_json::from_slice(frame).expect("a JSON frame"))
        .collect()
}

/// Too large to record: two rewrites that are each within the limit and together over it.
#[test]
fn a_hook_cannot_rewrite_a_batch_past_its_limit() {
    let mut session = Session::new();
    let large = "a".repeat(400_000);
    let call = |id: &str| format!(r#"{{"id":"{id}","name":"write","args":{{}}}}"#);
    let rewrite = |id: &str| format!(r#"{{"id":"{id}","stop":false,"args":{{"path":"{large}"}}}}"#);
    let open = r#"{"tools":[{"name":"write","class":"write","decision":"allow"}],"max_model_calls":2,"hooks":["before_tool"]}"#;
    answer(&mut session, &frame("open", open));
    answer(
        &mut session,
        &frame(
            "input",
            r#"{"id":"u","lane":"steering","source":"operator","content":""}"#,
        ),
    );
    answer(&mut session, &frame("journal.ack", r#"{"n":0}"#));
    let done = format!(
        r#"{{"stop":"tool_use","calls":[{},{}]}}"#,
        call("a"),
        call("b")
    );
    answer(&mut session, &frame("model.done", &done));
    answer(&mut session, &frame("hook.result", &rewrite("a")));
    let journal = answer(&mut session, &frame("hook.result", &rewrite("b")));
    assert_eq!(journal[0]["type"], "journal.append");
    assert_eq!(journal[0]["body"]["rows"][0]["calls"][1]["args"], json!({}));
    let executed = answer(&mut session, &frame("journal.ack", r#"{"n":1}"#));
    assert_eq!(executed[0]["body"]["calls"][0]["id"], "a");
    let results = answer(
        &mut session,
        &frame("tool.result", r#"{"id":"a","ok":true,"content":""}"#),
    );
    assert_eq!(results[0]["body"]["rows"][1]["why"], "bad_arguments");
}

#[test]
fn input_that_is_not_strict_json_is_refused() {
    let deep = format!("{}{}", "[".repeat(65), "]".repeat(65));
    let lone = r#""\ud800""#;
    for content in [deep.as_str(), lone, "01", "[1,]"] {
        let mut session = Session::new();
        let got = answer(
            &mut session,
            &frame("model.delta", &format!(r#"{{"content":{content}}}"#)),
        );
        assert_eq!(got[0]["body"]["reason"], "invalid_json", "{content}");
    }
}

#[test]
fn an_edit_check_is_answered_in_any_state() {
    let mut session = Session::new();
    let refused = answer(
        &mut session,
        &frame(
            "edit.check",
            r#"{"lines":9,"shown":[[0,4]],"edits":[[0,1],[3,6]]}"#,
        ),
    );
    assert_eq!(
        refused[0]["body"],
        json!({"reason": "unseen_lines", "edit": 1, "line": 4})
    );
    let accepted = answer(
        &mut session,
        &frame(
            "edit.check",
            r#"{"lines":9,"shown":[[0,4]],"edits":[[1,2],[3,3]]}"#,
        ),
    );
    assert_eq!(accepted[0]["type"], "edit.accepted");
}

#[test]
fn another_version_ends_the_session() {
    let mut session = Session::new();
    let answer = session.handle(br#"{"v":2,"seq":0,"type":"echo","run_id":"r","body":{}}"#);
    assert!(matches!(answer, Answer::Fatal(_)));
}
