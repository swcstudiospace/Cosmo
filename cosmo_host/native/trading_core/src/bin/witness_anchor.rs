//! `witness_anchor` binary (W6): anchor one paper-ledger witness batch
//! to an SVM chain endpoint and verify it back.
//!
//! This is the crate's network-IO surface for the witness lane, in the
//! `build_sample` pattern: JSON-RPC goes through `curl` subprocesses,
//! all cryptography and verification happens in `trading_core::witness`.
//!
//! Usage:
//!   witness_anchor --rpc-url <url> --keypair <solana-keygen json file>
//!                  [--program-id <id>] [--airdrop-lamports <n>]
//!                  [--expected-genesis <base58 hash>]
//!
//! The keypair is throwaway devnet/testnet material living outside the
//! repo (estate secret discipline); its secret is never printed. The
//! output is exactly one structured JSON receipt: chain genesis + slot,
//! the anchor transaction signature, the memo, and the inclusion-proof
//! verification result for a sample leaf — all re-fetched from the
//! chain, not trusted from the send path. Stdout carries exactly one
//! JSON object on every path, success or failure (PR #271 F-5).
//!
//! The chain is pinned before anything is sent: endpoints this build
//! knows (Solana devnet, the estate SOON deployment) are checked
//! against their recorded genesis hashes, and any other endpoint must
//! be pinned explicitly with --expected-genesis — there is no unpinned
//! mode (PR #271 F-6, F-16). A recorded pin outranks the caller's
//! --expected-genesis: an explicit pin that conflicts with the known
//! endpoint's pin is an error, never a silent override (F-23). The
//! receipt echoes only the endpoint's origin, never the caller's full
//! URL, which may carry credentials (F-18). The fetched anchor
//! transaction must also have been paid for by this keypair's
//! account — a well-formed memo from anyone else is not an anchor by
//! this witness (PR #271 F-7).

use std::process::Command;
use trading_core::ledger::{Account, Ledger, Posting};
use trading_core::money::Decimal;
use trading_core::witness::{
    anchor_tx_payer, attestation_leaf_hash, base58_decode, base58_decode_32,
    build_signed_anchor_tx_for_program, confirmation_error, confirmation_finalized,
    expected_genesis_for_rpc, inclusion_proof, ledger_leaf_hashes, parse_memo, rpc_origin,
    verify_inclusion, Anchor, AnchorChecks, WitnessSigner, MEMO_PROGRAM_ID,
};

/// The curl argument vector for one JSON-RPC POST. The URL comes
/// last, behind a `--` separator: curl parses every leading-dash
/// argument as an option, so a caller-supplied URL in option
/// position is an argument-injection hole (a "URL" like
/// `-o/tmp/pwn` or `--config …` would be executed as curl flags,
/// PR #271 F-22). Behind `--` it can only ever be a URL.
fn curl_args(url: &str, body: &str) -> Vec<String> {
    [
        "-s",
        "-m",
        "30",
        "-X",
        "POST",
        "-H",
        "Content-Type: application/json",
        "-d",
        body,
        "--",
        url,
    ]
    .iter()
    .map(ToString::to_string)
    .collect()
}

fn rpc(url: &str, method: &str, params: serde_json::Value) -> Result<serde_json::Value, String> {
    // Only http(s) endpoints are ever dialed; anything else (a
    // leading-dash string included) is refused before curl runs.
    if !url.starts_with("http://") && !url.starts_with("https://") {
        return Err(format!(
            "rpc {method}: endpoint is not an http(s) URL: {}",
            rpc_origin(url)
        ));
    }
    let body = serde_json::json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
    let out = Command::new("curl")
        .args(curl_args(url, &body.to_string()))
        .output()
        .map_err(|e| format!("curl spawn: {e}"))?;
    if !out.status.success() {
        return Err(format!("curl failed for {method}: status {}", out.status));
    }
    let v: serde_json::Value =
        serde_json::from_slice(&out.stdout).map_err(|e| format!("rpc {method} decode: {e}"))?;
    if let Some(err) = v.get("error") {
        return Err(format!("rpc {method} error: {err}"));
    }
    Ok(v["result"].clone())
}

fn base64_encode(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::new();
    for chunk in data.chunks(3) {
        let b = [
            chunk[0] as u32,
            *chunk.get(1).unwrap_or(&0) as u32,
            *chunk.get(2).unwrap_or(&0) as u32,
        ];
        let n = (b[0] << 16) | (b[1] << 8) | b[2];
        s.push(T[(n >> 18) as usize & 63] as char);
        s.push(T[(n >> 12) as usize & 63] as char);
        s.push(if chunk.len() > 1 {
            T[(n >> 6) as usize & 63] as char
        } else {
            '='
        });
        s.push(if chunk.len() > 2 {
            T[n as usize & 63] as char
        } else {
            '='
        });
    }
    s
}

/// A deterministic sample paper ledger (the witness batch payload):
/// three balanced fills plus two lesson attestations.
fn sample_batch() -> Result<(Vec<[u8; 32]>, usize), String> {
    let mut ledger = Ledger::new();
    for i in 0..3i64 {
        let qty = Decimal::from_i64(100 + i);
        ledger.append_transaction(
            &format!("fill-{i}"),
            &format!("paper-fill-evidence-{i}"),
            vec![
                Posting {
                    account: Account::Cash,
                    amount: Decimal::ZERO.checked_sub(qty)?,
                    instrument: None,
                },
                Posting {
                    account: Account::Inventory,
                    amount: Decimal::from_i64(90 + i),
                    instrument: Some("PLUME".into()),
                },
                Posting {
                    account: Account::FeeExpense,
                    amount: Decimal::from_i64(10),
                    instrument: None,
                },
            ],
        )?;
    }
    let mut leaves = ledger_leaf_hashes(&ledger)?;
    let leaf_count_ledger = leaves.len();
    for lesson in [
        b"lesson:stale-feed-halt-fired".as_slice(),
        b"lesson:slippage-model-pessimistic".as_slice(),
    ] {
        leaves.push(attestation_leaf_hash(lesson));
    }
    Ok((leaves, leaf_count_ledger))
}

/// Resolve which genesis pin governs this run. Precedence (PR #271
/// F-23): a recorded pin for a known endpoint WINS — an explicit
/// --expected-genesis that agrees with it is redundant, and one that
/// conflicts is an error, because silently preferring the caller's
/// pin would let any caller re-point a known endpoint at a different
/// chain and defeat the pin entirely (F-6). Only an endpoint with no
/// recorded pin is governed by the explicit argument, and with
/// neither there is no pin and no run (F-16).
fn resolve_genesis_pin(rpc_url: &str, explicit: Option<&str>) -> Result<String, String> {
    match (expected_genesis_for_rpc(rpc_url), explicit) {
        (Some(known), Some(pin)) if pin != known => Err(format!(
            "--expected-genesis {pin} conflicts with the recorded pin {known} for endpoint {} — the recorded pin governs a known endpoint",
            rpc_origin(rpc_url)
        )),
        (Some(known), _) => Ok(known.to_string()),
        (None, Some(pin)) => Ok(pin.to_string()),
        (None, None) => Err(format!(
            "no genesis pin for endpoint {} — pass --expected-genesis <hash> to pin it explicitly",
            rpc_origin(rpc_url)
        )),
    }
}

/// Whether the balance warrants an airdrop of `requested` lamports:
/// fire when the balance is below half the request, rounded up, so
/// the smallest request (1 lamport) still fires on an empty account
/// — `requested / 2` floors to 0 there and never fires (PR #271
/// F-25).
fn airdrop_needed(balance: u64, requested: u64) -> bool {
    requested > 0 && balance < requested.div_ceil(2)
}

fn main() {
    // Exactly one JSON object reaches stdout on every path (F-5):
    // run() prints the receipt itself on the verification path and
    // reports Ok(false) for a failed verification; only a hard error
    // (Err) is printed here, as the single error object.
    match run() {
        Ok(true) => {}
        Ok(false) => std::process::exit(1),
        Err(e) => {
            println!("{}", serde_json::json!({"ok": false, "error": e}));
            std::process::exit(1);
        }
    }
}

fn run() -> Result<bool, String> {
    let args: Vec<String> = std::env::args().collect();
    let mut rpc_url: Option<String> = None;
    let mut keypair_path: Option<String> = None;
    let mut program_id: String = MEMO_PROGRAM_ID.to_string();
    let mut airdrop_lamports: u64 = 0;
    let mut expected_genesis_arg: Option<String> = None;
    let mut i = 1;
    while i < args.len() {
        // Every value-taking flag errors on a missing value; none
        // silently defaults (PR #271 F-27 — --program-id used to
        // fall back to an empty id, --expected-genesis to no pin).
        match args[i].as_str() {
            "--rpc-url" => {
                rpc_url = Some(args.get(i + 1).ok_or("--rpc-url requires a value")?.clone());
                i += 2;
            }
            "--keypair" => {
                keypair_path = Some(args.get(i + 1).ok_or("--keypair requires a value")?.clone());
                i += 2;
            }
            "--program-id" => {
                program_id = args
                    .get(i + 1)
                    .ok_or("--program-id requires a value")?
                    .clone();
                i += 2;
            }
            "--airdrop-lamports" => {
                // A mistyped amount is an error, never a silent 0
                // (PR #271 F-20).
                let v = args
                    .get(i + 1)
                    .ok_or("--airdrop-lamports requires a value")?;
                airdrop_lamports = v
                    .parse()
                    .map_err(|_| format!("--airdrop-lamports: not a valid lamport count: {v}"))?;
                i += 2;
            }
            "--expected-genesis" => {
                expected_genesis_arg = Some(
                    args.get(i + 1)
                        .ok_or("--expected-genesis requires a value")?
                        .clone(),
                );
                i += 2;
            }
            other => return Err(format!("unknown argument {other}")),
        }
    }
    let rpc_url = rpc_url.ok_or("--rpc-url is required")?;
    let keypair_path = keypair_path.ok_or("--keypair is required")?;

    let kp_json =
        std::fs::read_to_string(&keypair_path).map_err(|e| format!("keypair read: {e}"))?;
    let kp_arr: Vec<u8> = serde_json::from_str(&kp_json)
        .map_err(|e| format!("keypair decode (expected solana JSON array): {e}"))?;
    let signer = WitnessSigner::from_keypair_bytes(&kp_arr)?;
    let payer = signer.pubkey();

    // Resolve the genesis pin before any RPC traffic (PR #271 F-16):
    // a known endpoint carries its recorded pin; any other endpoint
    // must be pinned explicitly with --expected-genesis. There is no
    // unpinned mode — an attestation this binary cannot tie to a
    // known chain is not issued at all.
    let expected_genesis = resolve_genesis_pin(&rpc_url, expected_genesis_arg.as_deref())?;
    let genesis = rpc(&rpc_url, "getGenesisHash", serde_json::json!([]))?;
    let genesis_hash = genesis
        .as_str()
        .ok_or("getGenesisHash: no genesis hash in result")?;
    // A mismatch means the RPC does not reach the chain the caller
    // believes it does — refuse to anchor (F-6).
    if genesis_hash != expected_genesis {
        return Err(format!(
            "genesis mismatch: expected {expected_genesis}, RPC reports {genesis_hash} — refusing to anchor to an unpinned chain"
        ));
    }
    let slot_before = rpc(&rpc_url, "getSlot", serde_json::json!([]))?;

    if airdrop_lamports > 0 {
        let balance = |rpc_url: &str| -> Result<u64, String> {
            Ok(
                rpc(rpc_url, "getBalance", serde_json::json!([payer]))?["value"]
                    .as_u64()
                    .unwrap_or(0),
            )
        };
        let bal = balance(&rpc_url)?;
        if airdrop_needed(bal, airdrop_lamports) {
            // A refused airdrop (e.g. the closed devnet RPC faucet) is
            // this run's real error: surface it here instead of
            // discarding it and failing later, misleadingly, on the
            // still-empty balance (PR #271 F-19).
            rpc(
                &rpc_url,
                "requestAirdrop",
                serde_json::json!([payer, airdrop_lamports]),
            )
            .map_err(|e| format!("requestAirdrop refused: {e}"))?;
            // Wait for the airdrop to actually land — poll the
            // balance until it reaches the level that made the
            // airdrop necessary, bounded at 30 polls, instead of a
            // blind sleep that races slow faucets (PR #271 F-25).
            let target = airdrop_lamports.div_ceil(2);
            let mut landed = balance(&rpc_url)?;
            for _ in 0..30 {
                if landed >= target {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_secs(1));
                landed = balance(&rpc_url)?;
            }
            if landed < target {
                return Err(format!(
                    "airdrop of {airdrop_lamports} lamports did not land: balance still {landed} after 30s"
                ));
            }
        }
    }

    let (leaves, ledger_leaves) = sample_batch()?;
    let leaf_bytes: Vec<Vec<u8>> = leaves.iter().map(|h| h.to_vec()).collect();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|e| format!("clock: {e}"))?
        .as_millis() as u64;
    let anchor = Anchor::over(&leaves, now_ms)?;
    let memo = anchor.memo()?;

    let bh = rpc(
        &rpc_url,
        "getLatestBlockhash",
        serde_json::json!([{"commitment": "finalized"}]),
    )?;
    let bh58 = bh["value"]["blockhash"]
        .as_str()
        .ok_or("getLatestBlockhash: no blockhash")?;
    // A malformed blockhash from the RPC is an error receipt, never a
    // panic from copy_from_slice (F-4).
    let blockhash =
        base58_decode_32(bh58).map_err(|e| format!("getLatestBlockhash blockhash: {e}"))?;

    let program_bytes =
        base58_decode_32(&program_id).map_err(|e| format!("--program-id {program_id}: {e}"))?;
    let (tx_bytes, signature) =
        build_signed_anchor_tx_for_program(&signer, &blockhash, &memo, &program_bytes)?;
    let sent = rpc(
        &rpc_url,
        "sendTransaction",
        serde_json::json!([base64_encode(&tx_bytes), {"encoding": "base64", "skipPreflight": false}]),
    )?;
    let sent_sig = sent.as_str().ok_or("sendTransaction: no signature")?;
    if sent_sig != signature {
        return Err(format!(
            "sendTransaction returned {sent_sig}, expected {signature}"
        ));
    }

    // Poll until the transaction is FINALIZED, bounded at 90 polls
    // (F-2): the read-back below uses finalized commitment, so stopping
    // at the first non-null status (processed/confirmed) raced it and
    // produced spurious verification failures.
    let mut status: Option<serde_json::Value> = None;
    for _ in 0..90 {
        let st = rpc(
            &rpc_url,
            "getSignatureStatuses",
            serde_json::json!([[signature], {"searchTransactionHistory": true}]),
        )?;
        if let Some(entry) = st["value"].get(0).filter(|v| !v.is_null()) {
            if let Some(err) = confirmation_error(entry) {
                return Err(format!("anchor transaction failed on-chain: {err}"));
            }
            if confirmation_finalized(entry) {
                status = Some(entry.clone());
                break;
            }
        }
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    let status = status.ok_or("anchor transaction not finalized within 90s")?;
    let anchor_slot = status["slot"].as_u64().unwrap_or(0);

    // Fetch the transaction back and verify the memo + inclusion
    // proof. Retried (F-2): a just-finalized transaction can lag on
    // the serving node, so a single read is not proof of absence.
    let mut tx = serde_json::Value::Null;
    let mut last_err = String::new();
    for attempt in 0..10 {
        match rpc(
            &rpc_url,
            "getTransaction",
            serde_json::json!([signature, {"encoding": "jsonParsed", "commitment": "finalized", "maxSupportedTransactionVersion": 0}]),
        ) {
            Ok(v) if !v.is_null() => {
                tx = v;
                break;
            }
            Ok(_) => last_err = "null result".to_string(),
            Err(e) => last_err = e,
        }
        if attempt < 9 {
            std::thread::sleep(std::time::Duration::from_secs(1));
        }
    }
    if tx.is_null() {
        return Err(format!(
            "getTransaction: transaction not available after 10 attempts ({last_err})"
        ));
    }
    let instructions = tx["transaction"]["message"]["instructions"]
        .as_array()
        .ok_or("getTransaction: no instructions")?;
    let on_chain_memo = if program_id == MEMO_PROGRAM_ID {
        instructions
            .iter()
            .find(|ix| ix["program"].as_str() == Some("spl-memo"))
            .and_then(|ix| ix["parsed"].as_str())
            .ok_or("getTransaction: no spl-memo instruction found")?
            .to_string()
    } else {
        // Custom anchor program (SOON's cosmo_witness_log): the memo is
        // the instruction data, base58 in the compiled view.
        let ix = instructions
            .iter()
            .find(|ix| ix["programId"].as_str() == Some(program_id.as_str()))
            .ok_or("getTransaction: no instruction for the anchor program found")?;
        let data58 = ix["data"]
            .as_str()
            .ok_or("anchor instruction has no data")?;
        let bytes = base58_decode(data58)?;
        // The program also emits the bytes via sol_log_data; when the
        // log is present it must agree with the instruction data.
        if let Some(logs) = tx["meta"]["logMessages"].as_array() {
            let want_b64 = base64_encode(&bytes);
            let logged = logs.iter().any(|l| {
                l.as_str()
                    .map(|s| s == format!("Program data: {want_b64}"))
                    .unwrap_or(false)
            });
            if !logged {
                return Err("anchor program log data does not match instruction data".into());
            }
        }
        String::from_utf8(bytes).map_err(|e| format!("anchor instruction data not UTF-8: {e}"))?
    };
    let memo_matches = on_chain_memo == memo;
    let parsed = parse_memo(&on_chain_memo).ok_or("on-chain memo does not parse as a v1 anchor")?;
    let root_matches = parsed.root == anchor.root && parsed.count == anchor.count;
    // The anchor is only this witness's anchor if this witness paid
    // for the transaction carrying it (F-7).
    let payer_matches = anchor_tx_payer(&tx).as_deref() == Some(payer.as_str());

    // Inclusion proof for a middle ledger leaf, verified against the
    // anchored root.
    let proof_index = ledger_leaves / 2;
    let proof = inclusion_proof(&leaf_bytes, proof_index)?;
    let proof_ok = verify_inclusion(&leaf_bytes[proof_index], &proof, &anchor.root);

    let genesis_matches = genesis_hash == expected_genesis;
    let checks = AnchorChecks {
        memo_matches,
        root_matches,
        proof_ok,
        payer_matches,
        genesis_matches,
    };
    let receipt = serde_json::json!({
        "ok": checks.all_pass(),
        "rpc_url": rpc_origin(&rpc_url),
        "anchor_program": program_id,
        "genesis_hash": genesis,
        "expected_genesis": expected_genesis,
        "genesis_matches": genesis_matches,
        "slot_before": slot_before,
        "payer": payer,
        "payer_matches": payer_matches,
        "root_hex": trading_core::witness::hash_hex(&anchor.root),
        "leaf_count": anchor.count,
        "ledger_leaves": ledger_leaves,
        "memo": memo,
        "signature": signature,
        "anchor_slot": anchor_slot,
        "confirmation_status": status["confirmationStatus"],
        "on_chain_memo": on_chain_memo,
        "memo_matches": memo_matches,
        "root_matches": root_matches,
        "inclusion_proof": {
            "leaf_index": proof.leaf_index,
            "leaf_count": proof.leaf_count,
            "path_len": proof.path.len(),
            "verified": proof_ok
        }
    });
    // The receipt is the one JSON object this run prints (F-5): a
    // failed verification reports through it (ok: false) and the
    // process exit code, never through a second error object.
    println!("{}", serde_json::to_string_pretty(&receipt).unwrap());
    Ok(receipt["ok"].as_bool() == Some(true))
}

#[cfg(test)]
mod tests {
    use super::*;
    use trading_core::witness::{DEVNET_GENESIS_HASH, SOON_GENESIS_HASH};

    #[test]
    fn curl_args_put_the_url_behind_double_dash() {
        // PR #271 F-22: the URL is the final argument and the one
        // before it is `--`, so curl can never parse the URL as
        // options — including a hostile leading-dash "URL".
        for url in [
            "https://api.devnet.solana.com",
            "-o/tmp/pwn",
            "--config=/tmp/evil",
            "-K/etc/passwd",
        ] {
            let args = curl_args(url, "{}");
            let dashdash = args.iter().position(|a| a == "--").unwrap();
            assert_eq!(args[dashdash + 1], url, "url must follow --: {url}");
            assert_eq!(args.last().map(String::as_str), Some(url));
            // The request body is an option argument (-d), never in
            // URL position.
            let d = args.iter().position(|a| a == "-d").unwrap();
            assert_eq!(args[d + 1], "{}");
            assert!(d < dashdash);
        }
    }

    #[test]
    fn known_pin_wins_and_conflict_is_an_error() {
        // PR #271 F-23: a recorded pin governs its endpoint; an
        // explicit pin that conflicts is refused, one that agrees
        // is redundant, and only unknown endpoints take the
        // caller's pin.
        let devnet = "https://api.devnet.solana.com";
        assert_eq!(
            resolve_genesis_pin(devnet, None).unwrap(),
            DEVNET_GENESIS_HASH
        );
        assert_eq!(
            resolve_genesis_pin(devnet, Some(DEVNET_GENESIS_HASH)).unwrap(),
            DEVNET_GENESIS_HASH
        );
        let err = resolve_genesis_pin(devnet, Some(SOON_GENESIS_HASH)).unwrap_err();
        assert!(err.contains("conflicts"), "unexpected error: {err}");
        assert_eq!(
            resolve_genesis_pin("http://127.0.0.1:9999", Some(SOON_GENESIS_HASH)).unwrap(),
            SOON_GENESIS_HASH
        );
        assert!(resolve_genesis_pin("http://127.0.0.1:9999", None).is_err());
    }

    #[test]
    fn airdrop_threshold_rounds_up() {
        // PR #271 F-25: half the request, rounded up — a 1-lamport
        // request on an empty account must still fire.
        assert!(airdrop_needed(0, 1));
        assert!(!airdrop_needed(1, 1));
        assert!(airdrop_needed(4, 10));
        assert!(!airdrop_needed(5, 10));
        assert!(airdrop_needed(0, 3));
        assert!(!airdrop_needed(2, 3));
        assert!(!airdrop_needed(0, 0));
        assert!(!airdrop_needed(100, 0));
    }
}
