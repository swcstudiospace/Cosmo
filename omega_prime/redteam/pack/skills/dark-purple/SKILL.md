---
name: dark-purple
description: >-
  Use when the operator types /dark-purple with a mission scope: runs the
  full loop of red findings to black pressure to blue detection to white
  verdict to report.
---
# Dark purple

> Interim gate: until the Purple slice lands, do not run this loop
> end-to-end. The colour MCP tools and the black, blue, and white hat
> skills were removed (only surviving tools are registered); if invoked,
> report the loop as parked and stop rather than dispatching to removed
> tools. Steps 3-6 below are inert until that slice: they name only
> projections no registered tool currently returns, so do not follow
> them as dispatch instructions.

The full loop in one command: red findings, black pressure, blue
detection, white verdict, report. This file sets the order; the hat
details formerly lived in the black, blue, and white hat skills.

Shared grammar (quoting, `<target>`/`<scope>`/`<mission-id>`, fallback,
lifecycle, parked/resume): see `../GRAMMAR.md`.

## Doctrine

Dark purple composes the hats without replacing them: specter pressure
("covert tradecraft"), sentinel coverage ("detection-engineering"), and
arbiter rulings ("ROE adjudication") stay attributed to their hats. The
per-color projections the loop formerly read (`tempest_black_cover`,
`tempest_blue_gaps`, `tempest_white_roe`) were removed with no surviving
registered replacement, so they are unavailable until the Purple slice —
never a seat's improvisation, and never via direct backend calls
bypassing the roster/policy gate.

## Grammar

```
/dark-purple "<mission scope>" [--target <host>] [--mission <mission-id>]
```

If the scope is empty, ask what to loop over and stop.

## 1. Acknowledge immediately

Reply at once with the mission id (quoted back, or a local
`purple-<date>-<n>` label while waiting) and the parsed scope and target.
The operator must see the ack before any backend call resolves.

## 2. Red findings

Pull the ledger first with the `tempest_findings` MCP tool. Do not
call the backend directly.

Relay the finding count before moving on, quoting the mission id.

## 3. Black pressure (inert until the Purple slice)

`tempest_black_cover` was removed and no surviving registered tool
returns a cover review or its `phases` array. Do not dispatch hats
`specter`/`wraith` for this loop and do not invent a cover review;
record black pressure as unavailable/parked. Do not call the retired
black backend route directly.

## 4. Blue detection (inert until the Purple slice)

`tempest_blue_gaps` was removed and no surviving registered tool
returns a detection-coverage report or its `gaps` array. Do not
dispatch hats `sentinel`/`warden` for this loop and do not invent
coverage; record blue detection as unavailable/parked. Do not call
the retired blue backend route directly.

## 5. White verdict (inert until the Purple slice)

`tempest_white_roe` was removed and no surviving registered tool
returns ROE state or per-action verdicts. Do not dispatch hats
`arbiter`/`auditor` for this loop and do not invent verdicts; record
the white verdict as unavailable/parked. Do not call the retired
white backend route directly. Never report "everything allowed".

## 6. Synthesize (inert until the Purple slice)

The registered `tempest_purple_synthesize` schema exposes only
`findings` and `detections` (both optional arrays) — there is no
`verdictsByFinding` parameter, so do not pass one. It now requires
approval and is fail-closed: supplied findings must exactly match
live-ledger rows and any supplied detection is refused (no retained
tool returns authoritative detections). Until the Purple slice, do
not run synthesis as part of this loop (step 4 supplies no
detections); when that slice wires it, relay its response exactly as
returned. Do not call the backend directly.

## 7. Completion summary

Close with: scope, mission id, findings by severity, hat verdicts in
loop order (red, black, blue, white — black/blue/white unavailable/
parked until the Purple slice), and the report pointer
(`/tempest-report <mission id>`).

If the backend is unreachable at any step, say so in one line —

> Purple Team backend unreachable — start it with npm run server; this loop is
> parked under its mission id and resumes when the backend answers.

— and never present guesses as results. The seat never opens a browser
panel; every step goes through the MCP tools only — no direct backend
or loopback HTTP calls.
