# v25 milestone audit — Verified calls (2026-12-28)

Goal: every tool call and every skill load checked byte for byte by two Rattle programs (tool call,
skill call) that take tools and skills as data, with a Rust twin in production. Requirements:
`v25-REQUIREMENTS.md`. Contract: `docs/verification.md`. Tracker: Plane COSMO-77 and its phase
issues.

## Shipped (on `main`)

| Phases | PR | Merge | Gate |
|---|---|---|---|
| 220–223 | #328 | `345961b1` | owner waiver of 5/5: merged with `host`, Bazel and `kernel conformance` green; Muse 3/5 (driver 2/5) after three rounds |
| F-8, F-9, seam tests, this record | the PR carrying this file | | `host`, Bazel and `kernel conformance` |

## Review findings on #328

| Finding | Outcome |
|---|---|
| F-1 verifier wait unbounded | fixed: a caller waits at most 35 s |
| F-2 oversized skill frame | fixed: `mix skills.build` caps SKILL.json at 262,144 bytes |
| F-3 `:record`/`:off` untested | fixed: tests added |
| F-4 argument checks only after the run | fixed: `GATE` runs them; disposition recorded |
| F-5 no rollback after a failed `EFFECT` | waived: rollback could destroy another writer's bytes (HTIL `htil-bb9247a82d84`, default taken) |
| F-6 approval never seen | wrong: records are newest-first; "an external tool runs only once approved" passes |
| F-7 tool lists refused without a verifier | intended: `:enforce` fails closed |
| F-8 mode re-read during a call | fixed in the close-out PR |
| F-9 empty verifier path crashes it | fixed in the close-out PR |

## Gates at close

- Proofs (`bazel build //...`) and Rattle tests; `cargo test`, clippy and rustfmt for `cosmo_kernel`;
  `cargo test` and clippy for `cosmo_native`.
- Conformance, Rattle and Rust on the same files: verify, turn, phase and cycle.
- Differential fuzz of the two verify ports and of both against an independent reading of the
  contract (local, seeds 1–7, 11, 21, 22): no differences.
- Host: compile with warnings as errors, format, credo, deps audit, sobelow, dialyzer,
  `mix verify.carried`, `mix test`.

## Open

- Not deployed: run `deploy/release.sh` to put v25 on the live host.
- Not proved: that the `content` bytes are the unescaped JSON member, and SHA-256 against its
  standard (both tested).
- With stdout already closed at start, the Rust port exits 0 (Rust's standard output ignores
  `EBADF`) and the Rattle port 5. A broken pipe or a full device exits 5 on both.
- Under load (average near 100) one local run failed `FlowTest` "a queued transition is published
  with its dedupe id" and `TeeTest` "ledger entries that cannot be written to disk fail the load";
  both passed on rerun and in CI.
- HTIL defaults in force, still open: verifier binary (Rust twin, `htil-8eff60f5d18e`), mode
  (enforce, `htil-922550da844a`), outstanding waves tracked as PRDs (`htil-a14abfa28a61`).
- v26 open remainders: `v26-REQUIREMENTS.md`.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-48 v25: not deployed: **fixed** — live release d2747e4d7b05 contains 345961b1 and ships `cosmo_verify_port`.
- CQ227-49 v25: `content` bytes equal to the unescaped JSON member, and SHA-256 vs its standard, not proved: **refused** — accepted limit; both are tested.
- CQ227-50 v25: Rust port exits 0 with stdout closed at start (Rattle port 5): **refused** — Rust std ignores EBADF on stdout; the host always gives the port a pipe, and a broken pipe or full device exits 5 on both.
- CQ227-51 v25: `FlowTest` dedupe-id and `TeeTest` unwritable-ledger tests flaky under load: **open** — both tests still on main, passed on rerun and in CI. Holder: 228.2-style test work or 230 register (not among 228's two named tests).
- CQ227-52 v25: HTIL defaults (verifier binary, mode, outstanding waves): **open** — owner; recommended default: keep the defaults in force (Rust twin, `:enforce`, waves tracked as PRDs).
- CQ227-53 v25: F-5 no rollback after a failed EFFECT (waived): **refused** — rollback could destroy another writer's bytes (HTIL default taken).
