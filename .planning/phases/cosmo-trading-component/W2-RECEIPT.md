# W2 Receipt — Backtest & Paper Broker (Cosmo Trading Component)

**Wave:** W2 — Backtest & paper broker (build plan §4 modules 3, 4, 6; §9-W2)
**Branch:** `feat/trading-w2-backtest-paper-broker` (from W1 merge `763974b5`)
**Date:** 2026-12-24 (Australia/Sydney)
**Mode:** paper only; no wallet keys; no exchange credentials; Rust only.
**Coordinator:** continuation coordinator (the original coordinator's turn ended at the W1 gate escalation; the owner's score-skip ruling for W1 was executed by the main seat).

## Realm binding

Fresh muse-ssh PASS re-proven for this seat before coding (checked 2026-12-24T12:52:04Z, verdict `pass`, receipt `evidence/Cosmo-binding-receipt-2026-12-24-provision.json`). The first provisioning attempt failed at the hold stage (60s timeout starting the designated session); the session was then found live, and the re-run passed hold + probe cleanly. No coding happened before the PASS.

## What landed

All in the Rust crate `cosmo_host/native/trading_core/`:

- **`money`** — exact fixed-point `Decimal` (18 fractional digits, `i128` storage, checked operations). Multiplication/division run through a 256-bit intermediate (`mul_div`), because scaled-integer products overflow `i128` long before the result does — the first test run caught exactly that (a 10.005 price × 1,000 quantity is a 10^40 intermediate for a 10^22 result). No floats anywhere in the money path.
- **`ledger`** — the paper PnL ledger: append-only, sequence-numbered, double-entry-style. Every transaction's postings must sum to exactly zero or the transaction is rejected atomically. Accounts: Cash, Inventory, FeeExpense, RealizedPnl (the balancing equity account).
- **`broker`** — the paper broker. Order intent → simulated fill priced from the execution tick, moved adversely by the slippage model, charged the fee model. Buys cannot exceed paper cash; sells cannot exceed the held position (no shorting in the paper MVP). Fills post balanced ledger transactions **before** broker state mutates, so a ledger rejection can never leave a half-applied fill. Positions track average cost; `report()` marks to market. The broker enforces arithmetic reality only — risk limits are W3's governor, and this module says so in its docs.
- **`backtest`** — the deterministic event-driven engine. SMA-crossover strategy spec; **no lookahead** (a signal at tick *i* executes at tick *i + latency*, latency ≥ 1, priced from the later tick); orders that never get an execution tick expire and are recorded; every result carries the W1 input-archive SHA-256 and a run hash over spec + outcomes + fills + final report + equity curve.
- **`src/bin/backtest_demo.rs`** — the worked-example runner (mirrors W1's `build_sample`): runs a backtest twice over a supplied archive and prints both run hashes.

## Acceptance evidence (plan §9-W2)

**Reproducibility — same inputs ⇒ identical run hash, twice:**
- Test `backtest::tests::reproducibility_same_inputs_same_hash_twice` — two runs byte-identical, and a third run over the *reversed* input order produces the same hash (the engine canonicalises).
- Live worked example over the **real W1 sample archive** (`/tmp/w1sample/out-r3-a/archive.jsonl`, 3,076 events): `backtest_demo` reports input hash `4b9ec16c…8146` — exactly the W1 receipt's archive SHA-256 — and run hash `779341a7314c61410090e834c64de48336a156ab4ebcdf4298c397d50175366c` on both runs, `reproducible: true`. The sample holds only 2 PLUME price ticks (DIA + CMC; Pyth was 401 in W1), so the demo run trades 0 times — stated plainly: the trade path is proven on the synthetic PLUME path below, the real-archive run proves ingestion + hashing end-to-end.

**Worked example (PLUME, end-to-end):** test `worked_example_plume_end_to_end` — a 9-tick PLUME path produces one buy (signal ts 103 @ 12, executed next tick ts 104 @ 14 — no lookahead, asserted for every fill) and one sell (executed @ 16), gross realised PnL 200, total fees 3, final position flat, ledger trial balance zero.

**Suites (Texas, this worktree):**
- `cargo test` (trading_core): **78 lib + 3 bin** (recomputed by enumerating `#[test]` in this diff, F-11: 44 W1 lib + 2 archive F-6 lib tests + 32 new W2 lib tests across money/ledger/broker/backtest/archive-F-6 path: money 6 + ledger 4 + broker 12 + backtest 10 = 32; plus 3 W1 bin tests = 81 total). Earlier counts in this receipt (66/67 lib) were wrong and are superseded by this enumeration.
- `cargo clippy --all-targets -- -D warnings`: clean.
- New files are `rustfmt`-clean (the W1 files predate a fmt pass; untouched).
- `mix test` (full host suite): **exit 0 — 616 passed**.

**Leverage pass (via `custom.cosmo` helper, production host):**
- `qua_gates_run`: **ok: true** (production main tree: mix_test exit 0 — 604 passed; cargo_test exit 0).
- `qua_secret_scan`: **ok: true**, zero findings.
- `qua_supply_chain_check`: **verdict: ok**, no unpinned dependencies.
- `lead_roster_status`: five supervised connections alive (core, ultrathink, substrate, swarm, realm); continuum ledger at 1,599 receipts at call time.

## Defects found and fixed at root during this wave

1. **Decimal overflow** — `i128` scaled multiplication overflowed on ordinary price×quantity products. Fixed with exact 256-bit intermediate arithmetic in `money::mul_div`; regression coverage in `money::tests` and every broker test.
2. **Ledger imbalance on sells** — the first sell posting set summed to the fee, not zero (realised PnL must be gross of the sell fee, with the fee expensed separately). Fixed in the posting algebra and documented in `Fill::realized_pnl`: net PnL = `realized_pnl − total_fees`.

## Honest limits

- The strategy is one SMA crossover with a fixed order size — a vehicle for proving the engine, not a trading strategy. Walk-forward splits and the feature/signal lab (plan §4 module 2) are not in this wave.
- No risk governance yet: position caps, loss halts and kill switches are W3, and W3 gates W4 by the sequencing law. Until W3 lands, nothing outside a backtest may call this broker.
- The PnL ledger is in-crate and in-memory; Databend receipt persistence is W5's integration surface.

## Gate rounds on PR #247

- Round 1 (bot fix 8855fe13): post-ledger values precomputed in the
  broker so an arithmetic overflow can never leave a half-applied
  fill; verified locally by the coordinator (tests green).
- Round 2 (bot fix a80ebff6): backtest report-path simplification.
  That commit introduced a checked_add(..).unwrap_or(usize::MAX)
  the hosted clippy (rust 1.100, -D warnings) rejects as manual
  saturating arithmetic; coordinator fix 968f985b uses
  saturating_add. Host CI then passed; the review verdict on
  968f985b was reviewer 5/5 with driver score 3.5/5 from three
  ai-security shadow minors (F-1/F-2/F-3), all addressed at root:
  - F-1: ExecutionPermit capability token — only the backtest
    engine can mint one (crate-internal), so nothing outside a
    backtest can execute against the paper book until W3's governor
    issues its own permits.
  - F-2: documented rounding policy + ceiling variants — fees use
    mul_bps_ceil, cost-basis removal uses proportional_ceil;
    costs round against the strategy, never in its favour.
  - F-3: backtest_demo refuses archives over 64 MiB / 1,000,000
    events before replay; run_backtest now clones the event set
    once (one ordered copy serves the input hash and the ticks).
- After the fixes: cargo 78 lib + 3 bin (see F-11 recount above); sample-archive run
  unchanged — input 4b9ec16c...8146, run hash 779341a7..., reproducible.

## Gate disposition — owner-ruled score-skip merge (2026-12-25)

PR #247 merged at **aaa315729f9965fb19b6b89e93ee922dca79dd4f** (2026-12-24T14:33:03Z)
under the owner's score-skip ruling (Ove, main chat, 2026-12-25 01:32 AEDT via HITL
card; ruling comment 8036340395 on the PR). At the merged head c84a7020: Bazel SUCCESS,
host SUCCESS; reviewer self-assessed 5/5; driver 3.5/5 from three ai-security shadow
minors (0 blocker, 0 major). **No 5/5 is claimed for W2** — same shape as the W1 ruling
for PR #246. Carries under the ruling:
- **F-1 → W3** (full disposition): risk governor + ExecutionPermit issuance. W3 owns the
  governor by the sequencing law and gates W4.
- **F-2 residual → W7** hardening register (alongside W7-HARDENING-F26-F36).
- **F-5 → W7** hardening register (demo working-set bounds family F-3/F-4/F-5).
Evidence: the programme's w2-gate-escalation.md and w2-gate-progress.md.
