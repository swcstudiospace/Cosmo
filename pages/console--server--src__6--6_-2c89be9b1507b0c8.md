<!-- openwiki:v1 {"module":"console/server/src (6/6)","sourcesHash":"8d19d04276f870d50b905432d2f2568c63d087ddf76ec0acbe14512a4564a497","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/redact.ts","console/server/src/schema.ts"]} -->
# console/server/src (6/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the SQLite data model for the Space and redacts secret-looking text before it is shown to peers.

## Interface

`console/server/src/redact.ts` exports `redactSecrets(text: string): string`, which applies a fixed sequence of regex replacements and returns the transformed string. Its helpers `redactProseValue`, `redactBearerValue`, and `redactNamedWord` are module-internal callbacks used by `String.replace`.

`console/server/src/schema.ts` exports the Drizzle table objects `tasks`, `waves`, `searchFilters`, `snapshots`, `approvals`, `budgets`, `evidence`, `decisions`, `probes`, `subscriptions`, `dashboards`, `templates`, `deletedTasks`, `libraryState`, `busEvents`, `deadLetters`, `consumers`, `consumerRules`, `transportStatus`, `toolStatus`, `toolRefreshRequests`, `slashLibrary`, `swarmSnapshots`, `swarmLinks`, `substrateLinks`, `substrateEvents`, `laneSnapshots`, `upliftGraphs`, `ciSnapshots`, `repoTrees`, `repoFiles`, `terminalRequests`, `issueTrees`, and `threadEntries`. It also exports the constants `BUS_EVENT_TYPES` and `SUBSTRATE_EVENT_KINDS`, their derived types `BusEventType` and `SubstrateEventKind`, and the JSON-shape types `TrackerSync`, `ApprovalOption`, `ProbeCheck`, `DashboardWidget`, `TemplateShape`, `TransportVerification`, `TransportStatusRecord`, `SlashLibraryEntry`, `SlashLibrarySource`, `SlashLibraryRecord`, `SwarmCounts`, `SwarmLane`, `SwarmTaskState`, `LaneCounts`, `UpliftGraphNode`, `UpliftGraphEdge`, `UpliftGraphWave`, `CiJob`, `CiChecksSummary`, `RepoTreeEntry`, and `IssueTreeNode`. No callers of these exports are shown in the given source.

## Contracts

In `console/server/src/redact.ts`, `WHOLE_PATTERNS` run first and each match is replaced by the literal `[redacted]`: `sk-`, `ghp_`, `gho_`, `github_pat_`, and `xox[bpas]-` tokens, `AKIA` keys, `PRIVATE KEY` blocks including unterminated blocks that match to end of input, `authorization:[redacted] `bearer`/`basic` values, and URL userinfo after `:​//`. Then, in order, `BEARER` replaces only the value after `bearer` via `redactBearerValue`, `SPACED_VALUE` replaces a `password`/`passwd`/`passphrase` assignment's value to end of line, `ASSIGNMENT` replaces the whole `NAME := VALUE` match for key names containing `token|secret|password|passwd|passphrase|api[-_]?key` as a component, `PROSE` replaces the word after a spoken keyword via `redactProseValue`, and `NAMED_WORD` replaces the word after `password`/`passwd` or `KEYWORD is|was` via `redactNamedWord`. The value callbacks preserve the input unchanged when the stripped word is empty or listed in `BEARER_PROSE` / `NAMED_PROSE`, preserve trailing punctuation by slicing at `word.length`, and `redactProseValue` requires length ≥ 4 plus a digit, symbol, or mixed case unless the value is quoted, in which case it always redacts.

In `console/server/src/schema.ts`, invariants visible in the definitions are column `notNull`, enum domains, `$defaultFn(() => new Date())` timestamps, literal defaults such as `waves.status` `"running"` and `approvals.status` `"pending"`, auto-increment integer primary keys except `deletedTasks.taskId`, `libraryState.id`, `transportStatus.id`, `toolRefreshRequests.id`, and `slashLibrary.id`, and uniqueness on `budgets.taskId`, `templates.name`, `consumers.name`, `toolStatus.toolKey`, `substrateLinks.taskId`, plus unique indexes on `busEvents.globalSeq`, `(busEvents.taskId, busEvents.taskSeq)`, and `(swarmLinks.taskId, swarmLinks.correlationId)`. JSON columns carry their shapes only through `.$type<​...>()`. Several columns are nullable by design in the definitions, including `tasks.upliftedPrompt`, `tasks.statusOverride`, `tasks.trackerSync`, `busEvents.taskId`/`taskSeq`, and `threadEntries.prevHash`/`entryHash`.

## Connections

`console/server/src/redact.ts` has no imports and depends only on `RegExp`, string methods, and the module-level pattern constants it defines. `console/server/src/schema.ts` depends on `drizzle-orm/sqlite-core` for `integer`, `real`, `sqliteTable`, `text`, and `uniqueIndex`; it declares tables and types but contains no queries, migrations, or connection setup in the given source.

## Review notes

When changing `console/server/src/redact.ts`, check ordering: earlier replacements can consume text later patterns would match, and `ASSIGNMENT` replacing the whole match means added alternatives change what surrounding key text survives. Re-test the prose boundaries — bare keywords, `is`/`was` forms, quoted and unterminated quoted values, punctuation stripping, and the allow-list callbacks — since small changes to `NAME`, `SPOKEN`, `VALUE`, or the allow-lists flip ordinary sentences between kept and redacted. When changing `console/server/src/schema.ts`, check enum additions against every stored value domain, `notNull` or uniqueness additions against existing rows, and any change to defaults, because `$defaultFn` timestamps and literal defaults only apply where the definitions say they do; also confirm JSON `$type` changes are matched by whatever writes those columns, since the schema file itself performs no runtime shape validation.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/redact.ts`
- `console/server/src/schema.ts`
