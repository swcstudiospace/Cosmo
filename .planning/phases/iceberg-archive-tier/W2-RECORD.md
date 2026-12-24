# Iceberg Archive Tier — W2 Record (Phase 1 Trading Adoption)

**Programme:** Iceberg Archive Tier
**Wave:** W2 — Phase 1 trading adoption (replay/backtest read path on Iceberg)
**Branch:** `feat/iceberg-w2-replay-read-path` (worktree `.wt/iceberg-w2`, from `origin/main` 284b53cf)
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; read path only; no wallet keys; no exchange credentials.

## Coordination with the Trading programme

Trading W2 (backtest & paper broker) is settled at `4056d23e` in its own
worktree `.wt/trading-component` (clean tree), PR #247 open awaiting CI +
review gate. This wave therefore builds **additively** in `trading_core`:

- NEW `src/iceberg_archive.rs` and NEW `src/bin/iceberg_replay.rs`, both
  behind the non-default Cargo feature `iceberg-replay`;
- additive-only touches to `src/lib.rs` (one cfg-gated module line + docs)
  and `Cargo.toml` (features + optional deps + one `[[bin]]`);
- the existing replay API (`archive::read_archive`, `canonical_order`,
  `archive_bytes`, `sha256_hex`, `verify_archive`) is consumed unchanged —
  the consumer-facing API does not change, and the Trading W1 bespoke
  archive is now also served from the Iceberg table through that same API.

Full design + sequencing record: the programme's
`receipts/w2/w2-design.md` (Iceberg Archive Tier programme receipts).

## Realm binding

Fresh muse-ssh PASS before coding (2026-12-24T13:09:08Z), receipt
`evidence/Cosmo-binding-receipt-2026-12-25-iceberg-w2.json` in the
sota-realm-bound programme.

## Infrastructure landed alongside (Texas, /data/iceberg-spike)

- MinIO root password rotated (new value only in `minio.env`, chmod 600);
  MinIO + REST fixture recreated; Databend `spike_cat` re-registered.
- Catalog of record unified: REST fixture's JDBC backend now serves the
  LIVE SqlCatalog store (`catalog-live/catalog.db`, catalog name
  `rest_backend`, WAL) instead of the W1 copy; pyiceberg reads/writes the
  same store. Proof: a pyiceberg-created table was read via Databend
  `spike_cat` with no copy step.
- `payload_json`: KEPT (rationale in the W2 design receipt).

## Exit proof

`iceberg_replay --snapshot-id 393638908540930147` over the REST catalog of
record must print the W1 manifest SHA-256
`4b9ec16c574a96243c4cf763eaf62f0df87342120afb5793cef1d740b9848146`
(byte-identical replay of the 3,076-event sample dataset), with the
crate's test suite green. Result recorded in the programme's
`receipts/w2/verification.md`.
