//! `witness_anchor` binary (W6): anchor one paper-ledger witness batch
//! to an SVM chain endpoint and verify it back.
//!
//! This is the crate's network-IO surface for the witness lane, in the
//! `build_sample` pattern: JSON-RPC goes through `curl` subprocesses,
//! all cryptography and verification happens in `trading_core::witness`.
//!
//! Usage:
//!   witness_anchor --rpc-url <url> --keypair <solana-keygen json file>
//!                  [--airdrop-lamports <n>]
//!
//! The keypair is throwaway devnet/testnet material living outside the
//! repo (estate secret discipline); its secret is never printed. The
//! output is one structured JSON receipt: chain genesis + slot, the
//! anchor transaction signature, the memo, and the inclusion-proof
//! verification result for a sample leaf — all re-fetched from the
//! chain, not trusted from the send path.

use std::process::Command;
use trading_core::ledger::{Account, Ledger, Posting};
use trading_core::money::Decimal;
use trading_core::witness::{
    attestation_leaf_hash, base58_decode, build_signed_anchor_tx_for_program, inclusion_proof,
    ledger_leaf_hashes, parse_memo, verify_inclusion, Anchor, WitnessSigner, MEMO_PROGRAM_ID,
};

fn rpc(url: &str, method: &str, params: serde_json::Value) -> Result<serde_json::Value, String> {
    let body = serde_json::json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
    let out = Command::new("curl")
        .args([
            "-s",
            "-m",
            "30",
            "-X",
            "POST",
            url,
            "-H",
            "Content-Type: application/json",
            "-d",
        ])
        .arg(body.to_string())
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

fn main() {
    if let Err(e) = run() {
        println!("{}", serde_json::json!({"ok": false, "error": e}));
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let args: Vec<String> = std::env::args().collect();
    let mut rpc_url: Option<String> = None;
    let mut keypair_path: Option<String> = None;
    let mut program_id: String = MEMO_PROGRAM_ID.to_string();
    let mut airdrop_lamports: u64 = 0;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--rpc-url" => {
                rpc_url = args.get(i + 1).cloned();
                i += 2;
            }
            "--keypair" => {
                keypair_path = args.get(i + 1).cloned();
                i += 2;
            }
            "--program-id" => {
                program_id = args.get(i + 1).cloned().unwrap_or_default();
                i += 2;
            }
            "--airdrop-lamports" => {
                airdrop_lamports = args.get(i + 1).and_then(|v| v.parse().ok()).unwrap_or(0);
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

    let genesis = rpc(&rpc_url, "getGenesisHash", serde_json::json!([]))?;
    let slot_before = rpc(&rpc_url, "getSlot", serde_json::json!([]))?;

    if airdrop_lamports > 0 {
        let bal = rpc(&rpc_url, "getBalance", serde_json::json!([payer]))?["value"]
            .as_u64()
            .unwrap_or(0);
        if bal < airdrop_lamports / 2 {
            let _ = rpc(
                &rpc_url,
                "requestAirdrop",
                serde_json::json!([payer, airdrop_lamports]),
            );
            // Give the faucet a moment; the send path will surface a
            // still-empty balance as an RPC error if it did not land.
            std::thread::sleep(std::time::Duration::from_secs(5));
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
    let bh_bytes_vec = base58_decode(bh58)?;
    let mut blockhash = [0u8; 32];
    blockhash.copy_from_slice(&bh_bytes_vec);

    let program_bytes_vec = base58_decode(&program_id)?;
    if program_bytes_vec.len() != 32 {
        return Err(format!(
            "--program-id {program_id} does not decode to 32 bytes"
        ));
    }
    let mut program_bytes = [0u8; 32];
    program_bytes.copy_from_slice(&program_bytes_vec);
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

    // Poll for confirmation.
    let mut status: Option<serde_json::Value> = None;
    for _ in 0..60 {
        let st = rpc(
            &rpc_url,
            "getSignatureStatuses",
            serde_json::json!([[signature], {"searchTransactionHistory": true}]),
        )?;
        if let Some(entry) = st["value"].get(0).filter(|v| !v.is_null()) {
            if entry.get("err").map(|e| !e.is_null()).unwrap_or(false) {
                return Err(format!(
                    "anchor transaction failed on-chain: {}",
                    entry["err"]
                ));
            }
            status = Some(entry.clone());
            break;
        }
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    let status = status.ok_or("anchor transaction not seen within 60s")?;
    let anchor_slot = status["slot"].as_u64().unwrap_or(0);

    // Fetch the transaction back and verify the memo + inclusion proof.
    let tx = rpc(
        &rpc_url,
        "getTransaction",
        serde_json::json!([signature, {"encoding": "jsonParsed", "commitment": "finalized", "maxSupportedTransactionVersion": 0}]),
    )?;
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

    // Inclusion proof for a middle ledger leaf, verified against the
    // anchored root.
    let proof_index = ledger_leaves / 2;
    let proof = inclusion_proof(&leaf_bytes, proof_index)?;
    let proof_ok = verify_inclusion(&leaf_bytes[proof_index], &proof, &anchor.root);

    let receipt = serde_json::json!({
        "ok": memo_matches && root_matches && proof_ok,
        "rpc_url": rpc_url,
        "anchor_program": program_id,
        "genesis_hash": genesis,
        "slot_before": slot_before,
        "payer": payer,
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
    println!("{}", serde_json::to_string_pretty(&receipt).unwrap());
    if receipt["ok"].as_bool() == Some(true) {
        Ok(())
    } else {
        Err("verification failed (see receipt)".into())
    }
}
