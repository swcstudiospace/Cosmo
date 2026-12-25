<!-- openwiki:v1 {"module":"console/client/src (3/5)","sourcesHash":"b4205514b61768dd766a507b5311709d28f380026969a4e6ff8614ef16360d41","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/client/src/App.tsx"]} -->
# console/client/src (3/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/client/src/App.tsx` renders recorded fleet, bus, and task-detail status panels plus several fleet-level views, polling a backend API and presenting the returned snapshots without local computation of the underlying checks.

## Interface

No `export` modifiers are visible in this fragment; all declarations are file-local functions and constants.

- Task-detail panels: `UpliftTaskPanel({taskId, onOpenUplift})`, `ToolsPanel({onNotify})`, `SwarmTaskPanel({taskId, onNotify})`, `CiTaskPanel({taskId})`, `SubstrateTaskPanel({taskId, onNotify})`. `UpliftTaskPanel` invokes `onOpenUplift(snap.sessionId)` when its optional button is clicked.
- Bus and fleet sections: `ToolStatusStrip`, `SwarmSection`, `CiSection`, `LiveSessionSteeringSection`, `BusPanel`, `BusHealthView({onOpen, onToast})`, `SelfAuditPanel`. `BusHealthView` composes `TransportStatusBlock`, `ToolStatusStrip`, `SwarmSection`, `CiSection`, and `LiveSessionSteeringSection`, and calls `onOpen(taskId)` from rule-firing and audit-chain rows.
- Standalone views: `TemplatesView()`, `GlanceView({onOpen})`, `VerifyView({onOpen})`, `DecisionsView({onOpen})`, `HealthView({onOpen})`. Row buttons call `onOpen` with a task id, and in `VerifyView`/`DecisionsView` optionally an entry id.
- Shared helpers and presentational pieces: `useToolStatus`, `useSwarmStatus`, `ToolStatusChip`, `SwarmStateChip`, `SwarmSnapshotDetails`, `CiRunChip`, `CiSnapshotDetails`, `SubstrateEventKindChip`, `ProbeCheckRow`, `formatAgeSeconds`, `formatRate`, `templateShapeLabel`, `fuzzyScore`, plus constants `SWARM_STALE_SECONDS`, `CI_STALE_SECONDS`, `LANE_STALE_SECONDS`, `CI_SOURCE_LINE`, `TEMPLATE_SHAPES`, `SCAFFOLD_NOTE`, `PALETTE_VIEWS`, and type `PaletteCommand`. `PaletteCommand` is only defined here; its construction is not in this fragment.

## Contracts

- Conditional absence: `UpliftTaskPanel` returns `null` unless `data.recorded && data.snapshot`; `CiTaskPanel` returns `null` when `data` is missing or `data.groups` is empty. Other panels render explicit loading, error, and empty-list branches instead of returning `null`.
- Staleness is derived by comparison, not stored: `SwarmSnapshotDetails` sets `stale` when `ageSeconds > 1800`, `CiSnapshotDetails` when `ageSeconds > 3600`, and `LiveSessionSteeringSection` when `ageSeconds > 1800`, each adding a warning element. `ToolsPanel`/`ToolStatusStrip` render `tool.effectiveStatus` from the response and additionally show `tool.status` when the two differ.
- Validation before mutation: `SwarmTaskPanel` and `SubstrateTaskPanel` reject blank trimmed ids/refs with a local `formError`; `TemplatesView` requires a non-blank name and at least one non-blank wave title line; `BusHealthView` requires a consumer or rule name; `VerifyView` requires an integer sample size between 1 and 50; `DecisionsView` requires non-blank ruling and `decidedBy`, and a `sourceEntryId` matching `/^\d+$/` if present.
- Mutation completion: link, unlink, refresh, retry, consumer, rule, template, decision, probe, and audit mutations set local notes or form errors from `Error.message` with a literal fallback, and several invalidate related query keys in `onSettled` regardless of outcome. `ToolsPanel` disables refresh while a mutation is pending or `pendingRefresh.requested` is true; consumer run buttons are disabled for disabled consumers.
- `SubstrateTaskPanel` gates its events query with `enabled: !!link` and reads only `links[0]`. `VerifyView` renders evidence URLs as external anchors only when `safeHttpHref(ev.url)` returns a value, otherwise as in-app buttons.

## Connections

- Data and mutations go through `api.*` calls including `getUpliftGraph`, `getToolStatus`, `requestToolRefresh`, `getSwarmStatus`, `listSwarmLinks`, `linkTaskSwarm`, `unlinkTaskSwarm`, `getCiStatus`, `listSubstrateLinks`, `getSubstrateEvents`, `linkTaskSubstrate`, `unlinkTaskSubstrate`, `getLaneStatus`, `getBusStats`, `getEventSchema`, `readEvents`, `getDeadLetters`, `retryDeadLetter`, `getBusHealth`, `listConsumerRules`, `runConsumers`, `registerConsumer`, `setConsumerEnabled`, `createConsumerRule`, `deleteConsumerRule`, `setConsumerRuleEnabled`, `listTasks`, `runSelfAudit`, `listTemplates`, `saveTemplate`, `deleteTemplate`, `getFleetDigest`, `getFleetHealth`, `runVerification`, `listDecisions`, `recordDecision`, `getProbeStatus`, and `runProbe`, wrapped by `useQuery`, `useMutation`, and `useQueryClient` with `POLL_INTERVAL_MS` refetch intervals on most queries.
- It depends on types such as `UpliftGraphData`, `ToolStatusData`, `SwarmStatusData`, `CiStatusData`, `SubstrateLinkItem`, `BusHealthData`, `SelfAuditData`, `VerificationReport`, `DecisionItem`, and `ProbeData`; on `FIELDS.*` input-prop spreads; on `formatTime`, `formatBlockAge`, `healthBandLabel`, `healthColor`, and `safeHttpHref`; and on CSS custom properties for theming.

## Review notes

- Check query-key consistency: invalidations use prefixes such as `["swarm-links"]`, `["substrate-events"]`, `["decisions"]`, and `["tasks"]` while queries are keyed with parameters, so confirm intended breadth when keys change.
- Check staleness and status mapping when thresholds or API fields change: `effectiveStatus` versus `status`, chip colour branches in `ToolStatusChip`, `SwarmStateChip`, and `CiRunChip`, and the `> ` boundary on each stale constant.
- Check that new mutations keep an `onError` branch and any needed `onSettled` invalidation, and that disabled states cover both pending mutations and server-reported pending state.
- Check `GlanceView` sorting: blocked rows sort by descending `blockAgeMinutes` with `null` coerced to `0`, and the worst-health list sorts ascending by `healthScore` then title before slicing to three.

<!-- openwiki:generated -->

## Files

- `console/client/src/App.tsx`
