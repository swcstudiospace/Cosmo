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
