# W6 Receipt — SOON witness lane (Cosmo Trading Component)

**Wave:** W6 (build plan §8 S1–S2, §9 row W6)
**Branch:** `feat/trading-w6-soon-witness` off main `a0c47fbe`
**Date:** 2026-12-25 (Australia/Sydney)
**Swarm:** correlation `muse-cosmo-trading-component-20261224`, task CT-w6.
**Mode held:** paper only; devnet/testnet only; no live trading, no real
funds, no mainnet, no token. On-chain payload is exactly one anchor memo
(hashes + count) per batch — no market payloads, no personal data, no keys.

## S1 — SOON devnet on Texas: LIVE (pre-existing deployment, verified)

The census found the chain already running (built by an earlier seat);
W6 verified it and built on it — nothing was rebuilt.

- Repo/compose: `~/src/repos/soon-testnet` (Texas), project `soon-testnet`,
  containers `node` / `rpc` / `l1`, restart-unless-stopped, up since
  2026-12-24.
- Sequencer node: SOON v0.7.4 image (reports 0.7.2) under QEMU (Texas CPU
  lacks AVX2), sequencer + faucet enabled, full RPC API.
- RPC (loopback only, via nginx door): `http://127.0.0.1:8899`, ws `:8900`.
- Live evidence 2026-12-25: `getHealth` = ok; genesis hash
  `7n1t7w5w44YAJTWFqrGZmnw3mt4hFYYsEN4pXe5ncxPt`; solana-core 2.0.14;
  slot 31276 at census, 32128–32129 during the anchor run (~2 s cadence).
- L1: private Anvil, chain-id 31337 (`l1` container).

**Runbook (S1 deliverable):**

| Task | Command (on Texas) |
| --- | --- |
| Status | `cd ~/src/repos/soon-testnet && docker compose ps` |
| Health / slot | `curl -s http://127.0.0.1:8899 -X POST -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"getHealth"}'` (same shape for `getSlot`) |
| Logs | `docker compose logs -f node` |
| Stop / start | `docker compose stop` / `docker compose up -d` |
| Smoke test | `python3 -I scripts/smoke.py http://127.0.0.1:8899` |
| First setup / repair | `./setup.sh` (keeps existing keys and ledger) |
| Remote use | SSH tunnel: `ssh -L 8899:127.0.0.1:8899 -L 8900:127.0.0.1:8900 administrator@<texas>` |

**Divergences from §8-S1, stated plainly (not claimed as met):**
settlement is the private local Anvil, *not* a public Ethereum testnet;
there is *no AltDA* (no EigenDA/Avail leg) and *no batcher/proposer* —
SOON does not publish those images, so nothing is posted to L1 and there
are no fraud proofs. This matches the soon-testnet repo's own README.
Public-testnet settlement + DA remain for the §8-S3 measure-and-decide
gate (owner decision), registered as remainder `W6-R1` below.

## S2 — Witness port: built, SOON side verified live; devnet side blocked on faucet

New Rust module `trading_core::witness` + `witness_anchor` binary +
`cosmo_witness_log` BPF program:

- **Merkle seam byte-compatible with Substrate `packages/ledger`:** RFC 6962
  tree hash over paper-ledger entry hashes + lesson-attestation hashes;
  inclusion proofs (audit paths) generated and verified in-crate
  (proof sweep n=1..17, tamper cases, in `cargo test`: 164 lib tests green,
  clippy `-D warnings` clean, rustfmt clean on the new files).
- **Anchor memo, incumbent wire format:** `substrate:v1:<hour-iso>:<root_hex>:<count>`.
- **One adapter, any SVM endpoint.** Library stays network-free (crate law);
  the binary drives JSON-RPC via `curl` (the `build_sample` pattern),
  builds + ed25519-signs a legacy memo-carrying transaction in Rust
  (new dep: `ed25519-dalek` 2). Throwaway keypair lives only at
  `~/.cosmo-trading-witness/witness.json` on Texas (dir 0700, file 0600);
  never in the repo, logs, or chat. Payer pubkey:
  `4ZTCGH3PSHcneNnZiNs3HH7CsbcdMDXRs8KH7WsGwtsv`.
- **SOON genesis has no SPL Memo program** (verified: Memo v1/v2/v3 ids all
  absent; only System/BPF loaders/Config/Stake/L1BlockInfo exist). Fix
  applied in-run: a minimal BPF program `cosmo_witness_log`
  (`cosmo_host/native/witness_program/`, solana-program =2.0.13, dep tree
  pinned to the Agave-2.0 era for the v1.42 platform-tools cargo) that
  emits the instruction data via `sol_log_data` and succeeds — the memo
  lands as instruction data + program log. Built with Agave 2.0.25
  `cargo-build-sbf`; deployed to SOON:
  - Program id: `8Uj7DzHoEkqPcuaGVPeoqxr9LFdgYHho3FEwAkHUpeEz`
  - Deploy signature: `6rAWHB2LrAYbAMNw8KknZBnN5ZBEojVMpmGz1AcUwBHvojKocoN2EjBzrGurFNKdEWyVP7KZuj4BZvC6EWoX2Zu`

### SOON anchor — VERIFIED (acceptance evidence, chain 1 of 2)

`witness_anchor --rpc-url http://127.0.0.1:8899 --program-id 8Uj7DzHoEkqPcuaGVPeoqxr9LFdgYHho3FEwAkHUpeEz`
over a sample batch (9 paper-ledger leaves from 3 balanced fills + 2 lesson
attestations = 11 leaves):

- root `b2b33f901ab32ada313aef1036db0363c13e6a0b0a309ad428aec2854366cab0`
- memo `substrate:v1:2026-12-24T21:00:00.000Z:b2b33f901ab32ada313aef1036db0363c13e6a0b0a309ad428aec2854366cab0:11`
- signature `2EXqvESPYH92u5AMd8XNAqcexo6cM6PZ9t3VAwpMgQikssQBk5YvWAn6LtATo2jk7vvk8gjfstf9SGSC2k4uzUXk`, slot **32129**, finalized
- Re-fetched via `getTransaction`: on-chain memo == sent memo; parsed root
  + count match; **inclusion proof for leaf 4/11 verified against the
  anchored root** (`ok: true` in the binary's JSON receipt).

### Solana devnet anchor — BLOCKED on faucet (prepared switch, not a code defect)

The identical code path targets `https://api.devnet.solana.com` with the
SPL Memo program. It cannot land today: the payer holds 0 devnet SOL and
**the public devnet RPC faucet is closed** — `requestAirdrop` answers
HTTP 410 *"The RPC faucet is closed on this cluster. Request test SOL at
https://faucet.solana.com"* (verified 2026-12-25; also closed on
api.testnet.solana.com; PublicNode/Omniatech endpoints do not serve
airdrops; the pre-existing Substrate payer `~/.config/solana/id.json`
also holds 0 — consistent with a devnet reset). faucet.solana.com is a
browser + captcha flow, which this seat cannot drive.

**Prepared switch (one step, then one command):**
1. In a browser: open `https://faucet.solana.com`, request a devnet
   airdrop (any amount ≥ 0.1 SOL) to
   `4ZTCGH3PSHcneNnZiNs3HH7CsbcdMDXRs8KH7WsGwtsv`.
2. Then on Texas:
   `cd ~/src/repos/Cosmo/.wt/w6-soon-witness/cosmo_host/native/trading_core && ./target/debug/witness_anchor --rpc-url https://api.devnet.solana.com --keypair ~/.cosmo-trading-witness/witness.json`
   — prints the same JSON receipt shape with `ok: true` when the devnet
   anchor + inclusion proof verify. (Registered as remainder `W6-R2`.)

## Verification

- `cargo test` (trading_core): 164 lib + 3 bin tests green.
- `cargo clippy --all-targets -D warnings`: clean.
- `rustfmt --check` on new/changed files: clean. (Pre-existing fmt drift
  in unrelated trading_core files at HEAD was left untouched.)
- Leverage pass: see addendum below (recorded at gate time).

## Remainders

- `W6-R1` (§8-S3 class): public Ethereum-testnet settlement + AltDA for
  the SOON lane — owner decision gate, per build plan §8-S3.
- `W6-R2`: Solana-devnet anchor run — awaits the faucet switch above;
  code path identical to the verified SOON run, unit-verified offline
  (signed-tx test verifies the ed25519 signature + memo payload).

## Addendum — leverage pass attempt (2026-12-25, gate time)

Attempted via `~/workspace/custom-connectors/custom.cosmo/bin/cosmo-mcp-host.py`:
`lead_roster_status` and `qua_secret_scan` both returned the host's
Phoenix **CompileError HTML page** instead of JSON; `list-tools` works
(the helper's static catalogue) but the served host answers
`GET /health` with **500** and its log repeats
`** (RuntimeError) could not compile application: cosmo_host.` — the
production host compiles from the **main checkout**, which another
programme has in a non-compiling in-flight state (a `mix test` against
the main tree was running concurrently). This branch changes no Elixir
and does not touch the main checkout; the host fault is not W6's to fix
in another seat's tree. **No leverage receipts could be issued** —
recorded honestly rather than claimed. Local gate equivalents run in
the worktree: `cargo test` 164+3 green, clippy clean (above). The four
calls (qua_gates_run, qua_secret_scan, qua_supply_chain_check,
lead_roster_status) should be re-run once the production host compiles
again; CI on PR #271 runs the host + Bazel gates independently.

## Addendum 2 — W6-R2 CLOSED: Solana devnet anchor verified (2026-12-25)

The owner completed the prepared faucet switch himself (web faucet at
faucet.solana.com, devnet, 2026-12-25 ~08:37 AEDT). The devnet leg then
ran with the exact command recorded in the S2 section above:

- Payer balance before the run: **10,000,000,000 lamports (10 SOL)** at
  finalized commitment (RPC `getBalance`, slot 536722565) — above the
  ≥ 0.1 SOL threshold.
- Command: `./target/debug/witness_anchor --rpc-url
  https://api.devnet.solana.com --keypair
  ~/.cosmo-trading-witness/witness.json`, from
  `cosmo_host/native/trading_core` in this worktree.
- Binary receipt: `ok: true`; signature
  `4A8CR6xmZc1x5mC4APwNRKSpPJfgzynWLzfQgxmrzjzNxqL1w99gx9E1QcaT2KxAGVhR7H4487iN6vLkBxULAhrL`;
  anchor slot **536722584**, confirmation **finalized**; anchor program
  SPL Memo `MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr`; genesis
  `EtWTRABZaYq6iMfeYKouRu166VU2xqa1wcaWoxPkrZBG`.
- Same batch as the SOON leg: root
  `b2b33f901ab32ada313aef1036db0363c13e6a0b0a309ad428aec2854366cab0`,
  11 leaves; on-chain memo == sent memo (`memo_matches: true`,
  `root_matches: true`); inclusion proof for leaf 4/11 verified
  (`verified: true`).
- Independently re-fetched via `getTransaction` (finalized): status Ok,
  `err: null`; the Memo program log carries the identical memo; payer
  post-balance 9,999,995,000 lamports (5,000 lamport fee).
- **Dual-chain witness complete:** the same RFC 6962 root is anchored and
  inclusion-proven on both chains — SOON slot 32129 and Solana devnet
  slot 536722584. Remainder **W6-R2 is CLOSED**. W6-R1 (public-testnet
  settlement + AltDA) remains open as the owner's §8-S3 decision.

## Addendum 3 — leverage pass retry (2026-12-25, devnet-leg completion)

Retried once via the connector helper at the main seat's direction:
`lead_roster_status` and `qua_gates_run` both again returned the host's
Phoenix **CompileError HTML page** instead of JSON — the production host
still compiles from the main checkout, which remains in the
non-compiling in-flight state recorded in Addendum 1 (another
programme's work; not this branch, which changes no Elixir and does not
touch the main checkout). **No leverage receipts could be issued** —
recorded honestly rather than claimed. The four calls (qua_gates_run,
qua_secret_scan, qua_supply_chain_check, lead_roster_status) remain owed
a re-run once the production host compiles again; PR #271's CI runs the
host + Bazel gates independently.

## Addendum 4 — PR #271 fix rounds 1–2 + gate escalation (2026-12-25)

Owner ruling 2026-12-25 08:46 AEDT (card widget-0c299b13): "Fix round on
PR #271 — majors first, then re-judge." Two rounds were run under it.
The PR is **not merged**, no 5/5 is claimed, and W6 is **not ticked**:
the gate is now pinned by the review-ledger defect (five findings
fixed and verified, still counted open with their original texts)
plus eight new findings raised against the fix code itself. An owner
ruling is required; this addendum is the evidence pack.

### Round 1 — head `5f9c092b` (commits `4d5d7914`, `5f9c092b`)

All seven round-1 findings fixed, each with a pinning test:

- **F-1** major (`4d5d7914`): `iso_to_ms` rejects non-ASCII input
  before any byte-offset slicing; test
  `iso_to_ms_multibyte_input_is_none_not_a_panic`.
- **F-2** major (`5f9c092b`): the confirmation poll runs until
  `confirmationStatus == "finalized"` (bounded, 90 polls) and the
  finalized `getTransaction` read is retried up to 10 times; helpers
  `confirmation_finalized` / `confirmation_error` + unit tests.
- **F-3** major (`4d5d7914`): known-answer vectors — the published
  RFC 6962 reference roots and audit paths (Trillian / Certificate
  Transparency test data, the same vectors the Substrate ledger seam
  pins in `packages/ledger/src/merkle.test.ts`), seam-generated roots
  over 32-byte hash leaves, and canonical base58 vectors. Before
  pinning, every value was reproduced by an independent Python
  implementation of RFC 6962 and by the seam itself.
- **F-4** minor (`4d5d7914`, `5f9c092b`): `base58_decode_32`; the
  blockhash and program id decode through it — a malformed RPC
  blockhash is an error receipt, not a panic.
- **F-5** minor (`5f9c092b`): `run()` prints the receipt and returns
  the verdict as its `Ok` value; `main` prints only hard errors —
  exactly one JSON object on stdout on every path, pinned by
  `tests/witness_anchor_cli.rs` subprocess tests.
- **F-6** minor (`4d5d7914`, `5f9c092b`): genesis pins for the known
  endpoints (Solana devnet, estate SOON) compared before any send; a
  mismatch refuses the run.
- **F-7** minor (`4d5d7914`, `5f9c092b`): `anchor_tx_payer` binds the
  fetched transaction's fee payer to the witness; `payer_matches` is
  in the receipt and in the `ok` verdict.

Gates: cargo test 173 lib + 3 bin + 3 CLI green, clippy `-D warnings`
clean, rustfmt clean. CI on `5f9c092b`: Bazel PASS, host PASS. Live
with the fixed binary: SOON anchor slot 33027, sig `1mLzKNw1…`;
devnet anchor slot 536726182, sig `5c3vHdRM…` — both `ok: true`
(genesis + payer matched, finalized, inclusion proof leaf 4/11). A
wrong `--expected-genesis` was refused with one error object, exit 1,
nothing sent.

**Verdict on `5f9c092b`: reviewer 4/5, driver 1/5 — 9 addressed, 12
outstanding.** F-1/F-4/F-6/F-7 marked addressed. **F-2, F-3, F-5
carried verbatim** (original texts, pre-fix line numbers). New
genuine findings raised: F-9, F-11 (a duplicate of F-2), F-15–F-21.

### Round 2 — head `f35bf52c` (commit `f35bf52c`)

- **F-9** minor: `iso_to_ms` numeric fields must be ASCII digits — a
  signed "-1" hour parsed, slipped the range check and overflowed
  the millisecond arithmetic; test `iso_to_ms_rejects_signed_fields`.
- **F-15** minor: pin selection parses scheme/host/port with userinfo
  stripped before the host is read; lookalike-URL tests.
- **F-16 / F-21** minor: no unpinned mode — an endpoint with no
  recorded pin and no `--expected-genesis` is refused before any RPC
  traffic, and `genesis_matches` is part of the receipt's `ok`.
- **F-17** minor: `split_point` is overflow-safe (`k < n - k`); a
  crafted `InclusionProof` with `leaf_count` at `usize::MAX` / 2^63
  returns false instead of panicking or spinning; pinned by test.
- **F-18** minor: the receipt echoes only the RPC origin
  (`rpc_origin` — scheme/host/port), never the caller's full URL.
- **F-19** minor: a refused `requestAirdrop` is surfaced as the run's
  error instead of being discarded.
- **F-20** nit: `--airdrop-lamports` with an unparseable or missing
  value is an error, not a silent 0.

Gates: cargo test 176 lib + 3 bin + 4 CLI green, clippy clean,
rustfmt clean. CI on `f35bf52c`: Bazel PASS, host PASS. Live: SOON
anchor slot 33362, sig `5z8KTbRQ…`; devnet anchor slot 536728994,
sig `2xak5Ayk…` — both `ok: true`; an unpinned endpoint was refused
pre-RPC with one error object, exit 1.

**Verdict on `f35bf52c`: reviewer 3/5, driver 0/5 — 16 addressed, 13
outstanding (4 major, 8 minor, 1 nit).** F-15–F-21 all marked
addressed. **F-2, F-3, F-5, F-9, F-11 remain outstanding with their
original texts and pre-fix line numbers** (see the carried set).

### The carried set — fixed, verified, still counted open

| Finding | Fix commit | Pinning evidence in `f35bf52c` |
| --- | --- | --- |
| F-2 major | `5f9c092b` | Finalized-only poll at `witness_anchor.rs:301–308`; retried fetch `:317–336`; `confirmation_requires_finalized` test; live finalized receipts on both chains. The finding cites `:254`, which is now `let anchor = Anchor::over(&leaves, now_ms)?;` |
| F-3 major | `4d5d7914` | Known-answer tests at `witness.rs:812+` (`merkle_roots_match_rfc6962_reference_vectors`, audit-path and seam vectors, base58 KATs), cross-verified against Python + the seam. The finding cites `witness.rs:552`, now a closing brace, and says no such vectors exist |
| F-5 minor | `5f9c092b` | `main`/`run` restructure; `tests/witness_anchor_cli.rs`. The finding cites `witness_anchor.rs:326`, now `Ok(_) => last_err = "null result".to_string(),` inside the retry loop |
| F-9 minor | `f35bf52c` | Digit-only field guard directly above the line the finding cites (`witness.rs:296`); `iso_to_ms_rejects_signed_fields` test |
| F-11 minor | `5f9c092b` | Duplicate of F-2 (same defect, second entry); fixed by the same change. The finding cites `witness_anchor.rs:242`, now the F-19 airdrop error line |

This is the W5 ledger defect at larger scale: the ledger carries
fixed findings verbatim — original text, original line numbers —
into the next verdict while marking sibling fixes from the same
commits as addressed. The question raised with the W5 escalation
(PR comment 8045885107) remains open.

### New findings on `f35bf52c` — round-3 candidates, assessed

- **F-22** major · security — GENUINE: `rpc()` passes the
  caller-supplied URL to curl as a bare argument (no `--` separator);
  a leading-dash URL is parsed as curl options (argument injection).
- **F-23** major · security — GENUINE: `--expected-genesis` silently
  overrides the built-in pin for a known endpoint
  (`arg.or_else(known)`), defeating F-6 for known hosts. Correct
  precedence: the known pin wins; a conflicting explicit pin is an
  error.
- **F-24** minor · correctness — GENUINE: `verify_node` recursion
  depth is unbounded via a crafted long proof `path` (stack
  overflow). A real RFC 6962 audit path never exceeds 64 entries.
- **F-25** minor · runtime — GENUINE at the margins: the airdrop
  threshold `airdrop_lamports / 2` never fires for a 1-lamport
  request, and the post-airdrop wait is a blind sleep rather than a
  balance poll.
- **F-26** minor · test-quality — GENUINE: the CLI tests share one
  fixed temp keypair filename; parallel tests race create/remove.
- **F-27** nit · correctness — GENUINE: missing-value handling is
  inconsistent across flags (`--expected-genesis`, `--program-id`
  silently default where `--airdrop-lamports` now errors).
- **F-28** minor · security — PARTLY GENUINE: pin selection discards
  the scheme and, for the devnet host, the port. The addressable part
  is strict scheme/port matching for the devnet pin; the core (one
  RPC supplies every verification input) is the inherent single-RPC
  trust already recorded under F-21.
- **F-29** minor · security — GENUINE (hygiene): the CLI test writes
  a known-seed keypair to a predictable shared-temp path with a
  symlink-following `File::create`. Fixed together with F-26.

### State at escalation

PR #271 open at head `f35bf52c`, CI fully green, **not merged**, no
5/5 claimed, W6 not ticked, W7 not pulled. Owner options: (a)
commission round 3 — fix F-22–F-29 and re-judge, accepting the
carried five will likely persist and the ledger question must be
decided with it; (b) score-skip on green CI with F-22–F-29 carried
to W7 by name (the W4/W5 pattern); (c) hold. W6-R1 (private-Anvil
settlement + AltDA, owner's §8-S3 decision) is unchanged.

### Leverage pass — addendum 4 retry (2026-12-25)

Retried once at the fix round's direction: `lead_roster_status` and
`qua_gates_run` via the connector helper both again returned the
production host's Phoenix CompileError HTML page — the host still
compiles from the main checkout, which remains in another
programme's non-compiling in-flight state. **No leverage receipts
could be issued** — recorded honestly rather than claimed.
`qua_secret_scan` and `qua_supply_chain_check` remain owed with the
other two; PR #271's CI runs the host + Bazel gates independently
(both PASS on `f35bf52c`).

## Addendum 5 — PR #271 round 3 + gate escalation II (2026-12-25)

Owner ruling 2026-12-25 09:14 AEDT (HITL card, main chat): "Round 3 —
fix F-22–F-29, re-judge, and raise the ledger defect with its
evidence." Round 3 was run under it. The PR is **not merged**, no 5/5
is claimed, and W6 is **not ticked**: the re-judged verdict again
counts verifiably-fixed findings as outstanding — now 14 of 18,
including the round-3 fixes themselves, two of them re-minted under
new numbers at equal or higher severity — and one genuinely new
major (F-41) was raised. Escalated to the owner; this addendum is
the evidence pack.

### Round 3 — head `19615b10` (commit `19615b10`)

All eight round-2 findings fixed, each with a pinning test:

- **F-22** major (`19615b10`): `curl_args` puts the URL last, behind
  a `--` separator, and `rpc()` refuses any endpoint that is not
  http(s) before curl runs. Tests: `curl_args_put_the_url_behind_double_dash`
  (incl. hostile `-o…`, `--config…`, `-K…` "URLs") and CLI test
  `hostile_dash_url_is_never_a_curl_option` (single error object; no
  output file written).
- **F-23** major (`19615b10`): `resolve_genesis_pin` — a recorded pin
  governs its endpoint; an explicit pin that agrees is redundant, one
  that conflicts is an error. Tests: `known_pin_wins_and_conflict_is_an_error`
  + CLI `conflicting_explicit_pin_on_a_known_endpoint_is_an_error`
  (refused before any RPC traffic).
- **F-24** minor: `verify_inclusion` rejects audit paths longer than
  `MAX_AUDIT_PATH_LEN` (64) before `verify_node` recurses. Test:
  `verify_inclusion_rejects_overlong_audit_path` (100,000-element
  crafted path refused; a genuine proof still verifies).
- **F-25** minor: `airdrop_needed` uses the ceiling half
  (`div_ceil(2)`), so a 1-lamport request fires on an empty account;
  the blind 5 s sleep is now a bounded balance poll (30 × 1 s) that
  errors with the observed balance if the airdrop never lands. Test:
  `airdrop_threshold_rounds_up`.
- **F-26 / F-29** minor: CLI keypair files are unique per test (tag +
  pid + nanosecond stamp) and created with `create_new` (O_EXCL —
  never follows a symlink at a known-seed path).
- **F-27** nit: every value-taking flag (`--rpc-url`, `--keypair`,
  `--program-id`, `--expected-genesis`, `--airdrop-lamports`) errors
  on a missing value. Test: CLI
  `missing_flag_values_are_errors_not_silent_defaults`.
- **F-28** minor (addressable part): the devnet pin now binds the
  canonical endpoint shape only — https on port 443; the same host
  over http or on a side port earns no pin. The single-RPC trust core
  remains the recorded F-21 inherent limitation, unfixed by design.
  Tests extended in `genesis_pins_cover_the_known_endpoints`.

Gates: cargo test **177 lib + bin + 7 CLI green**, clippy
`-D warnings` clean, rustfmt clean on the touched files. CI on
`19615b10`: Bazel PASS, host PASS. Live with the fixed binary: SOON
slot 34036, sig `2aWSswzM…`; devnet slot 536734640, sig `3SmsTSF9…`
— both `ok: true` (genesis + payer matched, finalized, inclusion
proof leaf 4/11, root `b2b33f90…366cab0`).

### The ledger defect, raised with evidence (Part B of the ruling)

PR comment **8048182253** lays out the carried five finding-by-finding
— cited (pre-fix) line, what that line holds now, fix commit, pinning
test — notes the internal inconsistency (sibling fixes from the same
commits marked addressed), and asks the review leg to re-verify
carried findings against the judged head.

### Verdict on `19615b10` — reviewer 3/5, driver 0/5

25 addressed, **18 outstanding (1 blocker, 5 major, 10 minor,
2 nit)**. Of the 18, **14 describe defects that do not exist in the
judged head**, each disproven by a pinning test that passes in CI on
that head:

| Outstanding | Reality in `19615b10` |
| --- | --- |
| F-2, F-3, F-5, F-9, F-11 | The carried five — fixed in rounds 1–2 (`5f9c092b`, `4d5d7914`, `f35bf52c`); carried verbatim a third time, pre-fix texts and line numbers |
| F-24 | Fixed in round 3 (path bound, test above); carried verbatim |
| F-25 | Fixed in round 3 (ceiling threshold + balance poll); carried verbatim |
| F-27 | Fixed in round 3 (missing-value errors); carried verbatim |
| F-30 **blocker** | F-22 re-minted under a new number at higher severity, citing the pre-fix `rpc()` at :48; the fix is in the judged head |
| F-31 major | F-23 re-minted under a new number, citing the pre-fix `or_else` at :185; the fix is in the judged head |
| F-32 major | F-24 duplicated under a new number; same fix |
| F-33 minor | F-28 re-raised; the strict devnet shape is in the judged head |
| F-34 minor | F-26/F-29 re-raised, citing the old shared keypair path at tests :29; unique `create_new` files are in the judged head |
| F-36 nit | F-27 family re-raised; the fix is in the judged head |

The remaining four:

- **F-41 major — GENUINE, new, open.** `rpc_scheme_host_port` ends
  the authority only on `/ ? #`, but curl also treats `\` as an
  authority delimiter for http(s): `https://evil.example\@api.devnet.solana.com`
  parses here as userinfo on the devnet host (earns the pin) while
  curl dials `evil.example`. Assessed genuine on code reading; NOT
  fixed in round 3 — a new major is reported before further work,
  per the standing gate discipline.
- **F-40 / F-43 minor (ai-security, shadow)** — the SOON carrier
  program is permissionless and the memo format unauthenticated.
  This is the deliberate W6 design surface (SOON genesis has no SPL
  Memo; the minimal carrier emits log data and authenticity is bound
  at verification by `payer_matches`, F-7); recorded here for the
  owner's disposition, not silently accepted.
- **F-42 minor (ai-security, shadow)** — a malicious RPC can
  fabricate a receipt. This is the single-RPC trust core already
  recorded as the inherent F-21 limitation, re-raised under a new
  number.

### State at escalation

PR #271 open at head `19615b10`, CI fully green, **not merged**, no
5/5 claimed, W6 not ticked, W7 not pulled. Owner options: (a) rule
on the ledger defect itself (the question first raised in the W5
escalation, comment 8045885107, now with three rounds of evidence);
(b) commission round 4 scoped to F-41 alone, accepting the carried
fourteen will likely persist; (c) score-skip on green CI with F-41
carried to W7 by name (the W4/W5 pattern) — noting F-41 is a genuine
major, unlike the carried set; (d) hold. W6-R1 (private-Anvil
settlement + AltDA, owner's §8-S3 decision) is unchanged.

### Leverage pass — addendum 5 retry (2026-12-25)

Retried once at this round's direction: `lead_roster_status` and
`qua_gates_run` via the connector helper both again returned the
production host's Phoenix CompileError HTML page — the host still
compiles from the main checkout, which remains in another
programme's non-compiling in-flight state. **No leverage receipts
could be issued** — recorded honestly rather than claimed. All four
calls (with `qua_secret_scan` and `qua_supply_chain_check`) remain
owed; PR #271's CI runs the host + Bazel gates independently (both
PASS on `19615b10`).

## Addendum 6 — F-41 fixed (round 4, scoped to F-41 alone) (2026-12-25)

- **F-41 major — FIXED** in `4c53f808` ("fix(trading): witness round 4
  — PR #271 F-41 (backslash authority)"), the only code change in this
  round. `rpc_scheme_host_port` (witness.rs) now rejects any RPC URL
  whose authority contains a backslash: curl treats `\` as an
  authority delimiter for http(s), so
  `https://evil.example\@api.devnet.solana.com` previously earned the
  devnet genesis pin here while curl dialed `evil.example`. A
  backslash in the authority now parses to `None` — no pin, and
  `rpc_origin` reports it unparseable — whatever its position. A
  backslash in the path (after the authority) is not an authority
  smuggle and does not change an endpoint's pin.
- **Pinning tests:** unit test `genesis_pins_reject_backslash_authorities`
  (backslash variants: `\@`, doubled `\\`, backslash in the userinfo
  position, backslash after a genuine host hiding a second authority,
  the SOON endpoint shape, plus the path-backslash non-smuggle case)
  and CLI test `backslash_authority_url_is_refused_before_any_rpc`
  (the smuggled URL, with no explicit pin, is refused with the no-pin
  error raised by `resolve_genesis_pin` before any RPC/curl call).
- **Gates on `4c53f808`:** cargo test 178 lib + 3 + 3 bin + 8 CLI
  green (0 failed); clippy `--all-targets -D warnings` clean; both
  touched files rustfmt-clean. CI on the head: **Bazel PASS, host
  PASS**. No live re-anchor was run for this fix — it changes no RPC
  behaviour for legitimate endpoints.
- **Leverage pass — addendum 6 retry (2026-12-25):** retried once at
  this round's direction: `qua_gates_run` and `lead_roster_status`
  via the connector helper both again returned the production host's
  Phoenix CompileError HTML page — the host still compiles from the
  main checkout, which remains in another programme's non-compiling
  in-flight state. **No leverage receipts could be issued** — recorded
  honestly rather than claimed; the calls remain owed. PR #271's CI
  ran the host + Bazel gates independently (both PASS on `4c53f808`).

## Addendum 7 — PR #271 MERGED under owner ruling: review ledger ruled broken (2026-12-25)

- **Owner ruling (2026-12-25 09:41 AEDT), quoted:** the review ledger
  is ruled BROKEN. Once the F-41 fix was pushed and CI was green on
  the new head, the merge was to be executed: squash-merge PR #271 to
  main. No 5/5 is claimed — the merge rests on green CI + the owner's
  ruling + the evidence comment 8048182253, which stands as the
  closure record for the phantom carried findings (F-2/F-3/F-5/F-9/
  F-11 and their re-mints F-30…F-36). No further re-judge was
  requested.
- **Merge executed:** PR #271 squash-merged to main, merge commit
  `27b57e8e96b1d9db32a31dcc82cf4354b74c9202`, merged
  2026-12-24T22:43:43Z. Final head at merge: `4c53f808` (the F-41 fix,
  Addendum 6). CI on that head: **Bazel PASS, host PASS**; cargo test
  178 lib + 3 + 3 bin + 8 CLI green; clippy clean; rustfmt clean on
  touched files.
- **No 5/5 claimed — ledger ruled broken by owner.** The last posted
  verdicts (reviewer 3/5, driver 0/5 on `19615b10`) stand in the
  record as products of the broken ledger: 14 of their 18 outstanding
  findings were verifiably fixed in the judged head (evidence comment
  8048182253). W6 is ticked complete on this basis — green CI + owner
  ruling — and W7 (hardening & evaluation) is pulled as the running
  wave, carrying by name: the PR #258 minors remainder
  W7-HARDENING-PR258-MINORS, the PR #246/#247 hardening remainders,
  and W6-R1 (private-Anvil settlement + AltDA — the owner's §8-S3
  decision, unchanged).

## Addendum 8 — Carried remainders worked: F-40 / F-42 / F-43 dispositioned in code; W6-R1 measured, owner gate named (2026-12-31)

Owner ruling 2026-12-31 13:14 AEDT (board card run, Card 38):
"Continue — work the carried remainders" — W6-R1 §8-S3, F-40, F-42,
F-43. Key provisioning was expressly excluded (owner's Pyth decision,
Trading Revival programme). Paper-only law unchanged throughout: no
live path armed, no funds moved, no anchor run performed by this work.

- **F-40 / F-43 — DISPOSITIONED (deliberate design, mitigation
  regression-locked).** Verified against live code first: the
  verification composition in `witness_anchor` required
  `payer_matches` (via the library's `anchor_tx_payer`, F-7) before a
  receipt could report `ok`, but the composition was inline in the
  network-driving function and untested as a composition. This PR
  moves the verdict rule into the library as
  `trading_core::witness::AnchorChecks` (the F-43 library-level
  surface), has the binary consume it, and adds the regression test
  `anchor_checks_require_every_check`: the all-pass case passes and
  each single failed check — payer included — fails the verdict. The
  witness module doc now records the design disposition where the
  code lives: the carrier is permissionless by design (SOON genesis
  has no SPL Memo; the carrier emits log data), and authenticity is
  bound at verification by payer + genesis pin + finalized
  confirmation + locally computed root.
- **F-42 — DISPOSITIONED (inherent limitation, accepted by design,
  recorded in code).** The re-mint of F-21. The single-RPC trust core
  is unchanged and unmitigated beyond the recorded mitigations
  (genesis pin, payer binding, finalized-only confirmation); the
  witness module doc now states the limitation and its mitigations
  at the verification surface itself, instead of only in receipts.
  Cross-endpoint corroboration is a new trust model, not a fix, and
  is not claimed.
- **W6-R1 (§8-S3) — MEASURED 2026-12-31; owner decision gate stands,
  switch named.** Live verification on Texas: the soon-testnet stack
  is unchanged — L1 is the private Anvil (foundry image, up 3 days
  healthy), the SOON node (up 43h) and nginx RPC are the only other
  services; the repo README still records "Batcher, proposer: Not
  run: SOON does not publish their images. Nothing is posted to L1
  and nothing is proven", and there is no DA leg. The factual basis
  of the remainder is exactly as recorded at W6. The §8-S3 decision
  is the owner's, with three named options: (a) CLOSE W6-R1 —
  accept private-Anvil settlement as the examination's final
  posture (the dual-chain witness purpose was proven complete
  without L1 settlement: SOON slot 32129 + devnet slot 536722584,
  same root, inclusion-proven both sides); (b) COMMISSION public
  Ethereum-testnet settlement + AltDA (EigenDA test or Avail) as
  new scope — it requires batcher/proposer components the deployed
  stack does not include and SOON does not publish as images, so it
  is a build programme, not a configuration change; (c) RETIRE the
  SOON lane item outright. No part of (b) was built under this
  ruling: the measure-and-decide gate is a decision gate, and
  building past it would exceed the commission.
- **Leverage pass — attempted, host down.** `lead_roster_status` and
  `qua_gates_run` via the custom.cosmo helper both failed with
  "estate SSH transport failed" (production Cosmo host down mid-flip
  at the time of this work). No receipts issuable; no gate pass
  claimed on the host's behalf. The crate's own gates stand in their
  place (cargo test / clippy / rustfmt, recorded on the PR).
