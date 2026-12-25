<!-- openwiki:v1 {"module":"console/server/src (4/6)","sourcesHash":"6575db82bfbd55ba8848da23c96202b6ac89ba9f4e119d00476ac0f4a86a252b","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/actions.ts"]} -->
# console/server/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` defines server actions for task threads, tool calls, waves, audit chains, backups, approvals, budgets, and derived fleet reporting.

## Interface

All entries are registered with `defineAction`, taking a Zod `request` schema, a Zod `response` schema, and an `handler(ctx, args)`.

Tool-call and thread actions: `startToolCall`, `completeToolCall`, `heartbeatToolCall`, `logUpdate`, `listUserReplies`, `attachEvidence`, `listEvidence`. Status and planning actions: `setWaveStatus`, `setTaskStatus`, `setSlaLimit`, `addWave`, `setUpliftedPrompt`.

Audit-chain actions: `initChain`, `verifyChain`, `exportReceipt`. Data-portability actions: `seedProgrammes`, `exportSpaceData`, `backupSpaceData`, `listBackups`, `restoreBackup`, `deleteTask`.

Reporting and coordination actions: `recordTrackerSync`, `getAlertRouting`, `getSeatStats`, `getSloStatus`, `getConditionalAlerts`, `dispatchLaneAction`, `raiseApproval`, `listApprovals`, `resolveApproval`, `simulateScenario`, `setBudget`, `getBudgets`, `acknowledgeBudgetTrip`, `getFleetDigest`, `recordDigest`, `runVerification`, `recordDecision`, `listDecisions`, `runProbe`, `getProbeStatus`, `getStatusPage`, `getBridgeStatus`, `subscribe`, `listSubscriptions`, `unsubscribe`, `getSubscriptionFeed`, `generatePostmortem`, `recordPostmortem`, `minePatterns`, `saveDashboard`, `listDashboards`, `deleteDashboard`, `getProgrammePack`. No caller of these actions is shown in this excerpt, and the `getProgrammePack` handler is truncated.

## Contracts

IDs are positive integers; most text fields are trimmed with explicit length limits enforced by the request schemas.

`completeToolCall` requires the entry to exist, belong to the given task, have `kind: "tool_call"`, and have `toolStatus: "running"`; it then performs a conditional update with `toolStatus: "running"` in the `where` clause, throws if no row is returned, calls `resealFromEntry`, and emits `call.completed`. `heartbeatToolCall` throws unless the entry matches the task, kind, and running state. `startToolCall` stores `seat`, `sessionId`, and `model` as given or as `null`.

`setWaveStatus` always updates the wave row, but only advances `statusChangedAt`, appends a `status` entry, and emits events when the status actually changes; on a no-op it only calls `touchTask`. The appended body interpolates `sanitizeStructuredText(before.title)`. `setTaskStatus` always updates `statusOverride` and appends a `status` entry whose body begins with the generated status token and appends `sanitizeStructuredText(args.note)`; transition and block events fire only when the override value changes.

`initChain` runs inside `withChainLock`; if all four chain fields on the task are non-null it returns them unchanged, otherwise it computes a checkpoint over existing entries, inserts a `chain_genesis` entry, and batch-updates that entry and the task head. `verifyChain` and `exportReceipt` only read and compute.

`restoreBackup` parses the stored payload through `exportPayload.safeParse(normalizeExportJson(...))` and throws a single unreadable-data error on failure. It builds all inserts before executing them as one `db.batch`, skips tasks whose IDs already exist or appear in `deletedTasks`, restores waves under a fresh ID on ID collision, skips entries on ID collision, restores evidence only for entries restored in the same run, and recomputes chain verification for restored chained tasks into `warnings`. `deleteTask` batch-deletes rows across per-task tables, inserts a `deletedTasks` tombstone with `onConflictDoNothing`, and rewrites parseable snapshot payloads to remove that task's tasks, waves, entries, filters, tracker syncs, and evidence.

`resolveApproval` and `recordDecision` call `requireOwnerPrincipal`; `resolveApproval` conditionally claims a `pending` approval before appending its ruling entry and decision row. `setBudget` throws when no limit is supplied and when the merged result has all three limits `null`, and inserts with `onConflictDoUpdate` on `budgets.taskId`. `seedProgrammes` always returns `seeded: false` with the current task count.

## Connections

Handlers use `ctx.db<​typeof schema>()` over tables including `tasks`, `waves`, `threadEntries`, `approvals`, `budgets`, `snapshots`, `deletedTasks`, `evidence`, `decisions`, `probes`, `subscriptions`, and `dashboards`; `deleteTask` additionally deletes from `subscriptions`, `searchFilters`, `swarmLinks`, `substrateLinks`, `substrateEvents`, `ciSnapshots`, `upliftGraphs`, and `issueTrees`.

Shared helpers called here include `appendEntry`, `emitEvent`, `invalidateTask`, `touchTask`, `assertTaskExists`, `resealFromEntry`, `withChainLock`, `computeCheckpoint`, `computeEntryHash`, `computeVerification`, `deriveStatus`, `buildExportPayload`, `summarizeBackup`, `normalizeTrackerSync`, `flattenNoteText`, `sanitizeStructuredText`, `redactSecrets`, `classifyStatusEntry`, `computeSeatStats`, `computeSloStatus`, `computeConditionalAlerts`, `computeFleetHealthRow`, `computeDependencyGraph`, `computeFleetDigest`, `formatDigestBody`, `collectDoneClaims`, `verifyClaim`, `computeProbeChecks`, `buildStatusPage`, `buildPostmortem`, `computePatternClusters`, `computeBudgetOut`, and the constant `BRIDGE_REGISTRY`. Several handlers also call `ctx.invalidateQueries` directly.

## Review notes

Check the check-then-act sequences: `completeToolCall` and `resolveApproval` pair a pre-read with a conditional update, while `setBudget`, `raiseApproval`, and `dispatchLaneAction` rely on reads before writes. Check that every caller-supplied string placed into a structured thread body passes through the sanitising or flattening helper used by neighbouring actions. Check restore and delete together: ID-collision handling differs per table, and snapshot scrubbing in `deleteTask` keys on specific payload field names. Check full-table reads that filter in memory, such as `listEvidence`, `listDecisions`, and the fleet-wide reporting handlers, for growth behaviour. Check that events, `statusChangedAt`, and query invalidation remain conditional exactly where surrounding handlers make them conditional.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
