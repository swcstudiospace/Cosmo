<!-- openwiki:v1 {"module":"console/server/src (5/6)","sourcesHash":"ff2efcda55625047e9dfed53b415e63ce70074889994903a75301e08196f5587","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/actions.ts","console/server/src/logic.ts","console/server/src/plane.ts"]} -->
# console/server/src (5/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines server actions for programme records, event-bus operations, recorded external snapshots, and links, plus pure status-parsing helpers and a Databend/NATS data-plane client.

## Interface

Only part 5 of `console/server/src/actions.ts` is shown, so nothing is claimed about its earlier parts. That part exports, via `defineAction`, template actions `saveTemplate`, `listTemplates`, `deleteTemplate`; audit and briefing actions `runSelfAudit`, `getVoiceBriefingScript`; bus actions `readEvents`, `getEventSchema`, `getBusStats`, `getDeadLetters`, `retryDeadLetter`, `registerConsumer`, `listConsumers`, `setConsumerEnabled`, `runConsumers`, `createConsumerRule`, `listConsumerRules`, `deleteConsumerRule`, `setConsumerRuleEnabled`, `getBusHealth`, `getApiSurface`; recorded-state actions `recordTransportStatus`, `getTransportStatus`, `recordToolStatus`, `getToolStatus`, `requestToolRefresh`, `recordSlashLibrary`, `getSlashLibrary`, `getVendoredRegistries`; swarm, substrate, and lane actions `recordSwarmSnapshot`, `getSwarmStatus`, `linkTaskSwarm`, `unlinkTaskSwarm`, `listSwarmLinks`, `linkTaskSubstrate`, `unlinkTaskSubstrate`, `listSubstrateLinks`, `recordSubstrateEvent`, `getSubstrateEvents`, `recordLaneSnapshot`, `getLaneStatus`; and `recordUpliftGraph`, `getUpliftGraph`, `listUpliftSessions`, `recordCiSnapshot`, `getCiStatus`, `recordRepoTree`, `recordRepoFile`, `getRepoTree`, `getRepoFile`, `requestTerminalCommand`, `recordTerminalResult`, `listTerminalRequests`, `renameTask`, `recordPlannerAction`, `recordIssueTree`, `getIssueTree`.

`console/server/src/logic.ts` exports pure helpers including `parseWaveTransition`, `waveTransitionMatches`, `claimWindowStart`, `flattenNoteText`, `sanitizeStructuredText`, `parseTaskStatusOverride`, `findEnteredStatuses`, `buildEnteredStatusSteps`, `toolCallStatsFromAggregate`, `lastActivityFromAggregate`, `deriveStatusFromWaveAggregate`, and `sparklineBuckets`.

`console/server/src/plane.ts` exports `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish`, returning `PlaneResult<​T>` as `{plane:"live",value}` or `{plane:"down",error}`.

## Contracts

In `console/server/src/actions.ts`, handlers validate identifiers through their Zod request schemas and throw `Error` when referenced tasks, templates, consumers, rules, dead letters, or terminal requests are absent. Duplicate template and consumer names are rejected before insertion. Unknown tool keys, subscription types, and dead-letter event types are rejected against the shown registries.

Several stores are append-only in the shown code: swarm, lane, CI, repo-tree, uplift, and issue-tree snapshots insert new rows, while reads select the latest row by descending or ascending `id` ordering. Transport status, slash library, tool refresh requests, repo files, and substrate task links use singleton or keyed replacement. `getToolStatus` maps expired checks to `effectiveStatus:"unknown"` using `ttlSeconds`, defaulting to `TOOL_STATUS_TTL_SECONDS`.

`runConsumers` advances consumer and rule cursors only through conditional updates matching the cursor read at the start; a failed conditional consumer update zeroes that consumer's reported `processed`. `recordTerminalResult` only updates rows still `queued`; `recordRepoFile` rejects content over `REPO_FILE_MAX_BYTES`; `recordUpliftGraph` requires a non-empty node or wave list; `recordIssueTree` rejects trees over 500 nodes.

In `console/server/src/logic.ts`, `parseWaveTransition` requires its transition segment at the end of the body, `parseTaskStatusOverride` requires its phrase at the start, and `claimWindowStart` falls back to the first `prompt` entry, then the earliest entry, when no qualifying transition exists.

In `console/server/src/plane.ts`, `bendsql` returns `down` for non-OK HTTP responses, Databend error/state values, exceptions, and timeout. `planePublish` returns `live` only for a PubAck naming stream `HARNESS` with an integer sequence and no error.

## Connections

`console/server/src/actions.ts` uses `ctx.db<​typeof schema>()`, `ctx.invalidateQueries`, and the shown helpers `appendEntry`, `invalidateTask`, `appendBusEvent`, `emitEvent`, `appendRuleNote`, `computeSelfAudit`, `computeFleetDigest`, `computeBusHealth`, `buildApiSurface`, and `flattenNoteText`. It reads and writes `schema` tables for tasks, waves, templates, bus events, consumers, rules, snapshots, links, files, and terminal requests.

`console/server/src/plane.ts` uses `fetch` against `DATABEND_HTTP_URL`, a dynamically imported `net` socket against `NATS_URL`, and environment-provided credentials.

## Review notes

Check any change for cursor regressions in `readEvents` and `runConsumers`, accidental replacement of append-only snapshot rows, stale-status presentation in `getToolStatus`, note side effects when optional `taskId` arguments are supplied, and mismatches between Zod responses and mapper outputs. In `console/server/src/plane.ts`, check that `planeSaveShellPrefs` still reports publish failure as `down` after its delete and insert have already run, and that string escaping in `esc` remains applied to every interpolated value.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
- `console/server/src/logic.ts`
- `console/server/src/plane.ts`
