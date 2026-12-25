<!-- openwiki:v1 {"module":"console/server/src (3/6)","sourcesHash":"07d27d1d1507d2a21e867d96fbeda5ca48daf68069b5df6d376b04baf8c1e070","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/actions.ts"]} -->
# console/server/src (3/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` builds derived read-models from task, wave, and thread data, defines data-only helpers for dashboards and templates, and opens the exported `Actions` map.

## Interface

The fragment exports `Actions`, wrapped by `ownerOnlyByDefault`. Visible actions are `getShellPrefs`, `saveShellPrefs`, `listTasks`, `getRecentActivity`, `getTask`, `getSparklines`, `getTelemetry`, `getFleetHealth`, `getAnomalies`, `getDependencyGraph`, `getTaskAtTime`, `diffFleet`, `queryEntries`, `searchEntries`, `saveSearchFilter`, `listSearchFilters`, `deleteSearchFilter`, `createTask`, `commissionTask`, `recordCommissionPickup`, `recordEditEvent`, `postReply`, and the start of `logToolCall`. Internal helpers include `buildPostmortem`, `computePatternClusters`, `buildApiSurface`, `buildStatusPage`, `ensureSeededTemplates`, `computeSelfAudit`, `formatSelfAuditBody`, `buildVoiceBriefingScript`, `insertTaskWithThread`, `normalizeDashboardWidgets`, `normalizePinnedTaskIds`, `toDashboardOut`, and `toTemplateOut`, plus Zod schemas for postmortem, pattern, dashboard, API-surface, pack, template, and self-audit outputs.

## Contracts

`ownerOnlyByDefault` wraps every action not listed in `PEER_READABLE` with `requireOwnerPrincipal(ctx, name)` before delegating to the original handler; `PEER_READABLE` contains `getStatusPage`, `getSubscriptionFeed`, `getApiSurface`, `getEventSchema`, `getVendoredRegistries`, and `getBridgeStatus`. `buildPostmortem` sorts waves by `position` and entries by `id`, derives task status through `deriveStatus`, closes a block at the next block-end status entry, measures an unclosed block to generation time only when the derived status is `blocked`, otherwise closes it at last activity, and dedupes approval-derived decisions by entry id. `computePatternClusters` scans only block-start entries and error tool calls, keeps at most 25 excerpts per term, and emits a cluster only when at least two distinct tasks match. `insertTaskWithThread` throws when the task insert returns no row and writes the prompt entry, wave rows, and optional uplift entry in one batch. `logToolCall`, in its visible completion path, rejects a missing, foreign, or non-`tool_call` entry, rejects `running` as a completion status, rejects non-running entries, and makes the update conditional on `toolStatus` still being `running`.

## Connections

Handlers read and write through `ctx.db` against `schema.tasks`, `schema.waves`, `schema.threadEntries`, `schema.evidence`, `schema.searchFilters`, `schema.templates`, and `schema.libraryState`. They call local helpers including `deriveStatus`, `computeLastActivity`, `parseWaveTransition`, `parseTaskStatusOverride`, `chainStateOf`, `computeVerification`, `excerptOf`, `redactSecrets`, `appendEntry`, `emitEvent`, `resealFromEntry`, `assertTaskExists`, and aggregate fetchers. Shell-preference actions call `planeGetShellPrefs` and `planeSaveShellPrefs` rather than the database path used by the other visible actions.

## Review notes

Check any change to `PEER_READABLE` or `ownerOnlyByDefault`, since that decides which actions bypass the inserted owner check. Check `getSparklines` SQL bucket arithmetic against the JavaScript bucketing it is compared with, because the handler itself computes bucket indexes in SQL. Check `buildStatusPage` ordering of `redactSecrets` before `truncateText` for blocked summaries. Check decision deduping in `buildPostmortem` across decision-log rows, status-entry resolutions, and resolved approval rows. Check `ensureSeededTemplates` for the `libraryState` marker and conflict-tolerant insert, since seeding is gated by that marker rather than by row count alone.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
