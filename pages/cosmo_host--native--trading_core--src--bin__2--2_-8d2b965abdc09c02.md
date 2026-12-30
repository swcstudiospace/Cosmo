<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin (2/2)","sourcesHash":"7bb72a3a196c624272b298c71ba2641ff1c7e4ed94355ee9efc2cfdfe4f05f15","sourceSha":"3f49ba15c3b6d86064d93c53468f7685dfdce37b","sources":["cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

The `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` binary anchors a deterministic sample paper-ledger batch to an SVM JSON-RPC endpoint and verifies it by fetching the anchor transaction back from the chain.

## Interface

This file defines a binary with `main` as the entry point; it exports no library items in the code shown. `main` calls `run` and maps its result to exit status and output: a successful verification exits with status 0, a failed verification receipt exits with status 1, and an `Err` prints one JSON object of the form `{"ok": false, "error": ...}` and exits with status 1.

The command-line interface parsed in `run` is:

- `--rpc-url <​url>` (required)
- `--keypair <​path>` (required), read as a Solana JSON byte array and passed to `WitnessSigner::from_keypair_bytes`
- `--program-id <​id>` (defaults to `MEMO_PROGRAM_ID` from `trading_core::witness`)
- `--airdrop-lamports <​n>` (defaults to `0`; parse failure is an error)
- `--expected-genesis <​hash>` (optional argument, subject to the pin-resolution rules below)

Every value-taking flag errors when its value is missing; an unrecognized argument is an error. On the verification path, `run` prints one pretty-printed JSON receipt containing the RPC origin, program id, genesis values, slots, payer, root, leaf counts, memo, signature, on-chain memo, and boolean match fields plus an inclusion-proof summary.

Internal helpers are `curl_args`, `rpc`, `base64_encode`, `sample_batch`, `resolve_genesis_pin`, and `airdrop_needed`.

## Contracts

`run` resolves the genesis pin before any RPC call via `resolve_genesis_pin`: a recorded pin from `expected_genesis_for_rpc` governs its endpoint and a conflicting `--expected-genesis` is an error; an unknown endpoint uses the explicit pin; with neither, the run fails. `rpc` is then called for `getGenesisHash`, and a hash unequal to the pin aborts the run.

`rpc` rejects URLs not starting with `http:​//` or `https:​//` and reports the endpoint through `rpc_origin`. It invokes `curl` via `Command`, treats a non-success curl status, undecodable JSON, or a JSON-RPC `error` field as `Err`. `curl_args` builds `-s -m 30 -X POST` with a JSON content-type header, the body passed to `-d`, and the URL last after a `--` element.

`airdrop_needed(balance, requested)` is true only when `requested > 0` and `balance <​ requested.div_ceil(2)`. When an airdrop fires, a `requestAirdrop` error aborts the run; the balance is then polled up to 30 times at 1-second intervals until it reaches `airdrop_lamports.div_ceil(2)`, otherwise the run errors.

The decoded blockhash and program id must each decode with `base58_decode_32`; decoding failures are returned as errors. The signature returned by `sendTransaction` must equal the locally built signature. Confirmation polling calls `getSignatureStatuses` up to 90 times: an on-chain confirmation error aborts, only a finalized status breaks the loop, and timeout after 90 polls is an error.

The transaction is fetched with `getTransaction` for up to 10 attempts; a null result after that is an error. For the memo program it extracts the `spl-memo` instruction's parsed string; for any other program id it finds the instruction with that `programId`, base58-decodes its `data`, and — when `meta.logMessages` is an array — requires an entry `Program data: <​base64 of those bytes>` or errors. The receipt's `ok` is the conjunction of memo equality, parsed root and count equality with the local `Anchor`, `verify_inclusion` for `ledger_leaves / 2`, `anchor_tx_payer` matching the signer's pubkey, and genesis equality.

## Connections

The binary depends on `trading_core::ledger` (`Ledger`, `Account`, `Posting`), `trading_core::money::Decimal`, and `trading_core::witness` (including `Anchor`, `WitnessSigner`, `ledger_leaf_hashes`, `attestation_leaf_hash`, `build_signed_anchor_tx_for_program`, `parse_memo`, `inclusion_proof`, `verify_inclusion`, `expected_genesis_for_rpc`, `rpc_origin`, `anchor_tx_payer`, `confirmation_error`, `confirmation_finalized`, `base58_decode`, `base58_decode_32`, `hash_hex`, `MEMO_PROGRAM_ID`). It uses `std::process::Command` for `curl`, `std::fs` for the keypair file, `std::thread`/`std::time` for polling and the anchor timestamp, and `serde_json` for argument-independent JSON handling. `sample_batch` builds three transactions in a local `Ledger` and appends two attestation leaf hashes.

## Review notes

Check that any change preserves: single-JSON stdout on both success and error paths; genesis pin precedence and mismatch refusal; the URL's position after `--` in `curl_args` and the http(s) gate in `rpc`; use of `rpc_origin` (not the raw URL) in errors and the receipt; the finalized-commitment polling bound and the 10-attempt fetch-back; the payer, memo, root, and inclusion checks feeding `ok`; the memo-program versus custom-program extraction branches; and the ceiling-half airdrop threshold. The in-file tests cover `curl_args` URL placement, `resolve_genesis_pin` precedence, and `airdrop_needed` rounding, so changes to those helpers should keep those cases meaningful.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
