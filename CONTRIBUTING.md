# Contributing to Cosmo

Cosmo is the Phoenix/Elixir + Rust host in `cosmo_host/`. The
Python build was shelved on 2026-12-23 (archive tag
`python-build-final-2026-12-23`; see [ARCHIVE.md](ARCHIVE.md)) — do not
recreate Python packaging, layout or CI here.

Keep changes aligned with the host's current contracts and report only
verification that actually ran. Local gates, CI lanes and review are
distinct; none substitutes for live-service proof or an operator's
authorization.

## Setup

```bash
git clone https://github.com/swcstudiospace/Cosmo.git
cd Cosmo/cosmo_host
mix deps.get
```

You need Elixir/OTP and a Rust toolchain (for the NIF crate in
`native/cosmo_native/`) matching the estate server's. Host-specific
guidance lives in [cosmo_host/AGENTS.md](cosmo_host/AGENTS.md).

## Local verification

The host gates — the same commands the host-ci workflow runs:

```bash
cd cosmo_host && mix test
cd cosmo_host/native/cosmo_native && cargo test
```

A local pass is not proof that hosted jobs ran; CI state is read from
the PR, not assumed. Other trees keep their own gates
(console and omp-sandbox have their own workflows).

## Working agreements

- **Behavioral evidence.** Name the command, observed exit/outcome
  and limits. Keep permanent tests for consumer-visible errors,
  boundaries, invariants and transitions. Do not pin source spelling
  or mock echoes to manufacture green.
- **Continuum discipline.** Work lands as continuum nodes with
  resolving evidence; a gate is fixed at the root cause, never
  weakened to report success.
- **Owned, hermetic checks.** External dependencies use scripted
  peers/doubles. Never mutate a live account, provider, device or
  service in the suite; separately authorized live probes are not
  silently run as local verification.
- **Credential safety.** The host holds no model-provider
  credentials. Secrets live in the host environment or mode-0600
  token files; never commit, print or paste a value into an example,
  diagnostic, log or saved output. See [SECURITY.md](SECURITY.md).
- **Carried data stays honest.** Skills, prompts and commands under
  `cosmo_host/priv/skills/` carry a sha256 manifest; edit them as
  data and keep the manifest truthful.
- **Canonical docs.** The legacy documentation was removed in the
  2026-12-29 docs reset; the rewritten documentation lands as a new
  docs tree (with its SUMMARY.md index) in the same programme.

## Pull requests and planning

One coherent concern per PR; describe the behavior change and the
exercised evidence, and use the PR template. A branch push, a PR, a
merge and a deployment are different outcomes — report only the ones
completed through their required gates. The merge bar is a genuine
5/5 confidence score with all-green CI, or a recorded owner ruling.

Large work is planned in `.planning/` (requirements, roadmap, phase
records) and in the programme records that commission it.
