# Phase 222 — Skill-call verifier

Shipped in PR #328.

- Rattle `kernel/core/skill_call` and the Rust twin: skill `LOAD` and `CALL` against the manifest
  entry, one program for every skill.
- `mix skills.build` refuses a SKILL.json over 262,144 bytes, so a `CALL` frame stays in bounds.
- Proved: `verified` means delivered equals output, the file has the manifest's length and equals
  the bytes checked as `content`. That those bytes are the unescaped JSON member is tested, not
  proved.
