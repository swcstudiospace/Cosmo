<!-- openwiki:v1 {"module":"console/server/src (2/6)","sourcesHash":"8cbd94765b50692d812c2371ee119078347fcb8bf14c208ad5012ebc5fe08165","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/actions.ts"]} -->
# console/server/src (2/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` defines Zod schemas, types, and read-time computation helpers for fleet aggregation, export, attribution, SLOs, alerts, replay, diff, anomalies, dependencies, approvals, budgets, digest, verification, probes, subscriptions, and post-mortem support.

## Interface

No `export` keyword appears in this excerpt; declarations are module-local to `console/server/src/actions.ts`.

- Aggregation and text helpers: the fleet-totals function shown, `makeExcerpt`, `excerptOf`, `excerptAround`, `truncateText`, `medianOf`, `startOfLocalDay`, and `parseSincePhrase`.
- Export schemas and helpers: `exportTask`, `exportWave`, `exportEvidence`, `exportEntry`, `exportPayload`, `buildExportPayload`, `backupSummary`, `normalizeExportJson`, `summarizeBackup`, and `restoreReport`.
- Attribution and SLO helpers: `attributionFields`, `attributionOf`, `aggregateCalls`, `computeSeatStats`, `SLO_TARGETS`, `sloClassOf`, `computeBlockPeriods`, `computeSloStatus`, `computeBlockAge`, and `computeConditionalAlerts`.
- Replay, diff, and digest helpers: `computeWaveAtTime`, `computeTaskAtTime`, `computeFleetDiff`, `enteredStatusesInWindow`, `computeFleetDigest`, and `formatDigestBody`; `computeFleetDigest` calls `computeFleetDiff`, `enteredStatusesInWindow`, `ownerDecisionCandidate`, and `deriveStatus`.
- Anomaly and dependency helpers: `computeAnomalies` and `computeDependencyGraph`.
- Approval, budget, verifier, and probe helpers: `toApprovalOut`, `ownerDecisionCandidate`, `deriveApprovals`, `computeBudgetOut`, `collectDoneClaims`, `verifyClaim`, `computeProbeChecks`, `toProbeOut`, and `formatProbeBody`.
- Subscription and status helpers: `toSubscriptionOut`, `normalizeSubscriptionEvents`, `classifyStatusEntry`, and the `BRIDGE_REGISTRY` constant.

## Contracts

- Fleet `errorRate` is `null` when `ok + error` is zero; fleet duration maximum stays `null` if no aggregate supplies one.
- `makeExcerpt` returns `matched: false` and an empty excerpt when the lowercased query is absent; matched excerpts use 50 characters before and 90 after the match, collapse whitespace, and add ellipses only when truncated.
- `exportPayload.evidence` defaults to `[]` and `exportWave.statusChangedAt` defaults to `""`, so older payload shapes still parse through these schemas.
- `normalizeExportJson` only transforms objects whose `entries` field is an array; each object entry gains `seat: null`, `sessionId: null`, and `model: null` defaults before its own fields override them.
- `summarizeBackup` catches JSON/schema failures and reports zero counts for that backup.
- `attributionOf` treats blank or whitespace-only `seat`, `sessionId`, and `model` as `null`; an entry is attributed when any of the three is non-null. Seat statistics always include an `unattributed` seat bucket, sorted last.
- `aggregateCalls` and anomaly duration logic ignore `durationMs` values that are null, undefined, or not greater than zero.
- SLO class is `large` at 8 or more waves, `standard` at 4–7 waves, and `small` otherwise; rates are `null` when their denominator is zero, and budget status is `budget exhausted` when either remaining budget value is negative.
- `computeWaveAtTime` returns `statusAtTime: "unknown"` and `existed: false` for waves created after the target time, and `unknown` when the wave record changed after that time with no earlier status entry.
- `computeFleetDiff` uses the window `from <​ time <​= to`; tool-call completion time is `completedAt ?? createdAt`.
- Anomaly thresholds in code are: failing call type at at least 4 of the last 20 completed calls with error rate at least 0.25; velocity halving only for running tasks with both 24-hour windows non-empty; error-rate spike at at least 5 window calls and at least 0.15 above all-time rate; long-running calls only when age exceeds twice the median duration or 3,600,000 ms when no median exists.
- `computeDependencyGraph` skips self-edges, requires dependency or blocked evidence within 220 characters of a cross-reference, checks at most 64 occurrences per needle per text, and scans only the last 2000 entries per task.
- `computeBudgetOut` reports `state: "tripped"` only when a configured threshold is strictly exceeded; it computes usage and breach details and returns them without changing task status in the shown code.
- `verifyClaim` marks a claim `supported` only from entries or evidence inside the claim window defined in that function, or from wave claims whose supporting entry names the claimed wave; otherwise it returns `unsupported` with a reason string.

## Connections

- Database access shown goes through `ctx.db<​typeof schema>()` and tables `schema.tasks`, `schema.waves`, `schema.threadEntries`, `schema.searchFilters`, `schema.evidence`, `schema.snapshots`, `schema.approvals`, `schema.budgets`, and `schema.subscriptions`.
- Ordering uses `asc` on task, wave, entry, filter, and evidence ids in `buildExportPayload` and `computeProbeChecks`.
- This excerpt calls helpers not defined here, including `deriveStatus`, `computeLastActivity`, `toEntryOut`, `normalizeTrackerSync`, `toolCallStatsFromAggregate`, `emptyEntryAggregate`, `computeFleetTotals`, `computeFleetHealthRow`, `computeVerification`, and `isHttpUrlString`.
- It also calls logic helpers identified in code as coming from `./logic`: `parseWaveTransition`, `waveTransitionMatches`, `parseTaskStatusOverride`, `buildEnteredStatusSteps`, `findEnteredStatuses`, `claimWindowStart`, and `mentionsTitleExact`.
- Validation and output shapes are defined with `z.object`, `z.enum`, `z.array`, `z.number`, `z.string`, `z.boolean`, `z.literal`, and `z.infer`.

## Review notes

- Check window boundaries when changing time logic: replay uses entry id or `createdAt <​= at`, fleet diff uses `> from` and `<​= to`, and anomaly windows use `> start` and `<​= now`.
- Check any change to caps and slices: search-independent excerpts, diff entry ids capped at 50 per task, status-change evidence capped at 10, verifier supporting ids capped at 25, dependency excerpts, and the 2000-entry dependency scan bound.
- Check `unknown` handling in replay and digest paths; `computeTaskAtTime` lowers `statusCertain` when any existed wave is unknown.
- Check Sydney day calculations in `sydneyOffsetMs` and `startOfSydneyDay`, especially the second offset derivation after the first corrected guess.
- Check normalization paths: `normalizeExportJson`, `normalizeProbeChecks`, and `normalizeSubscriptionEvents` silently drop or default malformed values, which affects restore, probe display, and subscription output.
- Check sorting stability and tie-breakers in seat/model stats, anomalies, dependency edges, digest needs-you items, and done-claim sampling, because several outputs are presented in computed order.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
