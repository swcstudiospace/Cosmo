# The Session Provider

`session-provider/` is the estate's Session Provider: the component that
lets Cosmo originate work into Muse sessions. Muse is the provider of the
session itself (Provider-in-Reverse) — the provider component is the seam,
not the worker: it holds work orders store-and-forward until a session
claims them, and carries results back. Execution happens in the Muse
session, on Muse's tokens; the bridge does not do the work.

## Shape

The component is a Python package, `muse_session_provider`
(`session-provider/src/`), with its own test suite
(`session-provider/tests/`) and CI workflow. Its contracts are the
specification of record:

- `contracts/SEAT-CONTRACT.md` — the seat contract: what a session taking
  work through the seam may expect and must honour;
- `contracts/CONFORMANCE.md` — the conformance statement;
- `contracts/provider-manifest.json` — the machine-readable manifest:
  capabilities, events, blocked surfaces, health, ownership;
- `contracts/assembled-logic/` — the assembled seat logic, a pinned
  vendored copy (its provenance file says from where; the live prompt
  sources are the host's carried skills, not this copy).

The provider speaks in typed refusals: a request it cannot serve is refused
with a named class rather than failing loosely, and surfaces the manifest
marks blocked stay blocked.

## Data

The provider's bridge state lives in the `kanbanos_bridge` database (the
`KBRIDGE_DB_NAME` environment variable overrides the name) — the same
Databend database that holds Cosmo's ledger family, which is what makes the
host's dispatch records and the provider's queue two views of one record.
Origination events travel the `KANBANOS_BRIDGE` JetStream stream's `kb.>`
subject space (see [The dataplane](dataplane.md)).

## Deployment

`session-provider/deploy/` carries the component's own deployment:
`harness-kanbanos-bridge.service` (its systemd unit),
`install-and-start.sh`, `bridge.env.example`, and `RESTORE.md` — the
restore procedure, which is the document to follow after any bridge fall:
the unit file on the running machine is checked against the source unit in
this directory, and reinstalled from it if it has been wiped.

## The host side

From the host, the seam is two things: `CosmoHost.SessionProvider` (the
client binding) and the `dispatch` tool on the kept surface (see
[Tools and skills](tools-and-skills.md)) — in-flight bound 3,
idempotency-deduplicated, store-and-forward. A dispatched work order is a
record before it is a delivery: if no session ever claims it, the record
still says exactly that.
