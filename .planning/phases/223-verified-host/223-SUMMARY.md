# Phase 223 — Verified host

Shipped in PR #328; the close-out PR adds the F-8 and F-9 fixes and the remaining seam tests.

- `CosmoHost.Agent.Verifier` over the port; seams: tool `LOAD` at tool-list resolution, skill `LOAD`
  in `Skills.read` and the magic-word description, `GATE` before launch, `CALL` before the journal,
  `EFFECT` after workspace writes.
- `:agent_verify_calls` `:enforce` (default) | `:record` | `:off`, one mode per call.
- A cut result now ends with `\n[... truncated ...]`.
- CI: `mix verify.carried` (147 skills, 24 tools) and both ports on `verify.jsonl`;
  `deploy/release.sh` installs `priv/native/cosmo_verify_port`.
- Not deployed: the live host runs the previous release until `deploy/release.sh` is run.
