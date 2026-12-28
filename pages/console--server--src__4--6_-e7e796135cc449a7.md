<!-- openwiki:v1 {"module":"console/server/src (4/6)","sourcesHash":"a74a6fdd50c726f7ed8cf341cd9c60840450e017e2a5a7bef8252c4ca4e4c626","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/actions.ts"]} -->
# console/server/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` defines server actions for task threads, tool calls, waves, audit chains, backups, approvals, budgets, reporting, and related programme records.

## Interface

The fragment shows `defineAction` registrations; no external call sites are visible in this part.

- Tool calls and thread updates: `startToolCall`, `completeToolCall`, `heartbeatToolCall`, `logUpdate`. A preceding handler is truncated at the start of the fragment.
- Waves and task settings: `setWaveStatus`, `setTaskStatus`, `setSlaLimit`, `addWave`, `setUpliftedPrompt`, `listUserReplies`.
- Audit chain and portability: `seedProgrammes`, `initChain`, `verifyChain`, `exportReceipt`, `recordTrackerSync`, `exportSpaceData`, `backupSpaceData`, `listBackups`, `restoreBackup`.
- Status, alerts, and lanes: `getAlertRouting`, `getSeatStats`, `getSloStatus`, `getConditionalAlerts`, `dispatchLaneAction`, `getFleetDigest`, `recordDigest`.
- Approvals, budgets, and deletion: `raiseApproval`, `listApprovals`, `resolveApproval`, `setBudget`, `getBudgets`, `acknowledgeBudgetTrip`, `deleteTask`.
- Evidence, verification, and decisions: `attachEvidence`, `listEvidence`, `runVerification`, `recordDecision`, `listDecisions`, `runProbe`, `getProbeStatus`.
- Read models and subscriptions: `getStatusPage`, `getBridgeStatus`, `subscribe`, `listSubscriptions`, `unsubscribe`, `getSubscriptionFeed`.
- Analysis and configuration: `simulateScenario`, `generatePostmortem`, `recordPostmortem`, `minePatterns`, `saveDashboard`, `listDashboards`, `deleteDashboard`, `getProgrammePack`. The `getProgrammePack` handler is truncated at the end of the fragment.

## Contracts

- Requests use positive integer IDs and bounded strings, numbers, arrays, and enumerations defined with `z.object` schemas.
- Missing tasks, waves, approvals, budgets, subscriptions, backups, dashboards, entries, or evidence produce thrown `Error`s with action-specific messages.
- `startToolCall` creates a `tool_call` entry with `toolStatus: "running"`, `startedAt`, and `heartbeatAt`. `completeToolCall` requires the entry to belong to the task, have kind `tool_call`, and still be `running`; it also applies a conditional update on `toolStatus: "running"` before calling `resealFromEntry`.
- `heartbeatToolCall` requires a matching task, kind `tool_call`, and status `running`; otherwise it throws.
- `setWaveStatus` writes a status entry and emits events only when the status changes. A no-op update does not set `statusChangedAt` in the shown update object.
- `initChain` runs under `withChainLock`, returns the existing chain values when all four task chain fields are non-null, and otherwise computes a checkpoint from pre-existing entries before inserting a `chain_genesis` entry.
- `verifyChain` only reads task and entry rows and delegates to `computeVerification`. `exportReceipt` includes only entries with non-null `prevHash` and `entryHash` in `chainedEntries`.
- `resolveApproval` calls `requireOwnerPrincipal`, rejects already-resolved approvals, validates the chosen option, and atomically claims the row with a conditional update from `pending` before appending the ruling entry and decision row.
- `recordDecision` calls `requireOwnerPrincipal`; the stored `decidedBy` is the principal label, with a caller-supplied different value retained only in a `recorded as:` suffix.
- `setBudget` requires at least one merged non-null limit and uses `onConflictDoUpdate` on `schema.budgets.taskId` for first insertion.
- `acknowledgeBudgetTrip` throws unless `computeBudgetOut` returns state `tripped`.
- `restoreBackup` builds insert statements before executing them as one batch when at least one statement exists. It skips existing or tombstoned task IDs, skips colliding entry IDs, and adds evidence only when its entry was restored.
- `deleteTask` deletes rows from multiple task-scoped tables, inserts a `deletedTasks` tombstone, and rewrites stored snapshot payloads that contain the deleted task in parsed `tasks`, `waves`, `entries`, `searchFilters`, `trackerSyncs`, or `evidence` arrays.
- `attachEvidence` requires a non-empty URL or text value after trimming. `simulateScenario` requires `pauseDays + slipDays` to be greater than zero.

## Connections

Handlers use `ctx.db<​typeof schema>()` and query `schema.tasks`, `schema.waves`, `schema.threadEntries`, `schema.approvals`, `schema.budgets`, `schema.evidence`, `schema.decisions`, `schema.snapshots`, `schema.deletedTasks`, `schema.searchFilters`, `schema.subscriptions`, `schema.dashboards`, and `schema.probes`.

Shared helpers visible in this fragment include `appendEntry`, `assertTaskExists`, `touchTask`, `invalidateTask`, `emitEvent`, `resealFromEntry`, `sanitizeStructuredText`, `flattenNoteText`, `deriveStatus`, `computeVerification`, `computeCheckpoint`, `computeEntryHash`, `buildExportPayload`, `computeBudgetOut`, `computeSeatStats`, `computeSloStatus`, `computeConditionalAlerts`, `computeFleetDigest`, `computeFleetHealthRow`, `computeDependencyGraph`, `buildStatusPage`, `buildPostmortem`, and `computePatternClusters`.

## Review notes

- Check changes to `completeToolCall` and `resolveApproval` for preservation of both the pre-check and the conditional update; each shown path has two completion guards.
- Check `initChain`, `completeToolCall`, `verifyChain`, and `exportReceipt` together when hash inputs, genesis fields, or chain-head fields change.
- Check snapshot scrubbing in `deleteTask` against the payload shape produced by `buildExportPayload`; the scrubber only rewrites parseable JSON payloads.
- Check `restoreBackup` when entry, wave, evidence, filter, or task ID handling changes, because tasks, entries, and filters keep original IDs while colliding waves are inserted without their original ID.
- Several handlers filter rows in memory after selecting whole tables, including `listEvidence`, `listDecisions`, `listSubscriptions` without a task filter, `getBudgets`, `getSeatStats`, `getSloStatus`, and `minePatterns`; review query growth there.
- In the visible code, `requireOwnerPrincipal` is called by `resolveApproval` and `recordDecision`; reviewers should verify any expected principal checks for other handlers in the parts of the file not shown here.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
