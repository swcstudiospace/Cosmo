# Gates and receipts

Cosmo's work is governed by gates, and every claim about that work
is backed by a receipt. This document states the rules as they
operate today.

![Gate pipeline: a change (PR) passes qua_gates_run (mix test + cargo test, both legs green), then fully green CI, then review — a genuine 5/5, or the score-skip rule on fully green CI with no 5/5 claimed — then merge; receipts land in .receipts/, the Databend continuum ledger, invocation telemetry and the programme record](assets/gates-and-receipts-pipeline.png)

*Gate pipeline render. SVG source: [assets/gates-and-receipts-pipeline.svg](assets/gates-and-receipts-pipeline.svg).*

## PD-1 — no receipt, not done

The first prime directive: **never claim work is complete, tested
or verified without running a command and observing its exit
code.** A completion claim cites the command and its result. Work
that was not verified is reported as unverified, in a mandatory
unverified list — not smoothed over.

## The gate run — `qua_gates_run`

The host's own gate surface, served as a kept tool
(`CosmoHost.KeptTools`) and reachable through the Cosmo connector
helper from a Muse session, once the host is started with
`COSMO_CONNECTOR_ALLOW=qua_gates_run` (the
[connector scope](operations.md#connector-scope) is otherwise narrower):

```bash
python3 ~/workspace/custom-connectors/custom.cosmo/bin/cosmo-mcp-host.py \
  call-tool --name qua_gates_run --arguments '{}'
```

It runs, over the host tree:

| Leg | Command | Verdict |
|---|---|---|
| `mix_test` | `mix test` in `cosmo_host/` | exit code + pass count |
| `cargo_test` | `cargo test` in `cosmo_host/native/cosmo_native/` | exit code + pass count |

`ok: true` requires both legs green. Verdicts are reported exactly,
including negative ones.

Each leg also carries `failures`, a list of
`{name, module, file, line}` read from the runner's own failure
headers, and `failure_count`. The list holds at most 20 entries; the
count is of every failure found. `file` and `line` are `null` when the
runner reports none. No assertion text, values or environment are
included: when failures are named, `summary` is only the closing lines
of the output. When none can be named (a compile error, a timeout),
`failures` is empty and `summary` is the last 400 bytes of output.

The companion gate tools are
`qua_secret_scan` (also opt-in on the connector) and `qua_supply_chain_check`.

The same suites are what CI verifies (`.github/workflows/host-ci.yml`):
a change is verified the way CI verifies it.

## The automerge gate — 5/5

The definition of done for a programme PR is **automerge at a
genuine 5/5 confidence score with all-green CI**, via the review
chain. "PR opened", "awaiting review" and "held" are not
conclusions.

### The score-skip rule

Where the owner has ruled the score skipped — **on fully green
CI** — a PR may merge without a posted 5/5. Under this rule:

- all CI checks must be fully green; red checks or unresolved
  major findings do not qualify;
- **no 5/5 is claimed** — the merge record states the score that
  was actually posted (or that none was) and the rule it merged
  under;
- the merge is recorded honestly in the programme record
  (`.planning/`), with review findings dispositioned on evidence:
  a false finding gets a rebuttal with proof, not a silent fix or
  a silent dismissal.

Claiming a 5/5 that was not posted is a fabrication, on the same
footing as claiming a test run that did not happen.

## The leverage pass — mandatory in every executor brief

Every delegated executor brief for Cosmo work must require the
executor to:

1. invoke `qua_gates_run` plus the task-relevant roster calls
   (`lead_brief`, `lead_doctor`, `lead_roster_status`,
   `lead_receipt_check`, the Ultrathink status set) through the
   Cosmo connector helper, and
2. attach the receipts to its result.

**No leverage-pass receipt, no completion claim** — the main seat
returns such results for rework.

## Receipts — format and location

| Receipt kind | Location |
|---|---|
| Gate / programme receipts in-repo | `.receipts/` (the receipt record; the historical tree under `.receipts/bot-00-omega-prime/` is provenance — kept, never renamed or deleted) |
| Continuum receipts | Ledgered in Databend (`continuum_receipts`) by the Driver/Reconciler; evidence refs resolve as `ledger://receipts/<id>` |
| Invocation telemetry | Written by the host on every kept-tool invocation, before the tool returns |
| Programme receipts (Muse-side) | The programme's folder under `~/workspace/programmes/<programme>/` (e.g. gate-run JSON saved per wave) |
| Realm binding receipts | The Realm programme's evidence folder, filed per pre-flight |

A receipt names the command or tool, the time, and the observed
result (exit code, counts, verdict). A receipt is evidence for
exactly what it observed — nothing adjacent, nothing inferred.

## Landing is evidence-guarded, in code

The same discipline is wired into the continuum itself: a node's
`LAND` transition requires an evidence ref that is non-empty
(machine, layer 1) **and** resolves in the ledger (driver,
layer 2). No resolving evidence, no landing — see
[Graph Phase Continuum](graph-phase-continuum.md).
