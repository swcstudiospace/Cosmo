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

`memory` and `lesson_mint` also wait for the operator, because what they save
reaches later sessions; this includes the writes of a review session, which
stays open until answered. `lead_brief` and `ult_ship_assess` ask first and run
only for a primary session, like the reads they compose.

## Restarts

Sessions are temporary processes. A crashed one is revived from its journal
after a backoff, with the options it was opened with; after five crashes in a row
it stays stopped until something calls it. At boot, sessions with unfinished work
resume with only the tools they were granted.

## Learning

Every primary turn is an episode in the learning continuum, so the existing
session review drafts lessons and forge proposals behind the forge's gates.
Every tenth primary turn a review session (tools: `memory`, `lesson_mint`; six
model calls) saves what will matter later. Two bounded note stores, `user` and
`memory`, are shown to the model as data, each entry labelled with the session
that wrote it; secrets and instruction-like text are refused.

## Between turns

- Schedules: a heartbeat (at least a minute apart) or a one-shot per session,
  each instant firing at most once.
- Goals: after each completed turn the model judges the goal and continues,
  waits or stops, within a turn budget.
- Curator: weekly, opens the forge's retire gate for artefacts that measure
  badly or have gone unused for 90 days; only the operator retires.
- Compaction: past 40,000 bytes the older transcript is summarised; the latest
  input is never dropped.

## Delegation and search

`delegate` runs a task in a child session and returns its reply: two levels deep,
four per parent, never more tools than the parent and never `memory` or
`lesson_mint`. `session_search` finds past
inputs, replies and summaries. Idle sessions stop after ten minutes and are
revived by the next call.

## Operator surface

Behind the operator token: `POST /agent/sessions`, `GET /agent/sessions[/:id]`,
`GET .../:id/transcript`, `POST .../:id/input`,
`POST .../:id/approvals/:call_id`, `POST .../:id/cancel`, and the console page
`/console/agents`. Schedules and goals: `GET|POST /agent/schedules`,
`DELETE /agent/schedules/:id`, `POST .../:id/pause|resume`, and
`PUT|GET|DELETE /agent/sessions/:id/goal`.

## Configuration (`:cosmo_host`)

`:agent_provider`, `:agent_tools`, `:agent_backoff_ms`, `:agent_revive_ms`,
`:agent_muse_window_ms` (default 30 minutes), `:agent_muse_poll_ms`,
`:agent_learning`, `:agent_review_every` (10), `:agent_compact_bytes`,
`:agent_idle_stop_ms`.
