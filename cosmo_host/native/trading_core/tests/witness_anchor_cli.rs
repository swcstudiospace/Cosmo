//! CLI contract tests for the `witness_anchor` binary (PR #271 F-5):
//! stdout carries exactly one JSON object on every path — a receipt
//! followed by a second error object breaks single-object parsers.

use std::io::Write;
use std::process::Command;

fn run_cli(args: &[&str]) -> (String, bool) {
    let out = Command::new(env!("CARGO_BIN_EXE_witness_anchor"))
        .args(args)
        .output()
        .expect("spawn witness_anchor");
    (
        String::from_utf8(out.stdout).expect("stdout is UTF-8"),
        out.status.success(),
    )
}

/// Parse the whole stdout as one JSON value. `serde_json::from_str`
/// rejects trailing content, so a successful parse proves exactly one
/// JSON object was printed.
fn single_json(stdout: &str) -> serde_json::Value {
    serde_json::from_str(stdout.trim()).expect("stdout must be exactly one JSON object")
}

/// Write a valid throwaway keypair file and return its path. The
/// path is unique per call (test tag + pid + nanosecond stamp), so
/// parallel tests never race on one shared file (PR #271 F-26), and
/// it is opened with `create_new`, which refuses to follow a symlink
/// planted at the path — a known-seed keypair must never be written
/// through a link into a victim file (F-29).
fn write_keypair(tag: &str) -> std::path::PathBuf {
    let signer = trading_core::witness::WitnessSigner::from_seed(&[7u8; 32]);
    let mut kp = Vec::new();
    kp.extend_from_slice(&[7u8; 32]);
    kp.extend_from_slice(&signer.pubkey_bytes());
    let kp_json = serde_json::to_string(&kp).unwrap();
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    for attempt in 0..100u32 {
        let path = std::env::temp_dir().join(format!(
            "witness-anchor-cli-{tag}-{}-{stamp}-{attempt}.json",
            std::process::id()
        ));
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
        {
            Ok(mut f) => {
                f.write_all(kp_json.as_bytes()).unwrap();
                return path;
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => panic!("create keypair file {}: {e}", path.display()),
        }
    }
    panic!("no unique keypair path available for test {tag}");
}

#[test]
fn missing_args_print_exactly_one_error_object() {
    let (stdout, success) = run_cli(&[]);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
    assert!(v["error"].as_str().unwrap().contains("--rpc-url"));
}

#[test]
fn unknown_arg_prints_exactly_one_error_object() {
    let (stdout, success) = run_cli(&["--bogus"]);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
}

#[test]
fn unreachable_rpc_prints_exactly_one_error_object() {
    // A valid throwaway keypair file, and an RPC nothing listens on:
    // the run must fail with the single error object, not a receipt
    // plus an error. Port 1 is the SOON host shape on an unpinned
    // port, so pin it explicitly to reach the RPC failure itself.
    let path = write_keypair("unreachable");
    let (stdout, success) = run_cli(&[
        "--rpc-url",
        "http://127.0.0.1:1",
        "--keypair",
        path.to_str().unwrap(),
        "--expected-genesis",
        trading_core::witness::SOON_GENESIS_HASH,
    ]);
    let _ = std::fs::remove_file(&path);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
}

#[test]
fn hostile_dash_url_is_never_a_curl_option() {
    // PR #271 F-22: a "URL" that is really a curl flag must be
    // refused as a non-http(s) endpoint with the single error
    // object — and curl must not act on it (no output file written).
    let path = write_keypair("dash-url");
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let pwn =
        std::env::temp_dir().join(format!("witness-anchor-pwn-{}-{stamp}", std::process::id()));
    let dash_url = format!("-o{}", pwn.display());
    let (stdout, success) = run_cli(&[
        "--rpc-url",
        &dash_url,
        "--keypair",
        path.to_str().unwrap(),
        "--expected-genesis",
        trading_core::witness::SOON_GENESIS_HASH,
    ]);
    let _ = std::fs::remove_file(&path);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
    assert!(
        v["error"].as_str().unwrap().contains("http"),
        "unexpected error: {}",
        v["error"]
    );
    assert!(
        !pwn.exists(),
        "curl wrote an output file: argument injection"
    );
}

#[test]
fn conflicting_explicit_pin_on_a_known_endpoint_is_an_error() {
    // PR #271 F-23: devnet's recorded pin governs; an explicit pin
    // naming a different chain is refused before any RPC traffic
    // (this assertion cannot pass by reaching the real devnet —
    // the conflict error precedes the first call).
    let path = write_keypair("pin-conflict");
    let (stdout, success) = run_cli(&[
        "--rpc-url",
        "https://api.devnet.solana.com",
        "--keypair",
        path.to_str().unwrap(),
        "--expected-genesis",
        trading_core::witness::SOON_GENESIS_HASH,
    ]);
    let _ = std::fs::remove_file(&path);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
    assert!(
        v["error"].as_str().unwrap().contains("conflicts"),
        "unexpected error: {}",
        v["error"]
    );
}

#[test]
fn missing_flag_values_are_errors_not_silent_defaults() {
    // PR #271 F-27: --program-id and --expected-genesis used to
    // default silently on a missing value; every value-taking flag
    // now errors, in the single error object.
    for flag in [
        "--program-id",
        "--expected-genesis",
        "--rpc-url",
        "--keypair",
    ] {
        let (stdout, success) = run_cli(&[flag]);
        assert!(!success, "{flag} with no value must fail");
        let v = single_json(&stdout);
        assert_eq!(v["ok"], serde_json::json!(false));
        assert!(
            v["error"].as_str().unwrap().contains("requires a value"),
            "{flag}: unexpected error: {}",
            v["error"]
        );
    }
}

#[test]
fn backslash_authority_url_is_refused_before_any_rpc() {
    // PR #271 F-41: curl treats `\` as an authority delimiter, so
    // this URL dials `evil.example` — but a parser that ends the
    // authority only on `/ ? #` reads the devnet host behind the `@`
    // and earns it the recorded devnet pin. No explicit
    // --expected-genesis is passed: if the smuggled URL earned the
    // pin, the run would proceed to its first RPC call and fail with
    // a curl/genesis error instead. The refusal must be the no-pin
    // error, which `resolve_genesis_pin` raises before any RPC or
    // curl invocation.
    let path = write_keypair("backslash-authority");
    let (stdout, success) = run_cli(&[
        "--rpc-url",
        "https://evil.example\\@api.devnet.solana.com",
        "--keypair",
        path.to_str().unwrap(),
    ]);
    let _ = std::fs::remove_file(&path);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
    assert!(
        v["error"].as_str().unwrap().contains("--expected-genesis"),
        "unexpected error: {}",
        v["error"]
    );
}

#[test]
fn unpinned_endpoint_is_refused_before_any_rpc() {
    // PR #271 F-16: an endpoint with no recorded pin and no explicit
    // --expected-genesis is refused, with the single error object
    // naming the switch that pins it.
    let path = write_keypair("unpinned");
    let (stdout, success) = run_cli(&[
        "--rpc-url",
        "http://127.0.0.1:8901",
        "--keypair",
        path.to_str().unwrap(),
    ]);
    let _ = std::fs::remove_file(&path);
    assert!(!success);
    let v = single_json(&stdout);
    assert_eq!(v["ok"], serde_json::json!(false));
    assert!(v["error"].as_str().unwrap().contains("--expected-genesis"));
}
