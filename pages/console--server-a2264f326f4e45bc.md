<!-- openwiki:v1 {"module":"console/server","sourcesHash":"40158273ee968bd936c80d84f157eb713658c7705b6dc55c65bc26c08dbbb53f","sourceSha":"d6aa3a1a6f326e665346b74166a2aa0b5ebcab4a","sources":["console/server/src/logic.ts","console/server/src/plane.ts","console/server/src/redact.ts","console/server/src/schema.ts"]} -->
# console/server

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the console server's pure read-model logic, external data-plane access, secret redaction, and SQLite table schemas.

## Interface

`console/server/src/logic.ts` exports the status types `WaveStatusLike` and `TaskStatusLike`, the aggregate types `EntryAggregate`, `ToolCallStatsLike`, and `WaveAggregate`, and the functions `parseWaveTransition`, `waveTransitionMatches`, `flattenNoteText`, `sanitizeStructuredText`, `parseTaskStatusOverride`, `claimWindowStart`, `findEnteredStatuses`, `buildEnteredStatusSteps`, `emptyEntryAggregate`, `toolCallStatsFromAggregate`, `lastActivityFromAggregate`, `emptyWaveAggregate`, `deriveStatusFromWaveAggregate`, and `sparklineBuckets`. No call sites for these functions appear in the given sources.

`console/server/src/plane.ts` exports `ShellPrefsRecord`, the discriminated `PlaneResult<​T>`, `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish`. `planeSaveShellPrefs` calls `planePublish` internally; other callers are not shown.

`console/server/src/redact.ts` exports only `redactSecrets`.

`console/server/src/schema.ts` exports Drizzle table objects including `tasks`, `waves`, `threadEntries`, `approvals`, `budgets`, `decisions`, `busEvents`, `deadLetters`, `consumers`, `consumerRules`, `outbox`, `hitlCards`, `notifications`, and snapshot, status, and request tables for external systems, plus associated record types and the constant arrays `BUS_EVENT_TYPES`, `SUBSTRATE_EVENT_KINDS`, `DATAPLANE_STORE_KEYS`, `DATAPLANE_STATES`, `REALM_STATES`, and `CORE_ORDER_STATES`. Consumers of the tables are not shown.

## Contracts

`parseWaveTransition` returns `null` unless the body ends with `Wave <​position> — <​title> [#<​id>]​: <​from> → <​to>` or the legacy form without `[#id]`; a non-finite position also returns `null`. `waveTransitionMatches` compares `waveId` when non-null and otherwise compares `position`. `flattenNoteText` replaces runs of U+0000–U+001F and U+007F with a space. `sanitizeStructuredText` additionally replaces `→` with `->`, `[#` with `[ #`, and case-insensitive `task status` with `task\u200b status`. `parseTaskStatusOverride` inspects only the start of the trimmed body, recognises `Task status back to wave-derived` and `Task status set to` followed by `waiting`, `running`, `blocked`, or `done`, and otherwise returns `isOverrideEntry: false` with a null override.

`claimWindowStart` ignores entries with `id >= cutoff`, takes the largest id among matching status transitions whose `to` is not `done`, and otherwise falls back to the smallest `prompt` entry id before the cutoff, then the earliest entry id, then `0`. `buildEnteredStatusSteps` sorts by entry id, keeps `status` entries with `createdAt` after `from` and at or before `to`, and calls `replay(e.id - 1, …)` and `replay(e.id, …)`. `findEnteredStatuses` records an entry only when `after` is `blocked` or `done` and `before` is not. `toolCallStatsFromAggregate` returns null average and maximum when `durationCount` is `0`. `deriveStatusFromWaveAggregate` gives a non-null override precedence, then all-waves-done, then blocked, then running, then waiting. `sparklineBuckets` returns zero-filled arrays with `hasData: false` for fewer than two calls or a non-positive time span, and clamps the final bucket index.

In `console/server/src/plane.ts`, `bendsql` returns `{ plane: "down" }` on a non-OK HTTP response, a response `error`, a `state` other than `Succeeded`, an exception, or the 8-second fetch timeout. `planeGetShellPrefs` returns a null value when no row exists. `planeSaveShellPrefs` issues a `DELETE` before its `INSERT`, truncates `navWidth` toward zero, escapes backslashes and single quotes in `actor` and `lastView`, and returns the publish result when publishing fails after the insert. `planePublish` applies a 5-second deadline and a 64 KiB buffer limit, and returns live only for a JSON acknowledgement with `stream` equal to `HARNESS`, an integer `seq`, and no `error`.

`redactSecrets` applies whole-token patterns first, then bearer, spaced-value, assignment, prose, and named-word replacements in that fixed order.

In `console/server/src/schema.ts`, uniqueness is declared on `budgets.taskId`, `consumers.name`, `toolStatus.toolKey`, and `substrateLinks.taskId`, with unique indexes on `requestId` in `terminalInputRequests` and `bridgeActionRequests`.

## Connections

`console/server/src/logic.ts` and `console/server/src/redact.ts` import nothing in the given sources. `console/server/src/plane.ts` reads `DATABEND_HTTP_URL`, `DATABEND_USER`, `DATABEND_PASSWORD`, `NATS_URL`, and `NATS_TOKEN` from `process.env`, and uses global `fetch`, `Buffer`, `AbortSignal.timeout`, `crypto.randomUUID`, and a dynamic `net` import. `console/server/src/schema.ts` imports `index`, `integer`, `real`, `sqliteTable`, `text`, and `uniqueIndex` from `drizzle-orm/sqlite-core`.

## Review notes

When changing `console/server/src/logic.ts`, check the end-of-body anchors, the id-versus-position match, the cutoff and `e.id - 1` boundaries, and that sanitiser replacements still break every phrase the parsers accept. When changing aggregate helpers, check null timestamps, zero duration counts, and status precedence.

When changing `console/server/src/plane.ts`, check SQL escaping order, the delete-then-insert sequence, and every path that converts a failure into `plane: "down"`, including a publish failure after a successful insert.

When changing `console/server/src/redact.ts`, check replacement order and the allow-list helpers, since earlier replacements change what later patterns can match. When changing `console/server/src/schema.ts`, check enum values against the string unions in `console/server/src/logic.ts` and preserve declared defaults, nullability, and unique indexes.

<!-- openwiki:generated -->

## Used by

- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/logic.ts`
- `console/server/src/plane.ts`
- `console/server/src/redact.ts`
- `console/server/src/schema.ts`
