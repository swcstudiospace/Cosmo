# Operations

## The gates

Three gates are served on the kept tool surface and are the estate's
standing quality checks:

- `qua_gates_run` — the full gate suite: the host's `mix test` and the
  Rust crates' cargo tests (executor, kernel, trading), reported per leg
  with exit codes and named failures. A red leg is a finding, not a
  rounding error: it is fixed by the lane that owns the code or recorded
  as standing, never silently carried.
- `qua_secret_scan` — a secret-shape scan over the host's source roots.
- `qua_supply_chain_check` — lockfile discipline: `mix.lock` and
  `Cargo.lock` present, nothing unpinned.

Locally, the same posture is `mix precommit` (compile with warnings as
errors, unused-dependency check, format, test). CI runs the repository's
workflows: the host suite, the Bazel build, kernel conformance, the
session-provider suite, and Muse Code Review. Per
CONTRIBUTING.md, the merge bar is a genuine 5/5
confidence score with all-green CI, or a recorded owner ruling — and a
branch push, a PR, a merge and a deployment are four different outcomes,
each reported only when it has actually happened through its gate.

## Receipts and telemetry

Every tool invocation writes invocation telemetry before it returns, and
every state-changing act of consequence writes a ledger receipt (see
[The dataplane](dataplane.md)). `lead_receipt_check` reads the ledger back;
the desk reads (`lead_roster_status`, `lead_doctor`, `lead_brief`) report
the host's own state from the same record. When a number matters, it comes
from the ledger or from a live probe — never from memory of an earlier
reading.

## Health and recovery

- `GET /health` is the host's truth about itself: status plus whether the
  native layer loaded. The watchdog (see [Deployment](deployment.md))
  restarts the service after three consecutive failed probes.
- A release that fails its health gate rolls back automatically
  (`deploy/release.sh`). The previous release remains on disk under
  `/data/opt/cosmo-host/releases/`.
- The Session Provider's restore procedure is
  `session-provider/deploy/RESTORE.md`; after any bridge fall, the running
  unit is checked against the source unit in that directory and reinstalled
  from it if wiped.
- The reconciler's report is the standing check on the continuum's three
  views of the truth (ledger, flow, snapshots): divergence appears as a
  held graph with the discrepancy named, and is worked as a finding until
  the views agree again.

## Board writes

`COSMO_BOARD_CANONICAL=host` makes the host's board writable; mirror imports
then refuse (`host_is_canonical`). Switching is an operator cutover decision.
Clients retry a creating board write with the same `Idempotency-Key` header;
the write lock is per node.

## Configuration discipline

Secrets live in the host environment or in mode-0600 files beside it —
never in the repository, never in a receipt, never in an example. The
connector allowlist (`COSMO_CONNECTOR_ALLOW`) is configuration, reviewed
like code: widening the served surface is a decision, recorded where it is
made.
