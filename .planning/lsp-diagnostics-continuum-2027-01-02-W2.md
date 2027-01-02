# LSP Diagnostics Continuum — W2 record (repo .planning)

Wave W2 = U0 Ground truth · U1 Receipt core · U2 Capture (BUILD-PLAN §Build units).
Programme record: `~/workspace/programmes/cosmo-lsp-continuum-2027-01-02/`
(BRIEF.md, BUILD-PLAN.md, W2-U0-ANNEX.md, W2-U1-RECORD.md).
Plane: project Cosmo — W2 issue COSMO-327 (51dc64c2-64a6-4b1d-985e-014e9c37aeba),
sub-issues U0 COSMO-328, U1 COSMO-329, U2 COSMO-330.

## U0 — landed (this PR's base was inventoried, no code change)

Annex: W2-U0-ANNEX.md in the programme folder. Settled: receipts are
`continuum_receipts` rows with JSON `detail` (`Ledger.seed_receipt/5` is the
writer); existing receipts are id-keyed, not hash-keyed; transition writers = 1
(`Driver.transition → Node.transition → Ledger.insert_transition`) plus one
direct-Node caller (storefront); no workspace binding exists in the continuum
layer; one shared agent tool-completion funnel (`Session.after_tool_result`);
broker capture is per-file only, publish-wait is the freshness lag (cold TS
capture can exceed the 30s publish wait → partial receipts are real).
OCaml: `ocamllsp` is not in the broker roster (`Lsp.Servers` @registry) and no
OCaml binary exists on Texas — roster addition recorded as a named dependency
on programme muse-machine-ocaml-migration-2027-01-03.

## U1 — landed in this PR

- `CosmoHost.Continuum.DiagnosticsReceipt` — schema v1, canonical JSON form,
  sha256 content hash (idempotency key + citation handle), LSP severity
  mapping with fail-closed unmapped → error, derived counts, projection
  UNKNOWN/CLEAN/ADVISORY/ERROR_PRESENT (partial never projects CLEAN).
  Server-agnostic: diagnostics carry their `server` field (OCaml included).
- `CosmoHost.Continuum.DiagnosticsReceipts` — the single ledger write path
  for this class: per-workspace `seq` assigned at write time, unique receipt
  ids (`lsp-diag-<ws digest>-<seq>-<hash prefix>`) over `seed_receipt/5`
  (append-only in effect), record-only-on-change no-op on hash equality,
  read-back `latest/1`, `history/2`, `by_hash/1`, `projected_state/1` —
  ledger only, no broker session on the read path.
- Tests: pure unit tests in the default suite; the live Databend round trip
  is tagged `:lsp_live` (excluded by default) and hand-run for the exit
  proof — receipt hashes in the programme's W2-U1-RECORD.md.

## U2 — not in this PR

Capture (writer call sites per boundary, publish wait, event publication via
`Continuum.Flow.publish_event/2`) follows on U1's frozen schema.

## Canonical reconcile

Owed: the canonical Texas checkout is held by another lane; reconcile after
merge is recorded as owed in the programme's W2-U1-RECORD.md with the merge
hash. Do not force the tree.
