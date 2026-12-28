<!-- openwiki:v1 {"module":"console/server/src (3/6)","sourcesHash":"6b291610ead18d4ee54b7c949f55e4b6b134ca57a05b75ea4f55af84cc359e2c","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/actions.ts"]} -->
# console/server/src (3/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This slice of `console/server/src/actions.ts` builds read-time post-mortems, pattern clusters, API documentation, status pages, self-audits, voice briefings, and the first portion of the exported action registry.

## Interface

The only export visible is `Actions`, wrapped by `ownerOnlyByDefault`. Visible actions include `getShellPrefs`, `saveShellPrefs`, `listTasks`, `getRecentActivity`, `getTask`, `getSparklines`, `getTelemetry`, `getFleetHealth`, `getAnomalies`, `getDependencyGraph`, `getTaskAtTime`, `diffFleet`, `queryEntries`, `searchEntries`, `saveSearchFilter`, `listSearchFilters`, `deleteSearchFilter`, `createTask`, `commissionTask`, `recordCommissionPickup`, `recordEditEvent`, `postReply`, and the start of `logToolCall`. Internal helpers include `buildPostmortem`, `computePatternClusters`, `buildApiSurface`, `buildStatusPage`, `ensureSeededTemplates`, `computeSelfAudit`, `buildVoiceBriefingScript`, and `insertTaskWithThread`. The slice begins mid-function in block-start detection and ends inside `logToolCall`; behaviour outside those boundaries is not described here.

## Contracts

`isBlockEndEntry` only accepts `kind === "status"` entries and returns true when a wave transition or status override moves away from `"blocked"`. `buildPostmortem` pairs each block-start with the next block-end; unresolved blocks are ongoing only when derived status is `"blocked"`, otherwise closed at last activity, with durations floored to minutes and clamped at zero. Decisions are deduplicated by `sourceEntryId`/`resolutionEntryId` across decision-log rows, on-thread approval resolutions, and resolved approval rows. Pattern clusters require at least two affected tasks, cap excerpts at 25 per term, and sort by affected count, occurrence count, then term. Dashboard normalisers drop non-array input, unknown widgets, and non-positive or non-integer pinned IDs, deduplicating survivors. Template seeding checks the `libraryState` marker before inserting and uses `onConflictDoNothing`. Self-audit findings omit zero-count checks and cap each ID list at 100. `ownerOnlyByDefault` wraps every action not in `PEER_READABLE` (`getStatusPage`, `getSubscriptionFeed`, `getApiSurface`, `getEventSchema`, `getVendoredRegistries`, `getBridgeStatus`) with `requireOwnerPrincipal`. Missing tasks throw `"That task no longer exists."`; invalid timestamps and non-increasing diff ranges throw; `recordCommissionPickup` throws when no handoff exists or pickup already occurred; completing a tool call with `"running"` or on an already-completed entry throws.

## Connections

Handlers use `ctx.db` over `schema.tasks`, `schema.waves`, `schema.threadEntries`, `schema.evidence`, `schema.templates`, `schema.libraryState`, and `schema.searchFilters`. Helpers call `deriveStatus`, `computeLastActivity`, `parseWaveTransition`, `parseTaskStatusOverride`, `chainStateOf`, `computeVerification`, `redactSecrets`, `excerptOf`, `collectDoneClaims`, `verifyClaim`, `computeFleetDigest`-related types, and aggregate fetchers such as `fetchWaveAggregates` and `fetchEntryAggregates`. Shell preferences delegate to `planeGetShellPrefs` and `planeSaveShellPrefs` rather than the SQLite store. Writes go through `appendEntry`, `emitEvent`, `invalidateTask`, and `touchTask`.

## Review notes

Check string-prefix parsing in block detection, approval-resolution regex extraction, and gate-history substring matching, since entry wording changes silently alter results. Verify `buildApiSurface` argument documentation still mirrors live request schemas. When adding an action, confirm it is intentionally absent from `PEER_READABLE` or added there. Check redaction-before-truncation in `buildStatusPage`, SQL bucket arithmetic in `getSparklines` against its JavaScript counterpart, and that new self-audit checks update the finding enum, counting, and formatting together.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
