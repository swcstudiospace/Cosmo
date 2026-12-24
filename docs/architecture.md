# Cosmo — Architecture

Cosmo is a Super Intelligence implemented as a single long-running
host: a Phoenix/Elixir application on Erlang/OTP with a Rust native
core, running on the estate's Texas server. This document describes
the system as it exists in the tree at `origin/main`. Component-level
detail lives in the linked documents; historical record lives in
`.planning/` and `.receipts/` and is not rewritten.

![Cosmo system context: the Cosmo host at the centre (Phoenix/LiveView + Rust NIF core, the Graph Phase Continuum, the 17-tool kept surface), Muse sessions, the Session Provider component and the KanbanOS bridge on the left, the five OTP-supervised connections (Core, Ultrathink, Substrate, Swarm, Realm) on the right, the in-host LiveView console below, and the Texas data plane (Databend ledger, NATS JetStream flow) beneath](assets/architecture-system-context.png)

*System context render. SVG source: [assets/architecture-system-context.svg](assets/architecture-system-context.svg).*

![Cosmo host internal module map: continuum (Machine, Node, Driver, Ledger, Flow, Reconciler), connections and the session seam (Client, Supervisor, Connections.Continuum, SessionProvider, Dispatch, KeptTools), Learning, Forge, skills as data, CognitiveOS, the Rust native core and the console/harness](assets/architecture-host-modules.png)

*Host internal module map. SVG source: [assets/architecture-host-modules.svg](assets/architecture-host-modules.svg).*

[![Data-flow video poster — the system context render: a request travels Muse session → Session Provider / bridge seam → CosmoHost dispatch → a kept tool executes → result returns, with the write path to Databend (ledger) and JetStream (flow) in parallel](assets/architecture-system-context.png)](assets/architecture-data-flow.mp4)

*Video: [assets/architecture-data-flow.mp4](assets/architecture-data-flow.mp4) — MP4 (H.264), 1920×1080, 24 fps, 25 s, no audio. Click the poster to open the file view. Rendered with Blender (EEVEE) from the committed scene script [assets/video-src/architecture-data-flow.py](assets/video-src/architecture-data-flow.py).*

## The host

| Fact | Value (in tree) |
|---|---|
| Directory | `cosmo_host/` |
| OTP application | `:cosmo_host` (`cosmo_host/mix.exs`) |
| Modules | `CosmoHost`, `CosmoHostWeb` |
| Framework | Phoenix + Phoenix LiveView, Bandit server |
| Native core | Rust crate `cosmo_native` (`cosmo_host/native/cosmo_native/`), loaded via Rustler as `CosmoHost.Native` |
| Version | `0.1.0` (reported by `GET /health`) |

NIF discipline (`CosmoHost.Native`): every NIF is a pure, bounded step
of the Rust kernel twin (`native/cosmo_kernel`); malformed arguments
raise `ArgumentError`, unknown names return error tuples, and Rust
panics are contained at the boundary. `machine.ex` takes its phase
transitions from this kernel, and CI proves the twin agrees with the
proved Rattle kernel on the same conformance files (see
[Rattle kernel](kernel.md)).

The supervision tree (`CosmoHost.Application`) starts, in order:
web telemetry, DNS cluster, PubSub, `CosmoHost.LoadWorker`, the
continuum (registry, node dynamic supervisor, flow, reconciler), the
connections (registry + supervisor), `CosmoHost.DispatchWait`, the
learning episode registry, and finally `CosmoHostWeb.Endpoint`.

## The continuum inside

The host's state model is the Graph Phase Continuum: persisted,
append-only graph-of-phases state. The state moves through the
continuum; the continuum itself does not move. Kernel SPEC 1.0.0,
phase machine 1.1.0. Full treatment:
[Graph Phase Continuum](graph-phase-continuum.md) and
[Continuums, not loops](continuums-not-loops.md).

Core modules (`cosmo_host/lib/cosmo_host/continuum/`):

| Module | Role |
|---|---|
| `CosmoHost.Continuum.Machine` | The phase machine as a pure Elixir value: five states, nine events (asserted in `cosmo_host/test/continuum/machine_test.exs`, not re-run for this PR), evidence-guarded landing |
| `CosmoHost.Continuum.Node` | One OTP process per node; owns its machine; the ledger snapshot is the restore truth |
| `CosmoHost.Continuum.Driver` | Turns transitions into record in SPEC §6 order: ledger insert, then flow publish, then snapshot persist |
| `CosmoHost.Continuum.Ledger` | Databend binding (the ledger) |
| `CosmoHost.Continuum.Flow` | NATS JetStream binding (the flow) |
| `CosmoHost.Continuum.Reconciler` | Proves ledger == flow == machine history per graph; divergence is reported as a held graph, never silently rewritten |

## The model seam: Provider-in-Reverse

The host holds **no model-provider credentials and runs no model**.
Its model is the session provided to it — a Muse session, reached
through the estate bridge and the Session Provider component.
Full treatment: [Provider-in-Reverse](provider-in-reverse.md) and
[Session Provider](session-provider.md).

## Connections

Five estate systems are connected as OTP-supervised clients
(`CosmoHost.Connections`), each reaching that system's existing
surface at its admitted scope, with **no cross-surface fallback**:
a failed read is reported as that connection's failure, never
rerouted.

| Connection | Transport module | Reaches |
|---|---|---|
| Core | `CosmoHost.Connections.Core` | Core's registry script (the `/gsd-poteto` engine) |
| Ultrathink | `CosmoHost.Connections.Ultrathink` | Ultrathink's loopback MCP over mTLS |
| Substrate | `CosmoHost.Connections.Substrate` | Substrate's loopback MCP |
| Swarm | `CosmoHost.Connections.Swarm` | Swarm's live script |
| Realm | `CosmoHost.Connections.Realm` | Realm's CLI |

Each connection is one `CosmoHost.Connections.Client` process under
`CosmoHost.Connections.Supervisor`. The connections are themselves
modelled in the continuum (`CosmoHost.Connections.Continuum`): one
graph with one node per connection — a successful live read lands
the node with its ledger receipt as evidence; a failed read holds
the node with the failure as its reason. There are no false landings.

## The kept tool surface

The host serves a closed tool surface through
`CosmoHost.KeptTools`. At census (2026-12-24) the connector's
`list-tools` returned 77 tool names/schemas (74 captured from the
archived Python host plus 3 bounded-action tools); exactly **17 are
served** and the rest refuse cleanly by host design (owner-accepted
2026-12-23). **Unverified from this PR alone** — no `list-tools`
receipt is included here; re-run it before relying on the 17 count.

| Group | Tools |
|---|---|
| Quality gates | `qua_gates_run`, `qua_secret_scan`, `qua_supply_chain_check` |
| Desk reads | `lead_roster_status`, `lead_doctor`, `lead_brief`, `lead_receipt_check`, `omega_capacity`, `durable_status`, `cron_jobs_list` |
| Ultrathink reads | `ult_status`, `ult_ship_assess`, `ult_sessions_list`, `ult_session_get` |
| Bounded actions | `skill_read`, `forge_run`, `dispatch` |

Every invocation writes invocation telemetry before it returns.
Gate and receipt discipline: [Gates and receipts](gates-and-receipts.md).

## Learning and forge

| Module | Role |
|---|---|
| `CosmoHost.Learning` | The Learning Continuum facade: episodes over host telemetry, a typed outcome contract, Beta-Bernoulli efficacy records. An outcome whose evidence refs do not resolve is written `unverifiable`; a `self` outcome can never satisfy a guard, promote, or retire. Thompson sampling runs in shadow only |
| `CosmoHost.Learning.*` | `Episodes`, `Outcome`, `Efficacy`, `Store`, `Lessons`, `Moments`, `Suggest`, `LandGuard`, `Boundaries`, `ContentPolicy`, `SessionReview`, `Inventory` |
| `CosmoHost.Forge` | The tool-forge: each artefact is a continuum graph (`propose → write → verify → register (shadow) → promote / retire`). Verify lands only on the deterministic verifier's outcome; nothing auto-promotes |
| `CosmoHost.CognitiveOS` | The CognitiveOS implementation in Elixir (`canonical`, `kernel`, `runtime`, `store`, `tables`) — code, not the Quantum Rainforest spec-as-data; see [Quantum Rainforest](quantum-rainforest.md) |

## Skills as data

Skills, prompts and commands ride as **data** in
`cosmo_host/priv/skills/` — `SKILL.json` files with XML-tagged body
sections and a sha256 manifest regenerated by `mix skills.build`
(never hand-edited). At census (2026-12-24): 115 `SKILL.json` in
packs `commands`, `core`, `prime-agent`, `prompts`, `redteam`,
`roster` (recorded census, unverified from this PR alone — see
[Skills system](skills-system.md)). Full treatment: [Skills system](skills-system.md).

## The console

The host's face is a Phoenix LiveView console inside the host
(`CosmoHost.Console` read models; `CosmoHostWeb.Live` views:
`ContinuumLive`, `ConnectionsLive`, `HarnessLive`, `TelemetryLive`),
served by the host itself. The face holds no state of its own: every
read comes from the host's live surfaces at call time, and every
steering action is a `CosmoHost.Harness` operation under the
harness's principal discipline.

`console/` at the repo root is a separate surface (the Cosmo Space
app) — not the host's console.

## The data plane (Texas)

| Leg | System | Binding |
|---|---|---|
| Ledger | Databend, database `kanbanos_bridge`, `continuum_*` tables, HTTP query API at the plane's loopback endpoint | `CosmoHost.Continuum.Ledger` |
| Flow | NATS JetStream, server `omega-plane-nats`, stream `CONTINUUM_MACHINES`, subjects `continuum.machine.<node_id>` | `CosmoHost.Continuum.Flow` |

Databend is the ledger; JetStream is the flow. The plane is never
used as a synchronous row-store. Secrets for both legs are read from
files at call/connect time and are never logged or returned.
Operations: [Operations runbook](operations.md).

## Repository layout

| Path | What it is |
|---|---|
| `cosmo_host/` | The host (Phoenix/Elixir + Rust NIF) and the data it carries |
| `session-provider/` | The Session Provider component (Python — the transparency exception; see [Session Provider](session-provider.md)) |
| `console/` | The Cosmo Space app — a separate surface |
| `omp-sandbox/` | The sandbox engine, with its own docs ([omp-sandbox engine](omp-sandbox-engine.md); component README: [`../omp-sandbox/README.md`](../omp-sandbox/README.md)) |
| `docs/` | System and estate docs — index: [README](README.md) |
| `.planning/`, `.receipts/` | The programme record and the receipt record — history, kept as provenance |
