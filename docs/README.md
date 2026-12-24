# Docs

What survives here describes things that are still live. The
Python-build manuals (setup, agent loop, tool host, tool catalog,
dashboard, Grok Bot host, and the rest) were shelved with the build
on 2026-12-23 and are recalled from the archive — see
[../ARCHIVE.md](../ARCHIVE.md).

## Live docs

- [The omp-sandbox engine](omp-sandbox-engine.md) and
  [omp CLI agent in a Herdr pane](omp-cli-agent-herdr.md) — the
  sandbox engine in `omp-sandbox/`.
- [Substrate leverage](substrate-leverage/) — the estate Substrate
  census, architecture and owner-switch records.
- [ADRs](adr/) — historical architecture decisions, kept as record.
- [Retired infrastructure](retired-infrastructure.md) — the omega-ci
  runner pool and the Pulsar deploy, retired 2026-12-23/24: what was
  removed, when, and what replaced it.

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
