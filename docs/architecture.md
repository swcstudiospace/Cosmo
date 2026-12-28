# Architecture

## The host

`cosmo_host/` is an OTP application (`:cosmo_host`, Elixir ~> 1.17) built on
Phoenix 1.8 with LiveView, served by Bandit. Its mix project
(`cosmo_host/mix.exs`) declares the shape: Phoenix and LiveView for the web
surface, Rustler for the native interface, Gnat for NATS/JetStream, Jason for
JSON, telemetry for metrics, and — in dev and test only — Sobelow, Credo,
Dialyxir and mix_audit as the static gates.

The application module is `CosmoHost.Application`. The web layer
(`CosmoHostWeb`) exposes, among its routes, the health endpoint (`GET
/health`), the continuum endpoints (`POST /continuum/seed-receipt`,
`/continuum/drive`, `/continuum/reconcile`), the harness endpoints, and the
connector surface described in [Tools and skills](tools-and-skills.md).

## The native layer

Rust does the bulk of the mechanical work, in five crates under
`cosmo_host/native/`:

- `cosmo_native` — the NIF library the host calls in-process:
  `CosmoHost.Native` binds, among others, `phase_step` and `cycle_step`
  (the phase machine's transition function), and the verified file
  operations the agent's workspace tools run through.
- `cosmo_kernel` — the kernel twins that run as their own processes: the
  turn port (`cosmo_turn_port`) and the verify port (`cosmo_verify_port`),
  driven over framed JSON on stdio. See [The Rattle kernel](kernel.md).
- `cosmo_executor` — the confined executor the agent's tool calls run in.
- `trading_core` — the trading component's core and its binaries. See
  [Trading](trading.md).
- `witness_program` — the witness/anchoring programme.

Superlean is the standing design rule: bulk logic in Rust, Phoenix/Elixir/OTP
for supervision and serving, no TypeScript or Python in the host proper (the
Session Provider is a separate component with its own stack — see
[The Session Provider](session-provider.md)).

## The module map

`cosmo_host/lib/cosmo_host/` is organised by concern:

| Module | Concern |
| --- | --- |
| `agent/` | The agent runtime: sessions, the turn core, tools, workspace, learning |
| `board/` | The board surface over continuum graphs |
| `cognitiveos/` | CognitiveOS: the Quantum Rainforest skill data and the superposition machinery |
| `connections/` | Outbound connections: Exec, Ultrathink, the continuum bridge |
| `continuum/` | The phase machine, its driver, the ledger binding, the flow, the reconciler |
| `data_mesh/` | Data contracts and products |
| `dispatch.ex` | Work-order dispatch and the structured-output envelope |
| `event_currents/` | JetStream streams and subscriptions modelled as continuum graphs |
| `forge/` | The in-host tool forge (see the disambiguation in [Tools and skills](tools-and-skills.md)) |
| `harness/` | The harness surface the web layer serves |
| `learning/` | Episodes, lessons, efficacy — the learning record |
| `session_provider.ex` | The seam to the Session Provider component |
| `skills.ex` | The carried-skills loader and manifest verification |
| `trading/` | Market events and reports for the trading component |
| `wanda_client/` | The Wanda delegation client |
| `workpool.ex` | The work pool |

## Structured output

Every served tool invocation returns through one envelope: structured JSON
carrying its XML-tagged form, rendered by `CosmoHost.Dispatch`'s envelope
function — the same format that stamps dispatch event payloads, so a tool
output and a dispatch event share one shape. Outputs are data in a specified
form; drift from the form is measurable and treated as a defect.

## The provider relationship

Muse is Cosmo's session provider (Provider-in-Reverse): the session —
conversation, model, user surface — is Muse's; the intelligence's own
machinery is Cosmo's. The two meet at defined seams only: the connector
surface (inbound tool calls), the Session Provider (outbound work orders to
Muse sessions), and the delegation clients. There is no fallback across
surfaces: a degraded seam reports itself degraded rather than answering
quietly for the real one.
