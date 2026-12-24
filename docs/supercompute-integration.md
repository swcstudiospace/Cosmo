# Supercompute integration

Supercompute is the foundations repo that holds the [Quantum Rainforest](quantum-rainforest.md) meta-framework. Cosmo consumes it as a generated skill pack.

## The source repo

| Fact | Value |
|---|---|
| GitHub repo | `swcstudiospace/supercompute` |
| Foundations tree | `000_foundations/` |
| Framing files | `00_*` files, `FRAMEWORK.json`, `UPGRADE_COMPLETE.md`, `data/`, `levels/`, `meta/` |
| Levels | **21**: `01_seeds_quantum_genesis.md` … `21_applied_scientific_programming.md`, and `levels/01-seeds-quantum-genesis` … `levels/21-applied-scientific-programming` |
| Meta artefacts | `meta/`: `cognitiveos.json`, `etd.json`, `julia-disposition.json`, `provenance.json`, `tag-registry.json` |

Supercompute is broader than the meta-framework. Cosmo consumes only the foundations.

## How Cosmo consumes it

From `cosmo_host/`:

```sh
mix qr.bundle --source <supercompute>/000_foundations --commit <sha>
mix skills.build --force
```

The first command writes `cosmo_host/priv/skills/quantum-rainforest/` (skills `qr-foundations`, `qr-cognitiveos`, `qr-etd`, `qr-tag-registry`, `qr-level-01` … `qr-level-21`). The second regenerates the manifest. `skill_read` then serves each skill, sha256-verified against it — provided the host is booted with `COSMO_SEAT_BOT_ID=bot-00-prime` set host-side (`cosmo_host/config/runtime.exs`); the pack is bot-gated fail-closed in `CosmoHost.Skills.read/3`, so without that env var all 25 QR skills read as not-found.

`--commit` records which supercompute commit was consumed. To change content, change supercompute and regenerate; Cosmo holds no second encoding.

`SOUL.md` at the repo root is the system prompt. The Rattle kernel is covered by [kernel.md](kernel.md), added by a separate change.
