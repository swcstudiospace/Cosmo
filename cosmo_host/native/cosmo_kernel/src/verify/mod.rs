//! Verified tool and skill calls, as `docs/verification.md` sets them out. It mirrors the Rattle
//! crates `evidence`, `tool_call`, `skill_call` and `verify_port` under `kernel/core`.
//!
//! The distro machines are the same shape a layer down: `image` and `deploy` mirror the Rattle
//! crates `image`, `deploy` and `distro_port` under `kernel/core`, and are answered by
//! [`distro_handle`].

pub mod deploy;
pub mod evidence;
pub mod image;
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

/// The request members that either distro machine reads.
struct DistroFields<'a> {
    definition: Option<&'a RawValue>,
    measured: Option<&'a RawValue>,
    policy: Option<&'a RawValue>,
    target: Option<&'a RawValue>,
    image: Option<&'a RawValue>,
    verdict: Option<&'a RawValue>,
    principal: Option<&'a RawValue>,
}

/// Whether `text` is 1 to `most` bytes with nothing that JSON has to escape: the `is_label` of
/// the Rattle `evidence` crate.
pub(super) fn is_label(text: &str, most: usize) -> bool {
    !text.is_empty()
        && text.len() <= most
        && !text
            .bytes()
            .any(|byte| byte < 0x20 || byte == b'"' || byte == b'\\')
}

/// Whether `text` is exactly 64 lowercase hex characters, standing for 32 bytes.
pub(super) fn is_digest(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}

/// The distro reply. `sha256` is the digest the event names, already in hex: a chunk digest,
/// an image digest, or a deployment's image digest. Unlike the verify reply, nothing is
/// hashed here: the digest is the answer, not a subject to digest again.
pub(super) fn distro_reply(verdict: &str, reason: &str, sha256: Option<&str>) -> String {
    let mut reply = format!(r#"{{"accepted":true,"verdict":"{verdict}","reason":"{reason}""#);
    if let Some(sha256) = sha256 {
        reply.push_str(r#","sha256":""#);
        reply.push_str(sha256);
        reply.push('"');
    }
    reply.push('}');
    reply
}

/// Answers one distro request's payload. It keeps nothing between requests.
pub fn distro_handle(payload: &[u8]) -> Vec<u8> {
    match distro_answer(payload) {
        Ok(reply) => reply,
        Err(message) => format!(r#"{{"error":"{message}"}}"#),
    }
    .into_bytes()
}

fn distro_answer(payload: &[u8]) -> Result<String, Reason> {
    let root = json::parse(payload).ok_or("invalid JSON")?;
    let members = object(root).ok_or("expected an object")?;
    let [machine, event, definition, measured, policy, target, image, verdict, principal] = pick(
        &members,
        [
            "machine",
            "event",
            "definition",
            "measured",
            "policy",
            "target",
            "image",
            "verdict",
            "principal",
        ],
    )
    .ok_or(BAD_REQUEST)?;
    let fields = DistroFields {
        definition,
        measured,
        policy,
        target,
        image,
        verdict,
        principal,
    };
    let machine = machine.and_then(string).ok_or("missing machine")?;
    if !matches!(machine.as_ref(), "image" | "deploy") {
        return Err("unknown machine");
    }
    let event = event.and_then(string).ok_or("missing event")?;
    if event == "RESET" {
        return Ok(r#"{"accepted":true}"#.to_owned());
    }
    if machine == "image" {
        image::answer(&event, &fields)
    } else {
        deploy::answer(&event, &fields)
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

    use super::distro_handle;

    fn ask_distro(request: &Value) -> Value {
        serde_json::from_slice(&distro_handle(request.to_string().as_bytes())).unwrap()
    }

    fn distro_reason(request: &Value) -> String {
        ask_distro(request)["reason"].as_str().unwrap().to_owned()
    }

    /// The paired manifest of the first `kernel/conformance/distro.jsonl` vector.
    fn manifests() -> (Value, Value) {
        let entries = json!([
            {"path": "etc/hostname", "bytes": 5,
             "sha256": "e346432021b04179518d9614f3560ccd71354a4ee101ddcb893d6959a9d6301c"},
            {"path": "usr/bin/cosmo", "bytes": 8,
             "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},
        ]);
        (
            json!({"name": "cosmo-guest", "entries": entries}),
            json!({"entries": entries}),
        )
    }

    fn policy() -> Value {
        json!({"targets": [
            {"name": "guests",
             "images": ["e346432021b04179518d9614f3560ccd71354a4ee101ddcb893d6959a9d6301c"],
             "principals": ["cosmo"]},
            {"name": "appliance",
             "images": ["ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"],
             "principals": ["ove"]},
        ]})
    }

    fn gate(image: &str, verdict: &str, target: &str, principal: &str) -> Value {
        json!({"machine": "deploy", "event": "GATE", "policy": policy(), "target": target,
               "image": image, "verdict": verdict, "principal": principal})
    }

    #[test]
    fn distro_malformed_requests_are_named() {
        let cases: [(&str, &str); 6] = [
            ("{", "invalid JSON"),
            ("[]", "expected an object"),
            (r#"{"event":"CHUNK"}"#, "missing machine"),
            (r#"{"machine":"tool","event":"CHUNK"}"#, "unknown machine"),
            (r#"{"machine":"image"}"#, "missing event"),
            (r#"{"machine":"image","event":"LOAD"}"#, "unknown event"),
        ];
        for (request, error) in cases {
            let reply: Value = serde_json::from_slice(&distro_handle(request.as_bytes())).unwrap();
            assert_eq!(reply, json!({ "error": error }), "{request}");
        }
        let reset = json!({"machine": "deploy", "event": "RESET"});
        assert_eq!(ask_distro(&reset), json!({"accepted": true}));
    }

    #[test]
    fn image_chunks_and_seals_fail_with_the_first_check() {
        let (definition, measured) = manifests();
        let chunk = json!({"machine": "image", "event": "CHUNK",
                           "definition": definition, "measured": measured});
        // The chunk digest of the conformance vector, not a digest of it.
        assert_eq!(
            ask_distro(&chunk),
            json!({"accepted": true, "verdict": "verified", "reason": "ok",
                   "sha256": "587a9434588a469562237f31d11277ef601251e447334b31bfa5396e2269587e"})
        );
        let mut reordered = chunk.clone();
        reordered["measured"]["entries"]
            .as_array_mut()
            .unwrap()
            .reverse();
        assert_eq!(distro_reason(&reordered), "order");
        let mut short = chunk.clone();
        short["measured"]["entries"].as_array_mut().unwrap().pop();
        assert_eq!(distro_reason(&short), "missing");
        let mut extra = chunk.clone();
        extra["measured"]["entries"]
            .as_array_mut()
            .unwrap()
            .push(json!({"path": "usr/bin/extra", "bytes": 1,
                   "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}));
        assert_eq!(distro_reason(&extra), "extra");
        let mut wrong_len = chunk.clone();
        wrong_len["measured"]["entries"][0]["bytes"] = json!(4);
        assert_eq!(distro_reason(&wrong_len), "length");
        let mut wrong_digest = chunk.clone();
        wrong_digest["measured"]["entries"][0]["sha256"] =
            json!("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(distro_reason(&wrong_digest), "digest");
        let mut duplicate = chunk;
        duplicate["definition"]["entries"][1]["path"] = json!("etc/hostname");
        assert_eq!(distro_reason(&duplicate), "descriptor");

        let digests = json!([
            "587a9434588a469562237f31d11277ef601251e447334b31bfa5396e2269587e",
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        ]);
        let seal = json!({"machine": "image", "event": "SEAL",
                          "definition": digests, "measured": digests});
        assert_eq!(
            ask_distro(&seal),
            json!({"accepted": true, "verdict": "verified", "reason": "ok",
                   "sha256": "494a0d527b36654a3f7b3d8e7621990883d602e7b75a9b1c4e87452cc9ceba47"})
        );
        let mut flipped = seal.clone();
        flipped["measured"][1] =
            json!("e346432021b04179518d9614f3560ccd71354a4ee101ddcb893d6959a9d6301c");
        assert_eq!(distro_reason(&flipped), "chunk_digest");
        let mut shorter = seal.clone();
        shorter["measured"].as_array_mut().unwrap().pop();
        assert_eq!(distro_reason(&shorter), "count");
        let mut not_hex = seal;
        not_hex["measured"][1] = json!("zz");
        assert_eq!(ask_distro(&not_hex), json!({"error": "bad request"}));
        // A contentless image never verifies: an empty chunk and an empty seal are
        // descriptor failures.
        let empty_chunk = json!({"machine": "image", "event": "CHUNK",
                                 "definition": {"name": "cosmo-guest", "entries": []},
                                 "measured": {"entries": []}});
        assert_eq!(distro_reason(&empty_chunk), "descriptor");
        let empty_seal = json!({"machine": "image", "event": "SEAL",
                                "definition": [], "measured": []});
        assert_eq!(distro_reason(&empty_seal), "descriptor");
        // A measured chunk naming more entries than a definition may hold is a bad
        // request: the measured side is read under the same entry bound.
        let entries: Vec<_> = (0..513)
            .map(|i| {
                json!({"path": format!("f{:03}", i), "bytes": 3,
                       "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"})
            })
            .collect();
        let over_cap = json!({"machine": "image", "event": "CHUNK",
                              "definition": {"name": "cosmo-guest", "entries": [{"path": "etc/hostname", "bytes": 3, "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]},
                              "measured": {"entries": entries}});
        assert_eq!(ask_distro(&over_cap), json!({"error": "bad request"}));
    }

    #[test]
    fn the_gate_fails_with_the_first_check() {
        let image = "e346432021b04179518d9614f3560ccd71354a4ee101ddcb893d6959a9d6301c";
        assert_eq!(
            ask_distro(&gate(image, "verified", "guests", "cosmo")),
            json!({"accepted": true, "verdict": "allowed", "reason": "ok", "sha256": image})
        );
        assert_eq!(
            distro_reason(&gate(image, "failed", "guests", "cosmo")),
            "unverified"
        );
        assert_eq!(
            distro_reason(&gate(image, "verified", "nowhere", "cosmo")),
            "target"
        );
        assert_eq!(
            distro_reason(&gate(
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                "verified",
                "guests",
                "cosmo"
            )),
            "image"
        );
        assert_eq!(
            distro_reason(&gate(image, "verified", "guests", "mallory")),
            "principal"
        );
        // An image field that is not a digest is a bad request, never echoed into a reply.
        assert_eq!(
            ask_distro(&gate("e346", "verified", "guests", "cosmo")),
            json!({"error": "bad request"})
        );
        // Two targets of one name make the policy a descriptor failure.
        let mut duplicate_policy = policy();
        duplicate_policy["targets"]
            .as_array_mut()
            .unwrap()
            .push(json!({"name": "guests",
                         "images": ["ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"],
                         "principals": ["ove"]}));
        let duplicate_gate = json!({"machine": "deploy", "event": "GATE",
                                    "policy": duplicate_policy, "target": "guests",
                                    "image": image, "verdict": "verified",
                                    "principal": "cosmo"});
        assert_eq!(distro_reason(&duplicate_gate), "descriptor");
    }
}
