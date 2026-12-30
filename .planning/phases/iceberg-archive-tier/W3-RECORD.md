# W3 Record — PR #248 remainder findings (8)

Commissioned by the owner in the main chat, 2026-12-31 05:49 AEDT
(card: "Commission Iceberg W3 (work the 8 findings)"). The 8 findings are
the round-3 review remainder on PR #248 (head e6e45ba4), recorded in
`~/workspace/programmes/iceberg-archive-tier/receipts/w2/w2-gate-escalation.md`.
PR #248 was merged by the owner on 2026-12-25 (merge commit ef07b463,
final head a56c1276) with the findings standing as W3/WZ remainders.

## Audit against current main (1bead028 at lane start)

Six of the eight were already resolved by work that landed before or in
the merge itself — dispositioned here with evidence, not redone:

| Finding | Verdict | Evidence |
|---|---|---|
| F-3 major · security — warehouse-derived errors from the public batch API not secret-redacted (parse_payload embeds serde errors echoing payload_json) | RESOLVED pre-merge | `parse_payload` returns fixed text, serde error dropped (iceberg_archive.rs); loader redacts batch-decode errors via `redact_secrets` (added in merge head a56c1276). Tests: `f3_public_batch_errors_never_echo_warehouse_strings`, `round3_regressions`, `secrets_are_redacted_from_debug_and_errors` |
| F-4 major · security — config-validation errors embed parsed host/scheme values | RESOLVED in merge head | Merge commit a56c1276 ("fix F-4 and F-10"): `validate_endpoint`/`validate_warehouse` errors are fixed strings + env-var name only. Test: `f4_config_errors_never_echo_the_input` |
| F-10 major · security — catalog-supplied scanner locations not re-validated | RESOLVED in merge head | Same commit: `ReplayStorageFactory` pins the configured S3 endpoint; `ReplayStorage::checked` holds every catalog-supplied location to `s3://` in the configured warehouse bucket. Test: `f10_metadata_locations_are_held_to_the_configured_bucket` |
| F-5 minor · correctness — schema_version any u32 accepted and re-emitted | RESOLVED pre-merge | `events_from_batch_inner` rejects `schema_version != SCHEMA_VERSION`. Test: `round3_regressions` (F-5 part) |
| F-6 minor · pattern-consistency — lib.rs docs claim "no network IO except build_sample", false under iceberg-replay | RESOLVED pre-merge | lib.rs crate docs scope the claim to the default build and state the `iceberg-replay` network-IO posture explicitly (lib.rs lines 54–67) |
| F-7 minor · runtime — tokio features net/io-util only transitive, not declared | RESOLVED pre-merge | Absent at 684420f1, declared at e6e45ba4; current Cargo.toml declares `features = ["rt", "rt-multi-thread", "macros", "time", "net", "io-util"]` |
| F-11 minor · security — deadline does not bound hostile-batch decode: all column Vecs materialised before the per-row decode_cancel check; orphaned blocking threads accumulate | **FIXED in this wave** | See below |
| F-12 minor · security — integrity verification opt-in; default library/binary path returns canonical bytes with no manifest check | **FIXED in this wave** | See below |

## Fixes landed in this wave

- **F-11** — `events_from_batch_inner` now checks the cooperative
  cancel flag before column extraction starts and between every column
  extraction (one shared `check_cancel` closure, also used by the
  per-row loop). The un-cancellable span of a blocking decode is one
  column pass (a linear pass of scalar/borrowed values), never the
  whole batch; the expensive per-row JSON decode was already checked
  per row. New regression test
  `f11_cancel_is_observed_before_column_extraction`: on a batch whose
  extraction would fail (missing `payload_json` column), a set cancel
  flag makes the cancellation error win over the extraction error.
- **F-12** — the `iceberg_replay` binary is fail-closed on integrity:
  `--expect-sha256` is required unless `--allow-unverified` is passed
  explicitly (usage error, exit 2, before any config/network work);
  the unverified path keeps its UNVERIFIED labelling. In the library
  the unverified primitive is now private
  (`replay_bytes_at_snapshot_unchecked`): the public surface is
  `replay_bytes_at_snapshot_verified` (manifest-checked) and
  `replay_bytes_at_snapshot_unverified` (the opt-out, named as such).
  No other in-repo callers of the old name exist.

## PR #449 review round 1 (score 3/5, driver 3.5/5) — dispositions

Four findings raised on this wave's own changes; all fixed by hand
(the PR carries `muse:no-fix`):

- **F-1 (round 1) minor · security** — "F-12 fix is binary-only; the
  library default is not enforced in code." Fixed in code: the
  unverified library primitive is private now; the only public
  unverified entry point is named `replay_bytes_at_snapshot_unverified`.
- **F-2 (round 1) minor · correctness** — `--expect-sha256` +
  `--allow-unverified` together were ambiguous. Fixed: the
  combination is a usage error (exit 2, proven live).
- **F-3 (round 1) minor · test-quality** — the F-11 test proved the
  pre-extraction check, not the between-column checks. Restructured
  so the property is structural: every column-extraction helper
  (`int_values`, `string_values`, `timestamp_micros_values`) takes
  the cancel flag and checks it on entry via the single
  `check_decode_cancel`. The regression test now asserts the contract
  that is observable for a synchronous decode — with the flag set,
  the cancellation error takes precedence over an extraction error
  (missing `payload_json` column); removing the helper checks makes
  the extraction error win and the test fail.
- **F-4 (round 1) nit · runtime** — no check after the last
  extraction. Fixed: `check_decode_cancel` runs again after the
  final extraction, before the row loop.

## Verification

- Baseline (main 1bead028, before changes): `cargo test --features
  iceberg-replay` — 293 passed, 0 failed.
- After changes: feature suite 294 passed, 0 failed (the +1 is the
  F-11 regression test); default-feature suite green (231 lib tests +
  integration suites); `cargo clippy --features iceberg-replay
  --all-targets` clean; both changed files `rustfmt --check` clean
  (the crate has pre-existing fmt drift in unrelated bin files —
  untouched).
- Binary fail-closed proof (live, built from this branch): running
  `iceberg_replay --snapshot-id 393638908540930147` with no hash exits
  2 with "--expect-sha256 is required (pass --allow-unverified …)".
- Not performed: a live verified replay against the seeded snapshot.
  The spike REST catalog container (`iceberg-spike-rest`) has been
  down ~2 days (Exited 143; MinIO still up, healthy). Restarting it
  was owner-ruled last time (2026-12-25 card), so it is left as a
  prepared switch for the owner; the verified path itself is covered
  by the library tests and the W2 byte-identical proof on this same
  load path (snapshot 393638908540930147, sha256
  4b9ec16c574a96243c4cf763eaf62f0df87342120afb5793cef1d740b9848146).

## Landing

- Branch `w3/iceberg-findings` from origin/main 1bead028, scratch clone
  `/data/administrator/scratch/iceberg-w3` (reconcile law applies:
  canonical fetched to merged main and verified after merge).
- PR #449 — https://github.com/swcstudiospace/Cosmo/pull/449 — MERGED 2026-12-30T20:02:19Z, merge commit 9a3a07cb8cd2c79d48c112a192df15d56e13b662. Review rounds: 3/5 (driver 3.5/5), 3/5 (driver 2/5), 3/5 (driver 2/5), 5/5 reviewer score (round 4; driver 2/5 computed from ledger-carried findings evidenced stale at head or accepted with rationale on the PR — F-5 the recorded breaking change). CI at merge: Bazel PASS, host PASS. Canonical reconcile: ~/src/repos/Cosmo fast-forwarded to 9a3a07cb, HEAD == origin/main verified; pre-existing uncommitted changes from other lanes (runtime.exs, agent/session/tool files) accounted for and untouched.
