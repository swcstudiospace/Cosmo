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

/// Write a valid throwaway keypair file and return its path.
fn write_keypair() -> std::path::PathBuf {
    let signer = trading_core::witness::WitnessSigner::from_seed(&[7u8; 32]);
    let mut kp = Vec::new();
    kp.extend_from_slice(&[7u8; 32]);
    kp.extend_from_slice(&signer.pubkey_bytes());
    let kp_json = serde_json::to_string(&kp).unwrap();
    let path = std::env::temp_dir().join("witness-anchor-cli-test-keypair.json");
    let mut f = std::fs::File::create(&path).unwrap();
    f.write_all(kp_json.as_bytes()).unwrap();
    drop(f);
    path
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
    let path = write_keypair();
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
fn unpinned_endpoint_is_refused_before_any_rpc() {
    // PR #271 F-16: an endpoint with no recorded pin and no explicit
    // --expected-genesis is refused, with the single error object
    // naming the switch that pins it.
    let path = write_keypair();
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
