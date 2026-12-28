<!-- openwiki:v1 {"module":"console/server/src (6/6)","sourcesHash":"c7420b697339a61d3a868e559b5e78c5d298d0ec9a575a7c2f5a5bdab299aa14","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/redact.ts","console/server/src/schema.ts"]} -->
# console/server/src (6/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the server's SQLite data model and the secret-redaction applied to text before it is exposed in peer-readable views.

## Interface

`console/server/src/redact.ts` exports only `redactSecrets(text: string): string`. All patterns and helpers — `WHOLE_PATTERNS`, `BEARER`, `ASSIGNMENT`, `SPACED_VALUE`, `PROSE`, `NAMED_WORD`, `redactProseValue`, `redactBearerValue`, `redactNamedWord` — are module-private. No call sites are shown in the given source.

`console/server/src/schema.ts` exports Drizzle table objects `tasks`, `waves`, `searchFilters`, `snapshots`, `approvals`, `budgets`, `evidence`, `decisions`, `probes`, `subscriptions`, `dashboards`, `templates`, `deletedTasks`, `libraryState`, `busEvents`, `deadLetters`, `consumers`, `consumerRules`, `transportStatus`, `toolStatus`, `toolRefreshRequests`, `slashLibrary`, `swarmSnapshots`, `swarmLinks`, `substrateLinks`, `substrateEvents`, `laneSnapshots`, `upliftGraphs`, `ciSnapshots`, `repoTrees`, `issueTrees`, `repoFiles`, `terminalRequests`, and `threadEntries`. It also exports the constants `BUS_EVENT_TYPES` and `SUBSTRATE_EVENT_KINDS`, and the types `TrackerSync`, `ApprovalOption`, `ProbeCheck`, `DashboardWidget`, `TemplateShape`, `TransportVerification`, `TransportStatusRecord`, `SlashLibraryEntry`, `SlashLibrarySource`, `SlashLibraryRecord`, `SwarmCounts`, `SwarmLane`, `SwarmTaskState`, `LaneCounts`, `UpliftGraphNode`, `UpliftGraphEdge`, `UpliftGraphWave`, `CiJob`, `CiChecksSummary`, `RepoTreeEntry`, `IssueTreeNode`, `BusEventType`, and `SubstrateEventKind`. No functions are defined, so no internal callers are shown.

## Contracts

In `console/server/src/redact.ts`, `redactSecrets` applies replacements in a fixed order: each `WHOLE_PATTERNS` regex, then `BEARER`, `SPACED_VALUE`, `ASSIGNMENT`, `PROSE`, and `NAMED_WORD`. `WHOLE_PATTERNS` covers `sk-`, `ghp_`, `gho_`, `github_pat_`, `xox[bpas]-`, and `AKIA` tokens, private-key blocks including unterminated ones, `authorization: [redacted] values, and URL userinfo after `:​//`; all are replaced with the literal `[redacted]`. `SPACED_VALUE` and `ASSIGNMENT` also replace with `[redacted]`. The helpers preserve surrounding text selectively: `redactProseValue` redacts quoted values outright, otherwise only words of length at least 4 matching `CREDENTIAL` (digit, listed symbol, or lowercase-then-uppercase), preserving trailing punctuation; `redactBearerValue` leaves words in `BEARER_PROSE` untouched; `redactNamedWord` leaves words in `NAMED_PROSE` and already-redacted values untouched, otherwise preserving trailing punctuation.

In `console/server/src/schema.ts`, invariants are expressed only as column constraints: `notNull`, `primaryKey({ autoIncrement: true })` on most `id` columns, text `enum` lists, `$defaultFn(() => new Date())` timestamps, and JSON-mode text columns typed via `$type<​...>()`. Uniqueness is enforced on `budgets.taskId`, `templates.name`, `consumers.name`, `toolStatus.toolKey`, `substrateLinks.taskId`, `deletedTasks.taskId` as primary key, and via `uniqueIndex` on `busEvents.globalSeq`, `busEvents (taskId, taskSeq)`, and `swarmLinks (taskId, correlationId)`. Single-row tables `transportStatus`, `toolRefreshRequests`, `slashLibrary`, and `libraryState` use a non-autoincrement `id` primary key. No `references()` foreign keys appear; cross-table links such as `taskId` and `entryId` are plain integers.

## Connections

`console/server/src/schema.ts` depends only on `drizzle-orm/sqlite-core` (`integer`, `real`, `sqliteTable`, `text`, `uniqueIndex`). `console/server/src/redact.ts` has no imports and depends only on global `RegExp`/`String` behaviour, including lookbehind and global flags. The two files do not import each other in the given source. Several schema types are coupled by duplication: the `kind` enum is repeated in `searchFilters` and `threadEntries`, `BUS_EVENT_TYPES` feeds both the `BusEventType` type and the `busEvents.type` enum, and `SUBSTRATE_EVENT_KINDS` does the same for `substrateEvents.kind`.

## Review notes

For `console/server/src/redact.ts`, check replacement order when adding a pattern, since earlier passes consume text later passes would match; check that new regexes keep the `g` flag where whole-text replacement is intended and that lookbehind-based patterns still match only the value, not the keyword. Check helper allowlists (`BEARER_PROSE`, `NAMED_PROSE`, `CREDENTIAL`) against new prose cases, and the trailing-punctuation stripping in each helper.

For `console/server/src/schema.ts`, check that enum changes are mirrored in every duplicated list, that new JSON columns carry a `$type`, that uniqueness changes respect the existing `uniqueIndex` definitions on `busEvents` and `swarmLinks`, and that timestamp columns follow the `created_at`/`updated_at` `$defaultFn` pattern.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/redact.ts`
- `console/server/src/schema.ts`
