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
