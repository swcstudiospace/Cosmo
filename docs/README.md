# Docs

What survives here describes things that are still live. The
Python-build manuals (setup, agent loop, tool host, tool catalog,
dashboard, Grok Bot host, and the rest) were shelved with the build
on 2026-12-23 and are recalled from the archive — see
[../ARCHIVE.md](../ARCHIVE.md).

## Live docs

- [The omp-sandbox engine](omp-sandbox-engine.md) and
  [omp CLI agent in a Herdr pane](omp-cli-agent-herdr.md) — the
  sandbox engine in `omp-sandbox/` (component README:
  [`../omp-sandbox/README.md`](../omp-sandbox/README.md)).
- [Substrate leverage](substrate-leverage/) — the estate Substrate
  census, architecture and owner-switch records.
- [ADRs](adr/) — historical architecture decisions, kept as record.
- [Retired infrastructure](retired-infrastructure.md) — the omega-ci
  runner pool and the Pulsar deploy, retired 2026-12-23/24: what was
  removed, when, and what replaced it.

## Cosmo as a system

The system documentation set (true-form W3, 2026-12-24) — Cosmo
described as a system. Census figures in these docs (skill counts,
served-tool counts) are recorded as at 2026-12-24 and are
**unverified from this PR alone** — no receipt, test output, or grep
evidence for them is included here (see the unverified list in
`.planning/phases/cosmo-true-form/SUMMARY.md`); re-run the cited
tests/commands before relying on them:

- [Architecture](architecture.md) — host, continuum, connections,
  learning, forge, console, session-provider, data plane.
- [Graph Phase Continuum](graph-phase-continuum.md) — the design
  pattern: the state moves through the continuum; the machine, the
  driver discipline, the ledger, the flow, the reconciler.
- [Provider-in-Reverse](provider-in-reverse.md) — the host holds
  no model credentials; the session is the model.
- [Session Provider](session-provider.md) — the provider component,
  summarised and linked to its own README and contracts.
- [Continuums, not loops](continuums-not-loops.md) — the design
  rule, with the continuum module map as evidence.
- [Continuum map](continuum-map.md) — where the continuum logic is:
  each module that owns or drives graph phases, with entry points.
- [Quantum Rainforest](quantum-rainforest.md) — the meta-framework
  skill pack, how it is regenerated and read.
- [Supercompute integration](supercompute-integration.md) — the
  foundations source repo and how Cosmo consumes it.
- [Rattle kernel](kernel.md) — the proved Rattle kernel, its Rust
  twin and how CI compares them.
- [Agent engine](agent-engine.md) — sessions, turns on the continuum,
  Muse, tools and approvals, restarts, operator surface.
- [Operations](operations.md) — the Texas production runbook:
  launch, health, stop-before-pull, relaunch, rollback, Realm
  pre-flight.
- [Gates and receipts](gates-and-receipts.md) — `qua_gates_run`,
  the 5/5 automerge gate, the score-skip rule, the leverage pass,
  PD-1.
- [Skills system](skills-system.md) — `SKILL.json` XML-tagged
  format, packs, and the generated manifest.
- [Structured output](structured-output.md) — the universal
  structured-output hook. **Specified and in build — not live yet.**

## The system's own docs

The Super Intelligence host documents itself in
[`cosmo_host/`](../cosmo_host/) (its README and AGENTS.md) and in the
repo's programme record (`.planning/`, `.receipts/`).

## Naming and provenance

On 2026-12-24 the host was renamed end to end, omega to cosmo:
the repository (`swcstudiospace/Cosmo`), the host tree
(`omega_host/` -> `cosmo_host/`), the OTP app (`:omega_host` ->
`:cosmo_host`), the modules (`OmegaHost`/`OmegaHostWeb` ->
`CosmoHost`/`CosmoHostWeb`), the Rust NIF (`omega_native` ->
`cosmo_native`), the session-provider assembled-logic file
(`OMEGA_PRIME.xml` -> `COSMO.xml`) and the console registry
(`omega-prime` -> `cosmo`) — PRs #221, #223, #224, #225 and the
docs PR that added this note.

The historical record deliberately keeps its omega-era names:
`.planning/`, `.receipts/`, the CHANGELOG history below the newest
entry, and ADR titles still say omega / Omega Prime where that is
what they said when written. They are the provenance of the work;
renaming them would falsify the record, so only current-state
documentation uses the new names.

One external file contract also kept its name on purpose: the
connector token path `~/.omega-host/connector-token` is read by
tooling outside this repo, so the path is unchanged by the rename.
As read in-tree (unverified from this PR alone — no receipt is
included; re-check the cited files before relying on it):
`cosmo_host/config/config.exs` sets
`CosmoHost.ConnectorSurface` `token_path` to that path, and
`CosmoHostWeb.Plugs.ConnectorAuth`
(`cosmo_host/lib/cosmo_host_web/plugs/connector_auth.ex`) reads it
(same path as its default) at call time. Neither cited file sets a
`~/.cosmo-host/` token path; no whole-tree absence claim is made
here (an override, fixture, or script elsewhere could still
reference one).
