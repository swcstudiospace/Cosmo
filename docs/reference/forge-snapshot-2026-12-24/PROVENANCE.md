# Provenance — Forge harness snapshot, 2026-12-24

This directory preserves the content-unique files of a snapshot of the Forge
harness taken on **2026-12-24**, imported from the untracked working folder
`.wt/_ref/forge/` in this repo during the 2026-12-29 folder reconcile
(see `~/workspace/programmes/cosmo-folder-reconcile-2026-12-29/PLAN.md` —
the reconcile plan of record; paths inside the snapshot are preserved as
they were under `.wt/_ref/forge/`).

Why it is here: a hash census (sha256, 2026-12-29) compared every `.wt` file
against the supercompute repo, this repo's tracked tree, claude-ultrathink,
and the Forge checkout. 51 of the snapshot's 84 files existed **only** in
`.wt` — the Forge host code (`host/lib/forge/**`), its tests, its four docs
(`SPEC.md`, `PROTOCOL.md`, `EXECUTOR.md`, `HOST.md`), its CI workflow and
toolchain scripts, plus three conformance transcripts (08, 11, 19) whose
bytes differ from the tracked copies. Those 51 are preserved here,
byte-identical (each file's sha256 was verified against its `.wt` source at
import). The remaining 33 snapshot files were byte-identical to canonical
copies and were not duplicated.

Note: the canonical home of the Forge conformance transcripts is
`kernel/conformance/` in this repo; the three transcripts preserved here are
the variant bytes found only in the snapshot.

Companion record: the same snapshot set included a supercompute
`000_foundations` snapshot whose `COMMIT` marker records supercompute
commit **695aa4eb351c936e7790226b69647e25098debe5** (an ancestor of
supercompute HEAD at census time). The marker file itself is preserved
byte-identical at `docs/reference/supercompute-snapshot-COMMIT.txt`.
