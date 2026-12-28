# Phase 221 — Tool-call verifier

Shipped in PR #328.

- Rattle `kernel/core/tool_call` and the Rust twin: tool `LOAD`, `GATE`, `CALL` and `EFFECT`.
- Review round 1 moved the argument checks (`truncated_args`, `missing_argument`, `wrong_type`)
  into `GATE` as well, so such a call never runs.
- Proved: `verified` means decided equals executed and delivered equals output.
