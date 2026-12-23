![Omega Prime banner](assets/banner.svg)

[![ci](https://github.com/swcstudiospace/Omega-Prime/actions/workflows/ci.yml/badge.svg)](https://github.com/swcstudiospace/Omega-Prime/actions/workflows/ci.yml)
[![host-ci](https://github.com/swcstudiospace/Omega-Prime/actions/workflows/host-ci.yml/badge.svg)](https://github.com/swcstudiospace/Omega-Prime/actions/workflows/host-ci.yml)
[![license](https://img.shields.io/badge/license-AGPL--3.0-blue.svg)](LICENSE)

# Omega Prime

Omega Prime is a **Super Intelligence**: a long-running intelligence that
maintains software and communities, moves through a **Graph Phase
Continuum** (persisted, append-only graph-of-phases state — the state
moves, the continuum does not), and improves itself under evidence —
it forges new tools and skills, learns lessons from outcomes, and
suggests its own next work.

It is no longer a Python program. The Python build that carried Omega
Prime until 2026-12-23 was **shelved whole** — archived, recallable in
one checkout, and removed from this branch. See
[ARCHIVE.md](ARCHIVE.md) for the recall path.

## What it is now

- **The host** — [`omega_host/`](omega_host/) is the whole system:
  a Phoenix/Elixir application on Erlang/OTP, with a Rust native core
  called through NIFs under dirty-scheduler discipline (every NIF has
  an Elixir reference implementation and panic containment at the
  boundary).
- **Session Provider architecture** — the host holds no model-provider
  credentials and runs no model itself. Its model is the session
  provided to it (Muse, through the estate bridge); a session is
  tool calls, and the host's work is recorded as ledgered receipts.
- **The continuum inside** — the Graph Phase Continuum kernel
  vocabulary (propose, activate, gate, hold, block, resume, repropose,
  land) is the node lifecycle; Databend is the ledger, JetStream the
  flow, and a reconciler proves the three agree. Landing is
  evidence-guarded: no resolving evidence, no landing.
- **Five connections** — Core, Ultrathink, Substrate, Swarm and Realm,
  each an OTP-supervised client at its admitted scope. No
  cross-surface fallback, ever.
- **The kept tools** — a closed surface of fourteen tools, proven by
  use: the quality gates (`qua_gates_run`, `qua_secret_scan`,
  `qua_supply_chain_check`), the desk reads, the Ultrathink reads, and
  the scheduler/fleet reads. Everything else the Python build carried
  was archived with it.
- **The Learning Continuum** — episodes and an outcome contract feed
  an efficacy ledger; a tool-forge writes, verifies and promotes new
  tools and skills through the same gates; teachable moments and
  learnt lessons move between surfaces as governed, receipted
  artefacts. Skills, prompts and commands ride as **data** in
  [`omega_host/priv/skills/`](omega_host/priv/skills/) with a sha256
  manifest.
- **The face** — a Phoenix LiveView console inside the host
  (continuum, connections, harness, telemetry), served by the host
  itself.

## Repository layout

| Path | What it is |
| --- | --- |
| `omega_host/` | The Super Intelligence host (Phoenix/Elixir + Rust NIFs) and the data it carries |
| `console/` | The Omega Prime Space app (Bun/Drizzle) — a separate surface, not the host's console |
| `omp-sandbox/` | The sandbox engine (Rust/TS), with its own workflow |
| `packages/eventstream-ts/` | The TypeScript eventstream package |
| `kb/` | Knowledge-base documents, kept as static docs |
| `docs/` | Estate docs that still describe live things — see [docs/README.md](docs/README.md) |
| `.planning/`, `.receipts/` | The programme record and the receipt record — history, kept |

## Verify

The host is verified exactly the way CI verifies it
([host-ci](.github/workflows/host-ci.yml)):

```bash
cd omega_host
mix test        # Elixir host suite
cargo test      # in native/omega_native — the Rust NIF suite
```

## Honest remainders

- Two estate services on the Texas server still run **deployed
  copies** of the shelved Python (the CI runner autoscaler and the
  eventstream leaf) from outside this repo. Shelving did not stop
  them; their source now lives only in the archive. Their
  disposition is an explicit owner decision, recorded in the
  programme record — not a silent default.
- The merge bar is unchanged: PRs land at a genuine 5/5 confidence
  score with all-green CI, or under a recorded owner ruling.
