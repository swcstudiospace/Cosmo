# Agent guidance

Omega Prime is the Phoenix/Elixir + Rust host in
[`omega_host/`](omega_host/). The Python build that used to live here
was shelved on 2026-12-23 — archived at tag
`python-build-final-2026-12-23` (see [ARCHIVE.md](ARCHIVE.md)) and
removed from this branch. Do not recreate Python package layout,
packaging files, or Python CI here.

- **Host work** follows [`omega_host/AGENTS.md`](omega_host/AGENTS.md)
  (Phoenix/Elixir guidelines) plus the host's own records.
- **Verify before claiming done**: `mix test` in `omega_host/` and
  `cargo test` in `omega_host/native/omega_native/` — the same two
  commands the host-ci gate runs. No receipt, not done.
- **Continuum discipline**: work moves as continuum nodes in the
  kernel vocabulary; landing a node requires resolving evidence.
  Gates are never weakened to report success.
- **Carried data**: skills, prompts and commands are data under
  `omega_host/priv/skills/` with a sha256 manifest — edit them as
  data, and keep the manifest honest.
- **Surfaces keep their scopes**: the five connections (Core,
  Ultrathink, Substrate, Swarm, Realm) are used at their admitted
  scopes only, with no cross-surface fallback.
