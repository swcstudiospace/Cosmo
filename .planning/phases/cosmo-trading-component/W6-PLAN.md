# W6 Plan — SOON witness lane (Cosmo Trading Component)

**Wave:** W6 (build plan §8 S1–S2, §9 row W6)
**Branch:** `feat/trading-w6-soon-witness` off main `a0c47fbe` (W5 landed, PR #258)
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; devnet/testnet only; no live trading, no real funds, no mainnet, no token. Chain witnesses, never holds: hashes + attestations only on-chain. Realm OFF by owner ruling.
**Swarm:** correlation `muse-cosmo-trading-component-20261224`, task CT-w6 → IN_PROGRESS at open.

## S1 census (verified 2026-12-25, before building anything)

A private SOON testnet already runs on Texas at `~/src/repos/soon-testnet`
(docker compose project `soon-testnet`, up ~3h at census, restart-unless-stopped):

- `node`: SOON node v0.7.4 image (reports 0.7.2) under QEMU (Texas CPU lacks AVX2),
  sequencer + faucet enabled, full RPC API. Producing blocks (~2s cadence).
- `rpc`: nginx loopback door — SVM JSON-RPC at `http://127.0.0.1:8899`, ws `:8900`.
  Census: `getHealth` ok, slot 31276 and advancing, genesis hash
  `7n1t7w5w44YAJTWFqrGZmnw3mt4hFYYsEN4pXe5ncxPt`, solana-core 2.0.14.
- `l1`: private Anvil (chain-id 31337) as the L1 stand-in.

**Honest divergences from build plan §8-S1, recorded not papered over:**
settlement is a *private local Anvil*, not a public Ethereum testnet; there is
*no AltDA* (no EigenDA/Avail) and *no batcher/proposer* — SOON does not publish
those images, so nothing is posted to L1 and there are no fraud proofs. The
repo's own README states this. S1 acceptance ("a running SOON chain we operate
ourselves, with a runbook") is met by the existing deployment + the runbook
section in W6-RECEIPT.md; the public-testnet settlement / DA leg is a named
remainder for the §8-S3 decision gate, not silently claimed.

## S2 — Witness port (the build)

New Rust module `trading_core::witness` (Cosmo design law: bulk logic in Rust):

1. **Merkle seam, byte-compatible with Substrate `packages/ledger`:** RFC 6962
   tree hash (leaf `SHA256(0x00‖leaf)`, node `SHA256(0x01‖left‖right)`, split at
   largest power of two below n) over paper-ledger entry hashes + lesson
   attestation hashes; inclusion proofs (audit path) generated and verified
   against the root in-crate.
2. **Anchor memo, same wire format as the incumbent seam:**
   `substrate:v1:<hour-iso>:<root_hex>:<count>` carried by an SPL Memo program
   instruction (`MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr`) in a legacy
   transaction signed with ed25519 (throwaway devnet/testnet keypair only,
   loaded from a file path at runtime; never in repo, logs, or chat).
3. **One adapter interface, two endpoints:** `ChainWitnessAdapter` over any
   SVM JSON-RPC endpoint — Solana devnet (`https://api.devnet.solana.com`)
   and the SOON chain (`http://127.0.0.1:8899`). The library stays
   network-free (crate law); a `witness_anchor` binary follows the
   `build_sample` pattern and shells to `curl` for RPC (blockhash, send,
   confirm, fetch transaction, verify memo + inclusion proof).
4. **Dual-anchor run (acceptance evidence):** build a witness batch from a
   deterministic paper-ledger sample, anchor the same root+memo to BOTH
   chains, fetch both transactions back, verify memo equality and a Merkle
   inclusion proof for a sample leaf against the anchored root on both.

## Acceptance

- SOON devnet chain live on Texas (census + live slot evidence in receipt).
- Anchor + inclusion proof verified on BOTH chains (tx signatures + slots in
  W6-RECEIPT.md).
- cargo test + clippy + rustfmt green on trading_core; mix test green.
- Leverage pass: qua_gates_run, qua_secret_scan, qua_supply_chain_check,
  lead_roster_status via custom.cosmo helper; receipts in W6-RECEIPT.md.
- PR to main under estate gate law: genuine 5/5 + green CI, or escalate with
  evidence — score-skip is the owner's ruling only, never self-approved.
