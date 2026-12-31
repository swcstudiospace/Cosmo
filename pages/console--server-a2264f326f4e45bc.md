<!-- openwiki:v1 {"module":"console/server","sourcesHash":"e2953be69bad3777273064c79a0768aa235006f1446cd6a656fdbc1539b8f174","sourceSha":"437250e83ae5737485b9ade2fd42c9ac6a042d09","sources":["console/server/src/logic.ts","console/server/src/plane.ts","console/server/src/redact.ts","console/server/src/schema.ts"]} -->
# console/server

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the console server's data definitions, pure read-model logic, secret redaction, and external data-plane access.

## Interface

`console/server/src/logic.ts` exports `WaveStatusLike`, `TaskStatusLike`, `EntryAggregate`, `WaveAggregate`, `ToolCallStatsLike`, and the functions `parseWaveTransition`, `waveTransitionMatches`, `flattenNoteText`, `sanitizeStructuredText`, `parseTaskStatusOverride`, `claimWindowStart`, `findEnteredStatuses`, `buildEnteredStatusSteps`, `emptyEntryAggregate`, `toolCallStatsFromAggregate`, `lastActivityFromAggregate`, `emptyWaveAggregate`, `deriveStatusFromWaveAggregate`, and `sparklineBuckets`. Within the shown code, `claimWindowStart` calls the two wave parsers/matchers, `sanitizeStructuredText` calls `flattenNoteText`, and `buildEnteredStatusSteps` is paired with `findEnteredStatuses` via caller-supplied `replay` callbacks; no external caller code is shown.

`console/server/src/plane.ts` exports `ShellPrefsRecord`, `PlaneResult<​T>`, `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish`; `bendsql`, `esc`, and the environment getters are module-local. `planeSaveShellPrefs` calls `bendsql` then `planePublish`.

`console/server/src/redact.ts` exports only `redactSecrets`; all patterns and helpers are module-local.

`console/server/src/schema.ts` exports Drizzle table objects including `tasks`, `waves`, `threadEntries`, `busEvents`, `deadLetters`, `consumers`, `consumerRules`, `approvals`, `budgets`, `decisions`, `probes`, `dashboards`, `templates`, `snapshots`, `searchFilters`, `subscriptions`, `evidence`, snapshot/record tables for swarm, CI, lane, uplift, dataplane, realm, core, repo, issue, herdr, terminal, and bridge data, plus `hitlCards`, `waitingReasons`, `notifications`, `anchorAttempts`, `outbox`, and single-row preference/status tables; it also exports record types and the `BUS_EVENT_TYPES`, `SUBSTRATE_EVENT_KINDS`, `DATAPLANE_STORE_KEYS`, `DATAPLANE_STATES`, `REALM_STATES`, and `CORE_ORDER_STATES` constants. No code calling these tables is shown.

## Contracts

In `console/server/src/logic.ts`, `parseWaveTransition` returns `null` on no match or non-finite position, prefers the `[#id]` form anchored at end of body, and otherwise falls back to a legacy end-anchored form with `waveId: null`. `waveTransitionMatches` compares by `waveId` when non-null, else by `position`. `parseTaskStatusOverride` only recognises the canonical phrases at the start of the trimmed body and only returns overrides in `waiting|running|blocked|done`. `claimWindowStart` ignores entries with `id >= cutoff`, returns the highest matching non-`done` transition id if any, else the earliest `prompt` entry id, else the earliest entry id, else `0`. `findEnteredStatuses` records an entry only when `after` differs from `before` for `blocked`/`done`; `buildEnteredStatusSteps` sorts by id, filters `kind === "status"` and `from <​ createdAt <​= to`, and calls `replay(e.id - 1, …)` and `replay(e.id, …)`. `deriveStatusFromWaveAggregate` gives an override precedence, then all-done, blocked, running, and waiting. `sparklineBuckets` returns `hasData: false` for fewer than two calls or non-positive span, and clamps the last bucket index. `toolCallStatsFromAggregate` returns null average/maximum when `durationCount` is `0`.

In `console/server/src/plane.ts`, every public function returns `PlaneResult` and maps HTTP failure, Databend `error`, non-`Succeeded` state, exceptions, NATS socket/protocol errors, unexpected replies, oversized frames, and timeouts to `{plane: "down"}`. `planePublish` returns live only on a PubAck with `stream === "HARNESS"`, integer `seq`, and no `error`, within a 5-second deadline. `planeGetShellPrefs` returns live `null` when no row exists.

In `console/server/src/redact.ts`, `redactSecrets` applies whole-pattern replacements first, then bearer, spaced-value, assignment, prose, and named-word replacements, each substituting `[redacted]` while preserving trailing punctuation in some prose cases.

In `console/server/src/schema.ts`, constraints actually declared are primary keys, `notNull`, defaults, enums, and unique constraints/indexes such as `budgets.taskId`, `consumers.name`, `toolStatus.toolKey`, `substrateLinks.taskId`, and nullable `requestId` unique indexes on terminal/bridge action requests.

## Connections

`console/server/src/logic.ts` and `console/server/src/redact.ts` show no imports. `console/server/src/plane.ts` uses `process.env` (`DATABEND_HTTP_URL`, `DATABEND_USER`, `DATABEND_PASSWORD`, `NATS_URL`, `NATS_TOKEN`), global `fetch` with `AbortSignal.timeout`, `Buffer`, dynamic `import("net")`, and `crypto.randomUUID`, speaking HTTP to Databend and raw TCP to NATS. `console/server/src/schema.ts` depends only on `drizzle-orm/sqlite-core`.

## Review notes

When changing `console/server/src/logic.ts`, check that parser regexes, `sanitizeStructuredText` substitutions, and the canonical writer formats implied by the parsers stay in agreement, and that aggregate inputs remain coherent (for example `blocked > 0` with null `firstBlockedPosition` reaches the `"?"` fallback).

When changing `console/server/src/plane.ts`, check the hand-built SQL interpolation and `esc` handling, the non-transactional delete-then-insert sequence in `planeSaveShellPrefs`, that `planePublish`'s buffering and `MAX_NATS_BYTES` limits still bound all branches, and that a publish failure still downgrades an otherwise successful save.

When changing `console/server/src/redact.ts`, check pattern ordering, the prose allow-lists in `redactProseValue`/`redactBearerValue`/`redactNamedWord`, and that new credential shapes are matched by an early pattern rather than falling through unredacted.

When changing `console/server/src/schema.ts`, check enum additions against the string unions in `console/server/src/logic.ts`, JSON `$type` shapes against their record types, and that new unique/index declarations match the idempotency the surrounding table definitions assume.

<!-- openwiki:generated -->

## Used by

- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/logic.ts`
- `console/server/src/plane.ts`
- `console/server/src/redact.ts`
- `console/server/src/schema.ts`
