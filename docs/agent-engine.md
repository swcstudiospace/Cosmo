# Agent engine

`CosmoHost.Agent` runs agent sessions on the host. The proved turn kernel
(`kernel/docs/PROTOCOL.md`, served by the Rust twin) decides what each turn does
next; the session process only carries its effects out, in order.

## Turns are continuum nodes

Each turn is a node `turn-<n>` on graph `agent-<session>`: proposed and
activated when it opens, gated while a call waits for approval, held while the
journal or the model is unavailable, landed with a receipt when it completes.
Rows are journalled before the kernel is told they are durable.

## Model

Muse is the only backend. One model request is one bridge dispatch; at most three
are in flight. A refusal for capacity (in-flight or hourly bound) holds the turn
and retries with backoff — with the bridge's hourly bound, expect long turns to
pace themselves rather than fail.

## Tools and approvals

The built-in tools wrap the served kept tools plus `skill_read`. Read tools run
unasked; execute and external tools wait for the operator, who answers through
the API or the console. Nothing approves itself.

## Restarts

Sessions are temporary processes. A crashed one is revived from its journal
after a backoff, with the options it was opened with; after five crashes in a row
it stays stopped until something calls it. At boot, sessions with unfinished work
resume with only the tools they were granted.

## Operator surface

Behind the operator token: `POST /agent/sessions`, `GET /agent/sessions[/:id]`,
`GET .../:id/transcript`, `POST .../:id/input`,
`POST .../:id/approvals/:call_id`, `POST .../:id/cancel`, and the console page
`/console/agents`.

## Configuration (`:cosmo_host`)

`:agent_provider`, `:agent_tools`, `:agent_backoff_ms`, `:agent_revive_ms`,
`:agent_muse_window_ms` (default 30 minutes), `:agent_muse_poll_ms`.
