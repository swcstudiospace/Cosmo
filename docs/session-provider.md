# Session Provider

The Session Provider is the provider half of Provider-in-Reverse:
the component that turns a dispatched work order into a Muse
session and streams the result back. It lives in this repo at
[`session-provider/`](../session-provider/), in the project folder
by design — transparency is the reason it is here, readable next to
the host it serves.

![Session Provider seat/bridge sequence: the host originates a work order and receives its receipt immediately; the order waits in the queue (store-and-forward); a Muse seat claims it through the Session Provider component; events stream back with an optional HITL relay; the dispatch completes with a completion receipt](assets/session-provider-sequence.png)

*Seat/bridge sequence render. SVG source: [assets/session-provider-sequence.svg](assets/session-provider-sequence.svg).*

## Read the component's own docs — this page summarises and links

The component is documented at component level, and those documents
are the authority:

| Document | What it covers |
|---|---|
| [`session-provider/README.md`](../session-provider/README.md) | Layout, how the deployment consumes the package, queue identity, secrets discipline |
| [`session-provider/contracts/SEAT-CONTRACT.md`](../session-provider/contracts/SEAT-CONTRACT.md) | The seat contract a Muse session works under |
| [`session-provider/contracts/CONFORMANCE.md`](../session-provider/contracts/CONFORMANCE.md) | Conformance for the component |
| [`session-provider/contracts/provider-manifest.json`](../session-provider/contracts/provider-manifest.json) | The provider manifest |
| [`session-provider/deploy/RESTORE.md`](../session-provider/deploy/RESTORE.md) | Deployment restore procedure |

## Shape (from the component README)

- A Python package, `src/muse_session_provider/`, extracted from
  the `bridge.py` monolith behind the 12 interfaces named by the
  seam census: ledger and flow adapters (I-1/I-2), event emission
  (I-3), the store (I-4), auth (I-5), the boot-time seat-contract
  check (I-6), XML hooks (I-7), the link/flow status providers
  (I-8/I-9), runtime helpers (I-10), and the dispatch-lifecycle
  routes (I-11/I-12).
- Queue identity is frozen: stream `KANBANOS_BRIDGE`, durable
  consumer `bridge-link-events`, database `kanbanos_bridge`,
  subjects `kb.>`.
- The deployment consumes it by path-based import from a dedicated
  checkout on the bridge VM; the host launcher logs the package path
  and the checkout SHA at boot, so which source is running is always
  provable.
- The repo carries code and contracts only: token files, password
  files, env files, seat files and logs are runtime artefacts and
  are never committed.

## The Python exception — stated honestly

Cosmo's design law is: **no Python in the host proper** — and the
host proper honours it (at census, 2026-12-24: zero Python files in
`cosmo_host/`). The Session Provider is the deliberate, named
exception at repo level: a Python component kept in the project
folder so the seam between host and session can be read from both
sides in one place. It is not host code, it does not run inside the
BEAM, and its presence does not widen the host's language surface.

One retired-name artefact remains inside the component as pinned
record: `session-provider/contracts/assembled-logic/` carries the
vendored assembled-logic XML under its historical name. It is
provenance, kept deliberately, not live naming.

## The host side of the seam

The host meets this component at two modules:

- `CosmoHost.SessionProvider` — asks for an agent turn through the
  bridge (`POST /dispatch`, provider `muse-session-provider`) and
  polls until the dispatch completes.
- `CosmoHost.Dispatch` — work-order origination for the `dispatch`
  kept tool, replicating host-side the same origination write the
  provider performs, bound to the same plane. Its prompt
  structuring, quarantine scan, event envelope and canonical prompt
  hash are faithful Elixir ports of the component's `xml_hooks.py`.

Full seam treatment: [Provider-in-Reverse](provider-in-reverse.md).
