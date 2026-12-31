<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin (2/2)","sourcesHash":"bdd198faf7833e0b805965c2177d79539b140b3d33a7258b78f52cbea0ede5a2","sourceSha":"19fd64842358aa93d474d9a53033a234ec19fe16","sources":["cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This binary anchors a deterministic paper-ledger witness batch to an SVM chain endpoint via JSON-RPC and verifies the anchor by re-fetching it.

## Interface

`cosmo_host/native/trading_core/src/bin/witness_anchor.rs` is a binary crate entry point with no library exports; the operating system invokes `main`, which calls `run` and maps its result to an exit code.

The CLI requires `--rpc-url <​url>` and `--keypair <​path>`. Optional flags are `--program-id <​id>` (defaults to `MEMO_PROGRAM_ID` from `trading_core::witness`), `--airdrop-lamports <​n>` (defaults to `0`), and `--expected-genesis <​base58 hash>`. Every value-taking flag errors if its value is missing, and any unknown argument is an error.

Internal functions and their callers within the binary: `curl_args` and `rpc` (called by `run` for every JSON-RPC method), `base64_encode` (called by `run` to encode the signed transaction and to compare custom-program log data), `sample_batch` (called by `run` to build the leaf set), `resolve_genesis_pin` (called by `run` before any RPC), and `airdrop_needed` (called by `run` when `--airdrop-lamports > 0`).

On the verification path `run` prints one pretty-printed JSON receipt containing `ok`, `rpc_url` (the return value of `rpc_origin`), `anchor_program`, `genesis_hash`, `expected_genesis`, `genesis_matches`, `slot_before`, `payer`, `payer_matches`, `root_hex`, `leaf_count`, `ledger_leaves`, `memo`, `signature`, `anchor_slot`, `confirmation_status`, `on_chain_memo`, `memo_matches`, `root_matches`, and an `inclusion_proof` object with `leaf_index`, `leaf_count`, `path_len`, and `verified`.

## Contracts

`main` prints exactly the receipt from `run` on the verification path, or a single `{"ok": false, "error": ...}` object on a hard error; it exits `1` on `Ok(false)` and on `Err`, and returns normally only on `Ok(true)`. The receipt's `ok` is `AnchorChecks::all_pass()` over `memo_matches`, `root_matches`, `proof_ok`, `payer_matches`, and `genesis_matches`, as constructed in `run`.

`resolve_genesis_pin` enforces pin precedence in code: if `expected_genesis_for_rpc` returns a recorded pin and an explicit `--expected-genesis` differs, it returns an error; if they agree or no explicit pin is given, the recorded pin governs; only an endpoint with no recorded pin uses the explicit argument; with neither, it returns an error before any RPC is made. After fetching `getGenesisHash`, `run` errors if the returned hash differs from the resolved pin.

`rpc` rejects any URL not starting with `http:​//` or `https:​//` before spawning `curl`. `curl_args` places the URL last, preceded by `--`, with flags `-s -m 30 -X POST -H Content-Type: application/json -d <​body>`. `rpc` errors on a non-zero `curl` exit status, on undecodable stdout, and on a JSON-RPC `error` field.

Argument parsing rejects a non-numeric `--airdrop-lamports` value rather than defaulting it. `airdrop_needed(balance, requested)` is `requested > 0 && balance <​ requested.div_ceil(2)`; the airdrop path polls the balance up to 30 times at one-second intervals for it to reach `airdrop_lamports.div_ceil(2)` and errors if it does not. A `requestAirdrop` RPC error is returned as an error at that point.

A malformed `getLatestBlockhash` blockhash, a malformed `--program-id`, a `sendTransaction` signature that differs from the locally built signature, a `confirmation_error` on the transaction status, failure to reach finalized status within 90 one-second polls, or a `getTransaction` result still null after 10 attempts each produce a hard error. A fetched on-chain memo that fails `parse_memo` is also a hard error. By contrast, a memo mismatch, root or count mismatch, payer mismatch, genesis mismatch, or failed inclusion proof are recorded as false booleans in the receipt and yield `Ok(false)` and exit `1`, not an error object.

For the default memo program, the on-chain memo is taken from the instruction whose `program` is `spl-memo`, using its `parsed` string. For any other `--program-id`, the memo is the base58-decoded `data` of the instruction whose `programId` equals that id, decoded as UTF-8; if `meta.logMessages` is an array, the code additionally errors unless some log line equals `Program data: <​base64 of those bytes>` — if `logMessages` is absent or not an array, that comparison does not run.

The inclusion proof is built for leaf index `ledger_leaves / 2` and verified with `verify_inclusion` against `anchor.root`. `anchor_tx_payer(&​tx)` must equal the keypair's pubkey string for `payer_matches` to be true.

## Connections

The binary depends on `std::env::args`, `std::fs::read_to_string` for the keypair file, `std::process::Command` to invoke `curl`, `std::thread::sleep`, `std::time::SystemTime`, and `serde_json` for argument, keypair, RPC, and receipt handling. The keypair file is parsed as a JSON array of bytes and passed to `WitnessSigner::from_keypair_bytes`; only `signer.pubkey()` is placed in the receipt.

From `trading_core` it uses `ledger::{Account, Ledger, Posting}`, `money::Decimal`, and from `witness`: `anchor_tx_payer`, `attestation_leaf_hash`, `base58_decode`, `base58_decode_32`, `build_signed_anchor_tx_for_program`, `confirmation_error`, `confirmation_finalized`, `expected_genesis_for_rpc`, `inclusion_proof`, `ledger_leaf_hashes`, `parse_memo`, `rpc_origin`, `verify_inclusion`, `Anchor`, `AnchorChecks`, `WitnessSigner`, `MEMO_PROGRAM_ID`, and `hash_hex`. Their implementations are not in the source given here.

`sample_batch` builds a `Ledger` with three transactions (`fill-0` to `fill-2`, each a negative `Cash` posting of `100 + i`, an `Inventory` posting of `90 + i` in `PLUME`, and a `FeeExpense` posting of `10`), takes `ledger_leaf_hashes` of it, then appends two `attestation_leaf_hash` leaves for fixed lesson byte strings.

JSON-RPC methods called, in order: `getGenesisHash`, `getSlot`, optionally `getBalance` and `requestAirdrop`, `getLatestBlockhash`, `sendTransaction`, `getSignatureStatuses`, and `getTransaction`.

## Review notes

Check any change to flag parsing against the missing-value and unknown-argument errors, and to `--airdrop-lamports` parsing against the non-numeric error. Check changes to `resolve_genesis_pin` against all four arms of its match, including the recorded-pin-conflict error, and confirm pin resolution still happens before the first `rpc` call.

Check changes to `curl_args` ordering (URL after `--`, body as the `-d` argument) and to the `http(s)` prefix test in `rpc`. Check changes to the polling bounds (90 status polls, 10 transaction fetches, 30 airdrop polls) and to the finalized-only break condition using `confirmation_finalized`. Check the two memo-extraction branches separately, including the conditional log-data comparison that only runs when `logMessages` is an array. Check that `payer_matches` still compares `anchor_tx_payer` output to the keypair pubkey, and that new receipt fields do not displace the single-JSON-object output shape on either the success or error path. The included tests cover `curl_args` URL placement, `resolve_genesis_pin` precedence, and `airdrop_needed` rounding; changes to those functions should keep those tests passing.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
