# v28 Cosmo Super Intelligence — requirements

Cosmo Super Intelligence is the AI that lives inside Muse and Grok Bot through the
Connectors, connected to the dedicated server that hosts it as a Nomad cluster with
its own Kata container (Ubuntu VM) for tool calls. The public website's chat uses
Session Providers: Muse and Grok Bot sessions whose usage carries the conversation,
each reached over a Tailscale link to the machine it runs on, with the Connector
streaming tool calls and their outputs into the Cosmo chat window. Generative UI is
to come from Thesis.dev's API with our own API key, so tool outputs build towards
rendered UI artifacts.

Materialised 2027-01-02 from the owner's brief ("ultrathink orchestrate workflowz").
Programme key: Plane project COSMO, plan key `cosmo-v28`.

## Owner decisions and defaults (HITL cards in `.gsd/_hitl/queue.jsonl`)

| Card key | Scope | Default taken |
|---|---|---|
| `513bc0a179140bef` | `cosmo:v28-scope` | `three-pillars` — v28 covers Session Provider chat, Kata tool-call VM and Thesis.dev Generative UI as phases 246–250 |
| `3d9061e82c523022` | `cosmo:v28-genui-provider` | `thesis-byo-key` — Thesis.dev API, BYO key via env or 0600 file, fail-closed, markdown fallback |
| `4c9eb88ac33c8674` | `cosmo:v28-tool-vm` | `kata-vm-only` — dedicated Nomad/Kata Ubuntu VM only, no host-side execution fallback |
| `d23212d0eb5f1926` | `cosmo:v28-seat-presence` | `seat-required` — keep store-and-forward; UI shows queue/claim state and retry |
| `e54d5ade7610c061` | `cosmo:v28-genui-artifacts` | `typed-artifacts` — tool outputs become typed GenUI artifacts with markdown fallback |
| `93989c233f29507a` | `cosmo:v28-ci-merge` | `green-ci-skip-muse` — merge with all CI checks green, skipping Muse review/code actions |
| `2578771dc728afc7` | `cosmo:v28-dialyzer-red` | `fix-root-cause` — clear all 48 dialyzer findings at root cause, no new ignores |
| `1311e6e748c27a38` | `cosmo:v28-sdk-anchor` | `sync-platform-sdk` — re-vendor the platform space-sdk.tgz via PR, then re-run Path B |

The three earlier open cards (`cosmo:v24-pr-fix-loop`, `cosmo:v24-quality-scope`,
`cosmo:v24-merge-order`) were answered with their recommended defaults the same day.

## Requirements

| ID | Phase | Wave | Pri | Requirement |
| --- | --- | --- | --- | --- |
| CSI-01 | 246 | 1 | P0 | Audit & baseline: census the Session Provider surfaces (Muse relay 3458, Grok Bot 18744, `/console/chat` + tasks), the Kata VM deploy path and the Generative UI gap; record the acceptance matrix |
| CSI-02 | 247 | 2 | P0 | Session Providers chat: a Muse turn and a Grok Bot turn both round-trip to replies in `/console/chat`, with tool calls and outputs streamed into the chat transcript |
| CSI-03 | 247 | 2 | P1 | Task surface: Start-task from chat lands in the Session Provider queue, shows QUEUED → CLAIMED → COMPLETED and its reply summary |
| CSI-04 | 247 | 2 | P1 | Store-and-forward visibility: queued/claimed/retry states visible; a timed-out or cancelled turn offers Retry and recovers when a seat claims |
| CSI-05 | 247 | 2 | P1 | No quarantine: Cosmo agent turns never carry a quarantine flag; non-Cosmo turns remain scoped |
| CSI-06 | 248 | 3 | P0 | Dedicated tool-call VM: chat-originated tool calls execute in the Nomad/Kata Ubuntu VM; no host-side execution fallback |
| CSI-07 | 248 | 3 | P0 | VM release freshness: the deployed VM image carries the current main release (not a stale image) |
| CSI-08 | 248 | 3 | P1 | Public chat site: `/console/chat` works end to end over HTTPS (auth, composer, transcript, tasks) |
| CSI-09 | 249 | 4 | P0 | Generative UI provider seam: a Thesis.dev client behind a behaviour; key from `THESIS_API_KEY` env or 0600 file; fail-closed when unset; key redacted from logs and journals |
| CSI-10 | 249 | 4 | P0 | GenUI rendering: tool outputs become typed GenUI artifacts (cards, tables, timelines, diffs) rendered in chat; markdown fallback when unavailable |
| CSI-11 | 250 | 5 | P0 | SOTA code quality: host-ci green on main — 0 dialyzer errors (no new ignores), format, credo, deps.audit, sobelow, cargo clippy/test all pass |
| CSI-12 | 250 | 5 | P1 | Proof & closeout: tests, docs, Plane reconciliation (COSMO programme `cosmo-v28`), milestone audit |

## Waves

```mermaid
graph LR
  W1[Phase 246 / SI Wave 1 — Audit & baseline] --> W2[Phase 247 / SI Wave 2 — Session Providers chat]
  W2 --> W3[Phase 248 / SI Wave 3 — Dedicated tool-call VM]
  W3 --> W4[Phase 249 / SI Wave 4 — Generative UI]
  W4 --> W5[Phase 250 / SI Wave 5 — Proof & closeout]
```

Phase 246 is the census and acceptance matrix; 247–249 are the three build waves,
in dependency order (chat over Session Providers uses the VM for tool calls; the
Generative UI renders the VM's tool outputs); 250 is the gate and close-out.
