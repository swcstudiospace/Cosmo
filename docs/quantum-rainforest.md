# Quantum Rainforest — the meta-framework

Quantum Rainforest is a 21-level cognitive framework, the meta-framework for **CognitiveOS**. Cosmo carries the specification as skill data: JSON with XML-tagged sections, served like every other skill. Its source of truth is the supercompute foundations tree, not this repo — see [Supercompute integration](supercompute-integration.md).

## The pack

`cosmo_host/priv/skills/quantum-rainforest/`:

| Skill | Content |
|---|---|
| `qr-foundations` | Foundations framing |
| `qr-cognitiveos` | CognitiveOS |
| `qr-etd` | Engineering Time Diverted |
| `qr-tag-registry` | Tag registry |
| `qr-level-01` … `qr-level-21` | One per level, from Seeds · Quantum Genesis to Applied Scientific Programming |

The pack is generated, never hand-edited.

## Regenerating it

From `cosmo_host/`:

```sh
mix qr.bundle --source <supercompute>/000_foundations --commit <sha>
mix skills.build --force
```

`<sha>` is the supercompute commit of the source tree. `--force` is needed when the number of carried entries changes (see [Skills system](skills-system.md)). `manifest.json` is never hand-edited.

## Reading it

`skill_read` serves each skill by name, sha256-verified against the manifest — for this pack only when the host was booted with `COSMO_SEAT_BOT_ID=bot-00-prime` set host-side (`cosmo_host/config/runtime.exs` reads it at boot; it is never taken from a tool/request argument). The whole `quantum-rainforest` pack is bot-gated fail-closed in `CosmoHost.Skills.read/3`: without that env var every one of the 25 QR skills reads as not-found, including the modules `SOUL.md` tells the agent to load.

## The system prompt

`SOUL.md` at the repo root is the system prompt. It is not part of this pack.

## Related

`CosmoHost.Cognitiveos` implements CognitiveOS concepts in Elixir; the pack is the specification as data. See the [continuum map](continuum-map.md). The Rattle kernel is covered by [kernel.md](kernel.md), added by a separate change.
