//! Verified tool and skill calls, as `docs/verification.md` sets them out. It mirrors the Rattle
//! crates `evidence`, `tool_call`, `skill_call` and `verify_port` under `kernel/core`.

pub mod evidence;
pub mod skill;
pub mod tool;

use serde_json::value::RawValue;

use crate::json;
use evidence::{object, pick, string, Reason, BAD_REQUEST};

/// The largest payload of a frame of the verify port.
pub const MAX_FRAME: usize = 4_194_304;

/// The request members that either machine reads.
struct Fields<'a> {
    tool: Option<&'a RawValue>,
    skill: Option<&'a RawValue>,
    call: Option<&'a RawValue>,
    decided: Option<&'a RawValue>,
    executed: Option<&'a RawValue>,
    cap: Option<&'a RawValue>,
    marker: Option<&'a RawValue>,
    output_len: Option<&'a RawValue>,
    output: Option<&'a RawValue>,
    delivered: Option<&'a RawValue>,
    expected: Option<&'a RawValue>,
    observed: Option<&'a RawValue>,
    file: Option<&'a RawValue>,
}

/// Answers one request's payload. It keeps nothing between requests.
pub fn handle(payload: &[u8]) -> Vec<u8> {
    match answer(payload) {
        Ok(reply) => reply,
        Err(message) => format!(r#"{{"error":"{message}"}}"#),
    }
    .into_bytes()
}

fn answer(payload: &[u8]) -> Result<String, Reason> {
    let root = json::parse(payload).ok_or("invalid JSON")?;
    let members = object(root).ok_or("expected an object")?;
    let [machine, event, tool, skill, call, decided, executed, cap, marker, output_len, output, delivered, expected, observed, file] =
        pick(
            &members,
            [
                "machine",
                "event",
                "tool",
                "skill",
                "call",
                "decided",
                "executed",
                "cap",
                "marker",
                "output_len",
                "output",
                "delivered",
                "expected",
                "observed",
                "file",
            ],
        )
        .ok_or(BAD_REQUEST)?;
    let fields = Fields {
        tool,
        skill,
        call,
        decided,
        executed,
        cap,
        marker,
        output_len,
        output,
        delivered,
        expected,
        observed,
        file,
    };
    let machine = machine.and_then(string).ok_or("missing machine")?;
    if !matches!(machine.as_ref(), "tool" | "skill") {
        return Err("unknown machine");
    }
    let event = event.and_then(string).ok_or("missing event")?;
    if event == "RESET" {
        return Ok(r#"{"accepted":true}"#.to_owned());
    }
    if machine == "tool" {
        tool::answer(&event, &fields)
    } else {
        skill::answer(&event, &fields)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    use super::evidence::sha256_hex;
    use super::handle;

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    fn ask(request: &Value) -> Value {
        serde_json::from_slice(&handle(request.to_string().as_bytes())).unwrap()
    }

    fn reason(request: &Value) -> String {
        ask(request)["reason"].as_str().unwrap().to_owned()
    }

    fn with(mut request: Value, pointer: &str, value: Value) -> Value {
        *request.pointer_mut(pointer).unwrap() = value;
        request
    }

    /// A tool `CALL` whose arguments are `args` and whose whole output is "hello".
    fn tool_call(args: &str) -> Value {
        json!({
            "machine": "tool", "event": "CALL",
            "tool": {"name": "w", "class": "write", "decision": "allow", "required": ["path"],
                     "types": {"path": "string", "limit": "integer"}},
            "call": {"name": "w", "approved": false, "ok": true},
            "decided": hex(args.as_bytes()), "executed": hex(args.as_bytes()),
            "cap": 64, "marker": hex(b".."), "output_len": 5,
            "output": hex(b"hello"), "delivered": hex(b"hello"),
        })
    }

    const FILE: &str = "{\"a\":1}\n";

    /// A skill `CALL` whose result is `output`.
    fn skill_call(output: &str) -> Value {
        json!({
            "machine": "skill", "event": "CALL",
            "skill": {"id": "c/a", "path": "c/a/SKILL.json", "bytes": FILE.len(),
                      "sha256": sha256_hex(FILE.as_bytes())},
            "file": hex(FILE.as_bytes()),
            "cap": 65536, "marker": "", "output_len": output.len(),
            "output": hex(output.as_bytes()), "delivered": hex(output.as_bytes()),
        })
    }

    fn skill_result() -> Value {
        json!({"id": "c/a", "path": "c/a/SKILL.json", "bytes": FILE.len(),
               "sha256": sha256_hex(FILE.as_bytes()), "content": FILE})
    }

    #[test]
    fn sha256_matches_the_published_vector() {
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn malformed_requests_are_named() {
        let cases: [(&str, &str); 9] = [
            ("{", "invalid JSON"),
            ("[]", "expected an object"),
            (r#"{"event":"LOAD"}"#, "missing machine"),
            (r#"{"machine":"x","event":"LOAD"}"#, "unknown machine"),
            (r#"{"machine":"tool"}"#, "missing event"),
            (r#"{"machine":"skill","event":"GATE"}"#, "unknown event"),
            (r#"{"machine":"tool","event":"LOAD"}"#, "bad request"),
            (
                r#"{"machine":"tool","event":"RESET","event":"RESET"}"#,
                "bad request",
            ),
            (
                r#"{"machine":"tool","event":"EFFECT","expected":"AA","observed":"aa"}"#,
                "bad request",
            ),
        ];
        for (request, error) in cases {
            let reply: Value = serde_json::from_slice(&handle(request.as_bytes())).unwrap();
            assert_eq!(reply, json!({ "error": error }), "{request}");
        }
        let short_cap = with(tool_call(r#"{"path":"a"}"#), "/cap", json!(1));
        assert_eq!(ask(&short_cap), json!({"error": "bad request"}));
    }

    #[test]
    fn tool_calls_fail_with_the_first_check() {
        let good = tool_call(r#"{"path":"a","limit":1}"#);
        assert_eq!(
            ask(&good),
            json!({"accepted": true, "verdict": "verified", "reason": "ok",
                   "sha256": sha256_hex(b"hello")})
        );
        let cases = [
            ("/tool/class", json!("admin"), "descriptor"),
            ("/call/name", json!("other"), "name"),
            ("/tool/decision", json!("deny"), "approval"),
            ("/tool/class", json!("external"), "approval"),
            ("/decided", json!(hex(b"{}")), "args_changed"),
            ("/output_len", json!(6), "output_length"),
            ("/delivered", json!(hex(b"hell")), "output_changed"),
        ];
        for (pointer, value, expected) in cases {
            assert_eq!(
                reason(&with(good.clone(), pointer, value)),
                expected,
                "{pointer}"
            );
        }
        for (args, expected) in [
            ("[]", "args"),
            (r#"{"path":"a","_truncated":true}"#, "truncated_args"),
            (r#"{"path":null}"#, "missing_argument"),
            (r#"{"path":"a","limit":"1"}"#, "wrong_type"),
        ] {
            assert_eq!(reason(&tool_call(args)), expected, "{args}");
        }
        let repeated = r#"{"machine":"tool","event":"LOAD","tool":{"name":"w","class":"read",
            "decision":"allow","required":[],"types":{"a":"any","a":"any"}}}"#;
        assert_eq!(handle(repeated.as_bytes()), br#"{"error":"bad request"}"#);
    }

    #[test]
    fn a_gate_checks_the_arguments() {
        let gate = |args: &str| with(tool_call(args), "/event", json!("GATE"));
        for (args, expected) in [
            (r#"{"path":"a","limit":1}"#, "ok"),
            (r#"{"path":"a","_truncated":true}"#, "truncated_args"),
            (r#"{"path":null}"#, "missing_argument"),
            (r#"{"path":"a","limit":"1"}"#, "wrong_type"),
        ] {
            assert_eq!(reason(&gate(args)), expected, "{args}");
        }
        let read = with(
            gate(r#"{"path":"a","_truncated":true}"#),
            "/tool/class",
            json!("read"),
        );
        assert_eq!(reason(&read), "ok");
    }

    #[test]
    fn effect_compares_the_bytes() {
        let request = json!({"machine": "tool", "event": "EFFECT", "expected": "61",
                             "observed": "62"});
        assert_eq!(reason(&request), "effect_mismatch");
    }

    #[test]
    fn a_cut_never_splits_a_character() {
        // "aéz!" cut to two bytes would split the é, so only "a" is kept.
        let output = "aéz!".as_bytes();
        let mut request = tool_call(r#"{"path":"a"}"#);
        request["cap"] = json!(4);
        request["output_len"] = json!(output.len());
        request["output"] = json!(hex(output));
        request["delivered"] = json!(hex(b"a.."));
        assert_eq!(reason(&request), "cut");
        let split = with(request.clone(), "/delivered", json!(hex(b"a\xc3..")));
        assert_eq!(reason(&split), "output_changed");
        let short = with(request, "/output", json!(hex(b"a\xc3")));
        assert_eq!(reason(&short), "output_length");
    }

    #[test]
    fn skill_calls_fail_with_the_first_check() {
        let result = skill_result();
        let good = skill_call(&result.to_string());
        assert_eq!(
            ask(&good),
            json!({"accepted": true, "verdict": "verified", "reason": "ok",
                   "sha256": sha256_hex(FILE.as_bytes())})
        );
        let cases = [
            ("/skill/path", json!("c/b/SKILL.json"), "descriptor"),
            ("/skill/bytes", json!(1), "length"),
            ("/skill/sha256", json!("0".repeat(64)), "digest"),
            ("/output_len", json!(1), "output_length"),
        ];
        for (pointer, value, expected) in cases {
            assert_eq!(
                reason(&with(good.clone(), pointer, value)),
                expected,
                "{pointer}"
            );
        }
        let other = with(result.clone(), "/id", json!("c/b"));
        assert_eq!(reason(&skill_call(&other.to_string())), "wrong_skill");
        let twice = result.to_string().replacen('{', r#"{"id":"c/a","#, 1);
        assert_eq!(reason(&skill_call(&twice)), "wrong_skill");
        let changed = with(result, "/content", json!("{}"));
        assert_eq!(reason(&skill_call(&changed.to_string())), "content");
    }
}
