<!-- openwiki:v1 {"module":"console/server/src (5/6)","sourcesHash":"a9e4edc7f6db87cfcfa94affa031463b14aab59530354558a3e54608e608cdfe","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/actions.ts","console/server/src/logic.ts","console/server/src/plane.ts"]} -->
# console/server/src (5/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides the tail of the console server actions for templates, event-bus, external snapshots, and planning, plus pure read-model helpers and a Databend/NATS data plane.

## Interface

In `console/server/src/actions.ts` (visible tail only), `defineAction` entries include `saveTemplate`, `listTemplates`, `deleteTemplate`, `runSelfAudit`, `getVoiceBriefingScript`, `readEvents`, `getEventSchema`, `getBusStats`, `recordTransportStatus`, `getTransportStatus`, `recordToolStatus`, `getToolStatus`, `requestToolRefresh`, `recordSlashLibrary`, `getSlashLibrary`, `getVendoredRegistries`, `recordSwarmSnapshot`, `getSwarmStatus`, `linkTaskSwarm`, `unlinkTaskSwarm`, `listSwarmLinks`, `linkTaskSubstrate`, `unlinkTaskSubstrate`, `listSubstrateLinks`, `recordSubstrateEvent`, `getSubstrateEvents`, `recordLaneSnapshot`, `getLaneStatus`, `getDeadLetters`, `retryDeadLetter`, `registerConsumer`, `listConsumers`, `setConsumerEnabled`, `runConsumers`, `createConsumerRule`, `listConsumerRules`, `deleteConsumerRule`, `setConsumerRuleEnabled`, `getBusHealth`, `getApiSurface`, `recordUpliftGraph`, `getUpliftGraph`, `listUpliftSessions`, `recordCiSnapshot`, `getCiStatus`, `recordRepoTree`, `recordRepoFile`, `getRepoTree`, `getRepoFile`, `requestTerminalCommand`, `recordTerminalResult`, `listTerminalRequests`, `renameTask`, `recordPlannerAction`, `recordIssueTree`, and `getIssueTree`. A preceding partial handler returns a `pack` containing waves, decisions, evidence, and audit-chain verification.

`console/server/src/logic.ts` exports `parseWaveTransition`, `waveTransitionMatches`, `flattenNoteText`, `sanitizeStructuredText`, `parseTaskStatusOverride`, `claimWindowStart`, `findEnteredStatuses`, `buildEnteredStatusSteps`, `emptyEntryAggregate`, `toolCallStatsFromAggregate`, `lastActivityFromAggregate`, `emptyWaveAggregate`, `deriveStatusFromWaveAggregate`, `sparklineBuckets`, and aggregate/status types.

`console/server/src/plane.ts` exports `ShellPrefsRecord`, `PlaneResult`, `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish`.

## Contracts

Handlers validate with Zod schemas, throw `Error` for missing tasks/templates/dead letters/rules/consumers, duplicate template or consumer names, unregistered tool/event types, invalid planner moves, and oversize inputs. `recordRepoFile` rejects content over `REPO_FILE_MAX_BYTES`; `recordUpliftGraph` rejects snapshots with neither nodes nor waves; `recordIssueTree` rejects over 500 nodes.

Empty snapshot stores return `recorded: false` or empty lists rather than fabricated rows in `getTransportStatus`, `getSlashLibrary`, `getRepoTree`, `getRepoFile`, `getIssueTree`, `getUpliftGraph`, and swarm/lane status getters. `getToolStatus` maps missing checks to `unknown`, and stale checks to effective `unknown` with a stale suffix based on TTL.

`readEvents` fetches `limit + 1` rows to compute `hasMore` and `nextCursor`. `runConsumers` advances consumer and rule cursors only conditionally on the cursor read at run start; disabled consumers/rules are skipped. `recordTerminalResult` completes only rows still `queued`, with the status predicate inside the update. `linkTaskSwarm` relies on conflict handling for duplicate pairs; substrate links keep one row per task.

In `console/server/src/logic.ts`, `parseWaveTransition` anchors transitions to end-of-body, prefers wave id over position in `waveTransitionMatches`, `parseTaskStatusOverride` requires the phrase at body start, and `sanitizeStructuredText` flattens control characters, rewrites `→` and `[#`, and inserts a zero-width space in `task status`.

In `console/server/src/plane.ts`, functions return `{plane: "live"}` or `{plane: "down", error}`. `planePublish` succeeds only on a JetStream PubAck for stream `HARNESS` with integer `seq`; timeout, socket close/error, oversize, or unexpected protocol lines return `down`.

## Connections

`console/server/src/actions.ts` uses `ctx.db<​typeof schema>`, `ctx.invalidateQueries`, and helpers visible in the fragment including `appendEntry`, `appendRuleNote`, `appendBusEvent`, `emitEvent`, `invalidateTask`, `ensureSeededTemplates`, `ensureSeededConsumers`, `computeSelfAudit`, `computeFleetDigest`, `computeVerification`, `computeBusHealth`, `buildApiSurface`, `flattenNoteText`, and `requireOwnerPrincipal`.

`console/server/src/plane.ts` uses `fetch` to Databend at `DATABEND_HTTP_URL` with `DATABEND_USER`/`DATABEND_PASSWORD`, and a raw `net` socket to `NATS_URL` with optional `NATS_TOKEN`.

## Review notes

Check cursor-conditional updates and pagination in bus consumers/rules, `flattenNoteText` on system-authored note bodies, anchored parsers and claim-window fallbacks in `console/server/src/logic.ts`, and single-row upserts (`id: 1`) for transport/slash/tool-refresh state. In `console/server/src/plane.ts`, check SQL escaping in `esc`, the sequential delete-then-insert in `planeSaveShellPrefs`, and that a publish failure returns `down` after the warehouse write has already succeeded.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
- `console/server/src/logic.ts`
- `console/server/src/plane.ts`
