# Trading

The trading component is an examination, not a business: a paper-first
market laboratory inside Cosmo, built to learn whether governed,
evidence-carrying strategies earn their lessons. **No live trading path is
enabled.** The host wires `paper_only` as the default live-gate policy;
real funds have never run through it.

## Shape

The core is the Rust crate `cosmo_host/native/trading_core`, with binaries:

- `paper_session` — one governed paper session against live feeds;
- `backtest_demo` and `build_sample` — the backtest machinery and its
  sample corpus;
- `iceberg_replay` — replay of archived events from the Iceberg tier (see
  [The dataplane](dataplane.md));
- `witness_anchor` — the witness anchoring for session evidence.

On the host side, `CosmoHost.Trading` carries market events and the Reports
surfaces that render a session's record.

## Governance

Execution is governor-only: nothing trades without an `ExecutionPermit`
issued by the governor, and the governor enforces the session's limits —
position sizing, a daily-loss halt, and a latched drawdown halt that ends
the session's trading until an owner resets it. The shipped session
configuration opens a 100,000 paper-USD book. Halts are receipts, not
log lines: a halted session's record names the halt and its cause.

Feeds are treated as witnesses, not oracles. The paper session records each
feed's presence or absence honestly — a feed that answers is a source; a
feed that refuses (an unauthenticated 401, a rate-limit 429 exhausted after
backoff) is recorded as absent, and the session proceeds on what it has or
does not proceed. Ticks are never fabricated to fill a gap.

## Lessons and evidence

What the component is *for* is the lesson record. A session's outcomes are
captured as lessons whose evidence origin is explicit — a lesson earned in
a live paper run carries `EvidenceOrigin::PaperRun` and the full session
evidence (trial balance, witness root, governor record) behind it. A window
with no lessons is reported as exactly that, with the cause named; it is
never quietly extended or re-described as a success.

Bounded paper runs are commissioned as programmes with their own charters
(window, instrument, pass bar) recorded before the first session runs; the
pass bar is evidence completeness, not profit.
