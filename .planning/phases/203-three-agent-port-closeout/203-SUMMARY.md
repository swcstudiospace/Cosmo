# Phase 203 — Three-agent port close-out (Wave 9)

Programme: Omega Prime three-agent port (Evot + oh-my-pi + Hermes), port
matrix 155 rows. Tracker phase SPE-51596; sub-items SPE-51597 (B57),
SPE-51598 (E8 write-back), SPE-51599 (A9 + A20 verification). This phase
is the programme's quality close-out: catalogue, attribution, docs, and
the `.planning` write-back.

## Landing state (re-verified from GitHub, 2026-12-20)

The port's execution waves landed on `main` on 2026-12-20 under the
owner's get-to-zero sweep ruling:

| Wave | PR | Merged (UTC) | Merge commit |
| --- | --- | --- | --- |
| W3 Red Team slice | #139 | 2026-12-20T02:53:12Z | `4775e32dfad65ffa845642fc6b2752832bff8834` |
| W4 Submodule decoupling | #140 | 2026-12-20T02:53:38Z | `eef2381fcb28224684d453c86b24f27fec57450c` |
| W5 Evot core (clean-room) | #149 | 2026-12-20T02:56:04Z | `5d46757fbf144e26d4b4907c3a296e9a726821d7` |
| W6 Omp + Hermes ports | #150 | 2026-12-20T02:57:10Z | `751edf9dbf64b37ec7b31968d6359d9c2fd7f487` |
| W7 Prime retirement | #152 | 2026-12-20T02:58:20Z | `c70f940019c41161fe0d215f3aca5e235f383de1` |

W8 closed as a documented no-op (owner ruling 2026-12-18, Card 2 / C3:
the 2026-10-08 one-Python-process decision reaffirmed; no PyO3 split).

## A20 — gate-discipline audit (honest merge basis)

None of the five merges above carries a driver-computed 5/5 review
score, and none is claimed here. The recorded basis for every one is
the owner's get-to-zero sweep ruling of 2026-12-20, applied after the
review leg had been quota-blocked (Muse 429; quota resets
2026-12-21T00:00:00Z). Per-PR state at merge time:

- #139 — CI green apart from the review check on its final head.
- #140 — substantive CI legs green; review verdicts stood at 3/5
  (reviewer) / 0/5 (driver) with adjudication-bucket findings
  outstanding. Merged under the sweep ruling, not at the 5/5 standard.
- #149 — CI green apart from verify (the 3 corpus contradictions,
  below) and the review check.
- #150 — CI green apart from verify (the restore-semantics debt,
  below, plus suite-context-sensitive walker tests) and the review
  check.
- #152 — no review score ever existed; its Dec-18 CI was measured
  against a superseded base. Merged under the sweep ruling.

Follow-up debts were not dropped; they are separate PRs at the
programme standard:

1. PR #149's 3 corpus contradictions (identical-input /
   opposite-expectation test pairs in the W5 review corpus) —
   adjudicated in the follow-up PR: the round-6 hull semantics govern
   over round 5; the round-7 session test's template owner was
   replaced with a non-template id (template rejection unchanged);
   the f9 tool was renamed so its descriptor carries only the
   "always prefer" fragment (register()'s field-combination scan
   governs).
2. PR #150's providers restore-semantics debt — a generation-aware
   restore API in `omega_prime/providers/registry.py`: per-slot
   generations plus issued restore tokens, so a value-equal but
   distinct registration can no longer satisfy a stale restore.

## A9 — prompt-assembly invariant (verified on final main)

Run 2026-12-20 against `origin/main` (`c6c5070c`):

- `bash omega_prime/scripts/assemble-prompts.sh --check` — exit 0,
  "OMEGA_PRIME up to date" (assembled prompt byte-stable vs sources).
- `python -m omega_prime.tooling.catalog --check` — exit 0.
- `python -m omega_prime.tooling.plugin --check` — exit 0
  (75 generated files up to date).
- `python -m omega_prime.tooling.prompt_format --check` — exit 0.

## B57 — Metaharness evaluation (SPE-51597)

`packages/metaharness` in oh-my-pi (MIT) is a benchmark manager: one
experiment → run → trace model across Harbor, TypeScript-edit and
SnapCompact benchmarks, a SQLite store, a REST/SSE API and a dashboard,
with adapters normalizing progress, scores, token usage, costs and
traces. Evaluated pattern by pattern against Omega Prime's evals gate
(`omega_prime/evals/`: data-driven JSON cases, deterministic structural
assertions, `runner.py` / `judge.py` / `rubric.py` / `history.py` /
`trend.py` with `history-baseline.json`):

| Metaharness pattern | Verdict | Reason |
| --- | --- | --- |
| Unified experiment → run → trace record, adapters normalizing score / tokens / cost / trace | ADOPT (pattern, already aligned) | OP's eval history + trend records are the same shape in hermetic form; any future eval-record fields should follow this normalization rather than inventing a second one. |
| Regression floor over recorded history (`tb-floor` / baseline comparison) | ADOPT (pattern, already aligned) | OP's `history-baseline.json` + trend gate is this pattern; keep new cases baseline-checked the same way. |
| Per-trial time budgets | PATTERN — candidate, not built | Worth adopting when a case class shows wall-clock sensitivity; no current case needs it, so nothing is built in W9. |
| SQLite store + REST/SSE API + dashboard server | DECLINE | OP evals are hermetic and CI-run; a standing server duplicates the console/Space surface and breaks the no-standing-service posture for a gate. |
| Container-isolated benchmark trials, credentials resolved host-side and never entering containers | DECLINE for evals (consistent with OP architecture) | OP eval cases are scripted and network-free by design; credential isolation is already the broker's job, not the eval runner's. |
| Harbor / Terminal-Bench benchmark adapters | DECLINE | External benchmark harnesses have no consumer in OP's gate set; OP cases assert OP behaviour directly. |

## Attribution audit

MIT ports carry their notices in-file: e.g.
`omega_prime/agent/loop_mechanics.py` (oh-my-pi, © 2025 Mario Zechner;
© 2025-2026 Can Bölük; © 2026 Stencil Labs, Inc.) and
`omega_prime/providers/registry.py` (Hermes Agent, © 2025 Nous
Research). Evot-derived surfaces are clean-room pattern
reimplementations under the owner ruling of 2026-12-18 (no Evot code
copied, quoted, or adapted line-by-line); no Evot notice is owed or
claimed. The tool catalogue is current (catalog `--check` above).

## Open flags carried forward (not silently dropped)

1. `grokbot/pin_bump.py` — retained; its redteam gitlink target is
   deleted, so its pin step has no target. Needs its own scoped change
   or an owner ruling.
2. `providers/prime.py` + `OmegaPrimeAgent.from_prime` — retained with
   clean degradation (`ProviderError("unavailable")`). Deletion is a
   product decision for the owner.
3. `local_validation.py` prime-static export machinery — retained,
   inert. Flagged for a ruling.
4. Purple remainder (ruling C4): SPE-51566 does NOT start here; it
   stays gated behind SOTA Hardening's purple-cycle work. The
   programme parent closes only when the Purple remainder resolves or
   the owner rules otherwise.
5. SOTA Hardening Phase 7 (SPE-43975) premise changed by W7's
   rust-parity workflow deletion — the SOTA lane owns its disposition.

## Docs write-back in this PR

`docs/setup.md` and `docs/faq.md` updated to the post-port truth: the
repository has no git submodules, no native extension build, and no
pin file; clone instructions no longer recurse submodules. The
`.planning` PROJECT / STATE / MILESTONES files carry the port
end-state (SPE-51598).
