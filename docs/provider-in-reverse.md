# Provider-in-Reverse

Provider-in-Reverse is the architecture by which Cosmo gets a
model: **the host holds no model-provider credentials and runs no
model itself. Its model is the session provided to it.**

![Provider-in-Reverse provider/seam diagram: the credential-free Cosmo host (CosmoHost.SessionProvider, CosmoHost.Dispatch, with its enforced bounds) on the left, the KanbanOS bridge and the Databend/JetStream plane in the middle, and the Muse session — the model itself — reached through the session-provider component on the right; numbered steps match the dispatch flow below](assets/provider-in-reverse-seam.png)

*Provider/seam diagram. SVG source: [assets/provider-in-reverse-seam.svg](assets/provider-in-reverse-seam.svg).*

## The rule

`CosmoHost.SessionProvider` states it in its own moduledoc:

> This module holds **no** model provider: no provider API
> credentials, no host CLI, no local model server.

A Muse session — whole sessions on the Muse app token pool — is
the provider. The host asks for an agent turn through the estate's
session surface and receives tool calls and a completion receipt
back. A live synchronous app-pool endpoint cannot exist; the seam
models the asynchronous semantics honestly instead of pretending
otherwise.

## The seam

| Leg | What it is |
|---|---|
| Host side | `CosmoHost.SessionProvider` (`cosmo_host/lib/cosmo_host/session_provider.ex`) and `CosmoHost.Dispatch` (work-order origination for the `dispatch` kept tool) |
| Transport | The KanbanOS bridge: `POST /dispatch`, provider `muse-session-provider`, async store-and-forward. The bridge token is read from a file at call time; its value is never logged or returned |
| Provider side | The [`session-provider/`](session-provider.md) component in this repo: the provider half of the bridge, extracted from the bridge monolith behind the seam census's named interfaces |
| Plane | Work orders are rows in the Databend ledger (`dispatches`, database `kanbanos_bridge`) with flow copies on JetStream stream `KANBANOS_BRIDGE`, subject `kb.event.<dispatch_id>` — ack-after-persist, in order |

Flow of one dispatch:

1. The host originates a work order (ledger row + `job.stage`, then
   `dispatch.intent` carrying the prompt, each with the provider's
   XML event envelope stamped in before anything persists —
   fail-closed).
2. Origination returns the receipt immediately; it never waits for
   a seat.
3. A Muse seat claims the dispatch; events stream back; an
   optional HITL relay carries questions to the owner.
4. The dispatch completes with a completion receipt.

## Bounds (enforced in the host before any write)

| Bound | Value (in `CosmoHost.Dispatch`) |
|---|---|
| In-flight | 3 concurrent dispatches (QUEUED / CLAIMED / RUNNING / WAITING_HITL); a 4th origination is refused cleanly, naming the bound |
| Hourly | 10 per hour (the provider's `MAX_PER_HOUR`) |
| Idempotency | `idempotency_key` deduplicates: a repeat origination returns the original receipt, no second work order |

Every origination outcome — success, duplicate, bounded refusal —
writes a telemetry record through `CosmoHost.Telemetry`, in
addition to the kept-tool invocation telemetry.

## What this buys, and what it costs

- **The host stays credential-free for models.** The only secrets
  the host touches are plane and bridge tokens, read from files at
  call time and never logged or returned.
- **The session is the scarce resource, and it is accounted.** Work
  is store-and-forward with receipts at every step; nothing depends
  on a synchronous call completing.
- **The seam is auditable.** The prompt structuring, quarantine
  scan, event envelope and canonical prompt hash in
  `CosmoHost.Dispatch` are faithful Elixir ports of
  `session-provider/src/muse_session_provider/xml_hooks.py`, so
  both sides of the seam can be read against each other.

See also: [Session Provider](session-provider.md),
[Architecture](architecture.md).
