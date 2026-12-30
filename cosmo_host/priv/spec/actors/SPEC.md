# Rivet Actors in Cosmo

Durable shared state for bots, on this host. Added on the owner's say on
2026-12-30 (`../agentos/CATALOGUE.md` had deferred it: it needs a service of its
own).

## Parts

| Part | What it is | Where |
|---|---|---|
| Engine | `rivet-engine` 3.1.7, pinned by SHA-256, its own data folder and ports | `cosmo-rivet-engine.service` |
| Actor host | `cosmo_actors serve`, hosting the `cosmo_state` actor | `cosmo-actors.service` |
| Port | `cosmo_actors port`, opened by `CosmoHost.Actors` on first use | inside `cosmo-host` |

The engine listens on 127.0.0.1 only: guard 6520, peer 6521, metrics 6530.
Another project on this server runs an engine on 6420; Cosmo does not use it.

## The actor

`cosmo_state`, one per scope: a SQLite key-value table held by the engine.

| Tool | Does | Gate |
|---|---|---|
| `actor_state_get` | read one entry | sensitive read |
| `actor_state_list` | list entry names by prefix | sensitive read |
| `actor_state_put` | store one entry | approval |
| `actor_state_delete` | remove one entry | approval |

A scope is shared on purpose: any bot with the tools can name any scope, so do\nnot keep a secret there. Writes ask the operator, reads are primary sessions\nonly, and only a write creates an actor.\n\nLimits: scope 128 bytes of `A-Za-z0-9._-:`, key 256 bytes, value 64 KiB, 200
names per list. Changes file a receipt with the scope, key and digest, never the
value. The tools are not on the connector allowlist.

## Set up

1. `cosmo_host/deploy/rivet.sh` (no sudo): fetches the engine, makes its token,
   writes `rivet.env` and adds the two `COSMO_RIVET_*` settings to the host env.
2. `cosmo_host/deploy/release.sh`: builds `cosmo_actors` into the release.
3. Install and start the two units (sudo); the commands are printed by step 1.

Without step 1 the tools answer `actors_not_configured` and nothing else changes.

## Undo

`sudo systemctl disable --now cosmo-actors cosmo-rivet-engine`, remove the two
`COSMO_RIVET_*` lines from the host env and restart `cosmo-host`. The data stays
under the engine folder until it is deleted.
