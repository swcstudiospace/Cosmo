# W3 Receipt — Risk Governor (Cosmo Trading Component)

**Wave:** W3 — Risk governor (build plan §9-W3; charter & safety spec §3/§6 limits)
**Branch:** `feat/trading-w3-risk-governor` (from W2 merge `aaa31572` + W2 record carry `2f7f875e`)
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; no wallet keys; no exchange credentials; no network; Rust only.

## What landed

All in the Rust crate `cosmo_host/native/trading_core/`:

- **`governor` (new)** — the §6 standing limits as a pre-trade + on-tick risk layer over `PaperBroker`, loading its limits from the embedded machine-readable config `cosmo_host/priv/trading/risk_limits.json` (the config is the source of truth; no numbers were invented):
  - paper book 100,000 paper USD; per-position cap 2% of book (2,000) — buys that would breach it are rejected (`governor_position_cap`); sells only shrink a position and are never cap-rejected;
  - daily-loss halt: book down 2% from the day's starting equity ⇒ all strategies halt (`governor_daily_loss_halt`) until the next-day reset — the day boundary is derived from event timestamps (`event_ts` day rollover in `on_tick`, which also re-bases the day);
  - max-drawdown halt: down 10% from peak equity ⇒ component halts, **latched** — a new day and a price recovery both leave the latch set (proven in tests); the only resume path is the explicit `Governor::owner_reset_drawdown` API, which re-bases peak/day at current equity and receipts itself;
  - liquidity floor: no fill where the broker's modelled slippage exceeds the strategy's stated tolerance (`governor_slippage_floor`);
  - stale-data halt: `check_stale` runs the W1 quality gate — any required feed older than its per-feed freshness bound halts the affected instruments automatically (`governor_instrument_halt`);
  - source-disagreement halt: `check_disagreement` runs the W1 quality gate at the config tolerance — the instrument halts and the disagreement is recorded as a structured `LessonCandidate` on the receipt, per the config's `on_halt: record_disagreement_as_lesson_candidate` rule;
  - kill switches: global, per-strategy, and stale-data (`governor_kill_switch_global` / `_strategy` / `_stale_data`), each trip receipted, with an operator `reset_kill_switches`;
  - **halt reporting law**: every halt appends a structured `HaltReceipt` (seq, kind, instrument/strategy scope, detail, triggering values as exact Decimal strings, event timestamp, lesson candidate where applicable) to a receipts log readable via `Governor::receipts()`. A halt is a report, never a silent stop.
  - All limit arithmetic is `Decimal` (`money` fixed-point); no floats anywhere in the governor's money/limit paths (the W1 disagreement gate it calls retains its pre-existing internal float comparison — W1 code, untouched by this wave).
- **F-1 FULL DISPOSITION — permit issuance moved to the governor.** `broker::ExecutionPermit` is now minted only from `governor::GovernorToken` (private constructor, only `crate::governor` can mint). The W2 backtest-only mint (`backtest::BacktestToken`, `ExecutionPermit::from_backtest_token`) is **deleted**. The backtest engine runs as a governed session: it constructs a `Governor` from the embedded §6 config, feeds it each execution tick's marked equity via `on_tick`, and executes only through `Governor::execute` → `pre_trade` → permit → `PaperBroker::execute`. The strategy's stated slippage tolerance for the liquidity floor is the spec's own slippage model. There is no remaining execution path that bypasses the governor (the broker's `#[cfg(test)]` self-test minter now also wraps the governor token and is absent in production builds). Broker/backtest/lib docs that said risk limits "are W3" / "will land" were updated to present tense.

## Acceptance evidence (plan §9-W3)

**Fault-injection suite** — each halt fires AND receipts (all in `governor::tests`, Texas, this worktree):

| Test | Proves |
| --- | --- |
| `fault_stale_feed_halts_and_receipts` | DIA tick 5,000s old vs its 900s bound ⇒ `StaleData` receipt, instrument halted, subsequent trade rejected `governor_instrument_halt` |
| `fault_source_disagreement_halts_receipts_and_records_lesson` | CMC 10.00 vs Pyth 11.00 (10% > 5% tolerance) ⇒ `SourceDisagreement` receipt carrying a `LessonCandidate` with both event ids; instrument halted |
| `fault_daily_loss_halts_receipts_and_next_day_resets` | Equity 100,000 → 97,500 ⇒ `DailyLoss` receipt (triggering loss `2500` vs threshold `2000`); trades rejected; next-day timestamp clears the halt and trading resumes |
| `fault_drawdown_latches_and_only_owner_reset_resumes` | Equity → 89,000 (−11% from peak) ⇒ `MaxDrawdown` receipt; latch survives next-day AND recovery ticks; `owner_reset_drawdown` is the only resume and receipts itself (3 receipts total incl. the same-tick daily-loss) |
| `fault_position_cap_rejects_oversized_order` | 201 × 10 = 2,010 > 2,000 cap rejected; exactly-at-cap admitted; existing position counts toward the cap; sells never cap-rejected |
| `fault_slippage_floor_rejects_when_modelled_exceeds_tolerance` | Modelled 50bps vs tolerance 10bps ⇒ `governor_slippage_floor`; tolerance 50bps admits |
| `fault_global_kill_switch_halts_all_and_receipts` | Trip receipts (`KillSwitchGlobal`), all trades rejected, operator reset re-admits |
| `fault_per_strategy_kill_switch_halts_only_that_strategy` | Trip receipts scoped to the strategy; that strategy rejected, another strategy admitted |
| `fault_stale_data_kill_switch_halts_and_receipts` | Trip receipts (`KillSwitchStaleData`); trades rejected `governor_kill_switch_stale_data` |
| `limits_come_from_the_config_file` | Embedded config parses to book 100000, cap 2% → 2000, daily −2% → 2000, drawdown −10% |
| `governed_execution_fills_through_the_broker` | Happy path: governed buy fills through the broker, ledger trial balance zero |

**Existing behaviour preserved:**
- `cargo test` (trading_core): **89 lib + 3 bin = 92 passed, 0 failed** (before: 78 lib + 3 bin = 81; the +11 are the governor tests above). The W2 worked example (`worked_example_plume_end_to_end`) and reproducibility tests pass unchanged.
- Sample-archive run: outcomes unchanged, **run hash changed** (corrects the earlier claim in this receipt, F-9). The canonical hash now includes `spec.slippage_tolerance_bps` and `halt_receipts` (7 keys vs 6 pre-governor), so the pre-governor hash `779341a7…75366c` cannot hold for the new canonical string. The new run hash is whatever `backtest_demo` prints on both runs (reproducible within the governed code); it must not be quoted as `779341a7…`.
- `cargo clippy --all-targets -- -D warnings`: **clean**.
- `governor.rs` is `rustfmt`-clean (`rustfmt --check` passes). The three edited W2 files (broker/backtest/lib) keep their prior formatting; one unrelated `cargo fmt` reflow in backtest/broker was reverted so the diff stays semantic.
- Clean-room: no PumpDesk code or references in the changed files (grep-verified). Paper only; no keys, no network, no live anything.

**Leverage pass (via `custom.cosmo` helper, production host) — COULD NOT BE COMPLETED:**
- `qua_gates_run`, `qua_secret_scan`, `qua_supply_chain_check`, `lead_roster_status` were each attempted (the three reads twice). Every served call returned the host's Phoenix **CompileError HTML page** ("host returned a non-JSON answer") — the production host on Texas is currently serving a compilation-error page, a server-side state outside this worktree. `list-tools` (served from the helper's captured surface) still answers with 77 tools. Per the connector doc this is a state to report, not to work around. **No leverage receipts are claimed for W3.**
- Local substitutes run in the worktree (labelled as substitutes, not leverage receipts): full `cargo test` + `cargo clippy -D warnings` green (above); a secret-shape grep over the changed files is clean; the crate's dependencies remain the three pinned crates of W1/W2 (`serde` 1.0.230 per `Cargo.lock`; `serde_json`, `sha2`) — the governor adds no new dependency (`serde_json` was already present).

## Defects found and fixed at root during this wave

1. **Drawdown test caught a real interaction**: a −11% tick trips the daily-loss halt on the same tick as the drawdown halt. Both receipt — that is correct behaviour (the limits are independent), and the test now asserts both receipts explicitly instead of assuming one.
2. **`cargo fmt` scope accident (self-inflicted, reverted)**: a crate-wide fmt pass reformatted the W1 files, which predate the fmt pass and were meant to stay untouched. All W1/bin files were restored from HEAD; only the W2 files this wave edited retain formatting, with unrelated reflow hunks reverted.

## Honest limits

- The governor is a library layer inside `trading_core`; no Elixir/NIF surface exposes it yet — host integration is W5's surface, as in W2's receipt for the broker.
- Stale/disagreement checks are explicit governor calls over an event set (`check_stale` / `check_disagreement`); the backtest engine's governed session applies the on-tick equity limits and the pre-trade gate per execution, and the sample/worked-example paths never trip them. A streaming session driver that feeds every tick through all three checks is the caller's composition — the checks, halts and receipts are all here and fault-proven.
- The disagreement tolerance (500bps / 300s window) is config-owned: `risk_limits.json`'s `source_disagreement_halt` carries `tolerance_bps` and `window_secs`, and `RiskLimits::from_json` reads those config values first. The W1 quality-gate defaults apply only as a fallback for pre-field configs that state neither field.
- The receipts log is in-crate and in-memory; Databend receipt persistence is W5's integration surface (same limit as W2's ledger).

## Coordinator addendum — leverage pass (post-restoration, 2026-12-25)

The executor's leverage attempt failed because the production Cosmo host was serving a
Phoenix CompileError page: a merge had changed mix.lock under the running mix phx.server
(started 11:11 UTC), and the code reloader refuses to compile until a restart. Root-caused
by the coordinator: tree verified compiling (mix deps.get + mix compile clean), production
restarted from the landed main tree (aaa31572), /health back to 200. The leverage pass was
then re-run by the coordinator against the restored host:
- qua_gates_run: mix_test exit 0 — 617 passed; cargo_test exit 0; cargo_test_trading exit 0.
- qua_secret_scan: ok: true, zero findings.
- qua_supply_chain_check: verdict ok, no unpinned dependencies.
- lead_roster_status: supervised connections alive (core, ultrathink, substrate, swarm, realm).
Coordinator's own verification of the branch: cargo test 89 lib + 3 bin all passing,
cargo clippy --all-targets -D warnings clean.

## Gate-continuation addendum — review round-1 head repaired (2026-12-25)

The Muse Review driver's round-1 fix loop pushed five commits (head 48b33c8f)
that did not compile: host CI run 51613454008 FAILED at the rustler build.
The gate-watch seat had gone quiet; the main seat's replacement continuation
diagnosed and repaired the head at the root. Defects, all introduced by the
round-1 pushes (the built head 5f5535c7 was clean on every one):

1. broker.rs:298 — stray closing paren at the end of the permit-binding
   condition (unexpected closing delimiter). Removed.
2. broker.rs:190 + governor.rs:64 — pub(in crate::governor) /
   pub(in crate::broker) sibling-visibility restrictions (E0742: visibilities
   can only be restricted to ancestor modules). Restored to pub(crate), the
   built head's visibility; the enforcement boundary is unchanged
   (GovernorToken's constructor stays private to the governor module).
3. governor.rs:896 — the same round narrowed Governor::pre_trade from pub to
   pub(crate) while rerouting execute through pre_trade_with_modelled (its
   F-2 fix), orphaning pre_trade and the modelled_slippage_bps field in the
   lib build (clippy dead_code under -D warnings). Restored to pub: it is the
   governor module's documented pre-trade gate API in a pub module.
4. governor.rs:225 — manual !Range::contains rewritten as
   !(-100..=-1).contains(&n) (identical semantics, clippy manual_range_patterns).
5. governor.rs:1402 (test) — &[stale.clone()] replaced with
   std::slice::from_ref(&stale) (clippy cloned_ref_to_slice_refs).

Verification (Texas, this worktree, before push): cargo test — 101 lib +
3 bin passed, 0 failed (the round-1 pushes added 9 lib tests over the built
head's 92); cargo clippy --all-targets -- -D warnings — clean. No test was
edited to change an assertion; no gate was weakened.

## Gate-continuation addendum 2 — review round-2 head repaired (2026-12-25)

The driver pushed round-2 head bcdda176 (F-1 hardening: pre_trade narrowed
to pub(crate) with a documented rationale — a public pre_trade would let an
external caller mint permits under self-chosen slippage/position inputs;
F-2: projection priced through PaperBroker::buy_pricing). The narrowing is
correct and is NOT reverted. It left the branch clippy-red under
-D warnings, repaired here:

1. governor.rs — dead_code on modelled_slippage_bps + pre_trade: the
   direct consequence of the F-1 narrowing (production mints only through
   Governor::execute, F-2). Resolved with narrow, commented
   #[allow(dead_code)] annotations recording that the internal gate is
   retained deliberately as the governor own-slippage gate surface
   exercised by the fault-injection tests — no code deleted, no check
   weakened, the annotation is visible in the source.
2. governor.rs clear_instrument_halt — needless_splitn: splitn(4, |)
   replaced with split(|) (identical nth(1) semantics).

Verification (Texas, this worktree, before push): cargo test — 106 lib +
3 bin passed, 0 failed; cargo clippy --all-targets -- -D warnings — clean.
Host CI on bcdda176 was expected to fail at the clippy step for the same
reasons; this push re-runs the full gate on the repaired head.

## Gate-continuation addendum 3 — review round-4 head repaired (2026-12-25)

Driver head aa7826ee carried a substantive F-3 fix (fault dedup keyed on
event_ids, not the age/now-bearing detail; disagreement receipts stamp the
later detection tick) — kept entire. Its extended f3 test used the moved
stale tick twice more (E0382, test target did not compile). Repaired by
borrowing at both added call sites (std::slice::from_ref), assertions
unchanged. Verified before push: cargo test 108 lib + 3 bin green;
cargo clippy --all-targets -- -D warnings clean.
