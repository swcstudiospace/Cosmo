<!-- openwiki:v1 {"module":"console/server/src (2/6)","sourcesHash":"0cd8dbcea89cf85e153ad8de8319d766fd25c0bcb38399af42326fefdbbc5c27","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/actions.ts"]} -->
# console/server/src (2/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` implements read-time fleet analytics, export and backup payload shaping, historical replay, and derived reporting over tasks, waves, and thread entries.

### Interface (exported names and what calls them)

No `export` declarations appear in the shown portion of `console/server/src/actions.ts`; the surface is file-internal functions, Zod schemas, and inferred types.

- Aggregation and search helpers: `makeExcerpt`, the unnamed fleet-totals function whose tail is shown, `computeSeatStats`, `aggregateCalls`, `computeSloStatus`, `computeBlockPeriods`, `computeBlockAge`, and `computeConditionalAlerts`.
- Export and backup shaping: `buildExportPayload`, `normalizeExportJson`, and `summarizeBackup`, with schemas `exportTask`, `exportWave`, `exportEvidence`, `exportEntry`, `exportPayload`, `backupSummary`, and `restoreReport`.
- Replay and comparison: `computeWaveAtTime`, `computeTaskAtTime`, `computeFleetDiff`, `enteredStatusesInWindow`, and `computeFleetDigest`, plus `formatDigestBody`.
- Detection and graph computation: `computeAnomalies`, `medianOf`, `computeDependencyGraph`, and `excerptAround`.
- Approvals, budgets, and verification: `toApprovalOut`, `ownerDecisionCandidate`, `deriveApprovals`, `computeBudgetOut`, `collectDoneClaims`, and `verifyClaim`, plus `formatVerificationBody`.
- Probes, decisions, subscriptions, and status pages: `toDecisionOut`, `computeProbeChecks`, `toProbeOut`, `formatProbeBody`, `toSubscriptionOut`, `classifyStatusEntry`, and the constant `BRIDGE_REGISTRY`.

Internal callers shown include `computeFleetDigest` calling `computeFleetDiff`, `enteredStatusesInWindow`, and `ownerDecisionCandidate`; `enteredStatusesInWindow` calling `computeTaskAtTime`; and `computeProbeChecks` calling `computeFleetTotals`, `computeFleetHealthRow`, and `computeVerification`. Callers outside this portion are not shown.

### Contracts (invariants and failure behaviour the code enforces)

- Rates are nullable when their denominator is empty: fleet `errorRate`, seat and model `errorRate`, SLO `noBlockCompletionRate`, and budget `errorRate` return `null` rather than dividing by zero.
- `makeExcerpt` returns `matched: false` with an empty excerpt when the lowercased query is absent; matched excerpts are windowed around the match, whitespace-collapsed, and marked with `…` only on truncated sides.
- `exportWave.statusChangedAt` defaults to `""` and `exportPayload.evidence` defaults to `[]` during Zod parsing. `normalizeExportJson` adds `seat: null`, `sessionId: null`, and `model: null` under existing entry fields before parsing old payloads.
- `summarizeBackup` catches JSON and schema failures and reports zero counts for that backup instead of propagating the error.
- `computeWaveAtTime` returns `statusAtTime: "unknown"` with `existed: false` for waves created after the target time, and `unknown` with `existed: true` when no status entry applies and the wave record changed after that time. `computeTaskAtTime` sets `statusCertain` to `false` when any existing wave is `unknown`.
- `computeFleetDiff` uses a `(from, to]` window for entries and tool calls; per-task `entryIds` are capped at 50 and status-change evidence entry ids at 10.
- Anomaly thresholds are hard-coded in code: failing call types need at least 4 of the last 20 completed calls and at least 25% errors; error-rate spikes need at least 5 window calls and a rise of at least 0.15; long-running calls use twice the median positive duration, or 3600000 ms when no median exists.
- Dependency edges are deduplicated, self-edges are dropped, title cross-references shorter than 3 characters are skipped, evidence must occur within 220 characters of a dependency phrase or blocked context, scanning stops after 64 occurrences per needle, and only the last 2000 entries per task are scanned.
- Budget breaches use strict greater-than comparisons against `maxCalls`, `maxErrorRate`, and `maxDurationMinutes`; `computeBudgetOut` reports `state: "tripped"` only when at least one breach exists.

### Connections (what it depends on)

- Database access through `ctx.db<​typeof schema>()` in `buildExportPayload` and `computeProbeChecks`, reading `schema.tasks`, `schema.waves`, `schema.threadEntries`, `schema.searchFilters`, `schema.evidence`, and related row types for snapshots, approvals, budgets, decisions, probes, and subscriptions.
- Same-file helpers referenced but not defined in this portion, including `deriveStatus`, `computeLastActivity`, `toEntryOut`, `normalizeTrackerSync`, `toolCallStatsFromAggregate`, `emptyEntryAggregate`, `computeFleetTotals`, `computeFleetHealthRow`, `computeVerification`, and `isHttpUrlString`.
- Pure helpers imported from `./logic` as named in the code: `parseWaveTransition`, `waveTransitionMatches`, `parseTaskStatusOverride`, `buildEnteredStatusSteps`, `findEnteredStatuses`, `claimWindowStart`, and `mentionsTitleExact`.
- Zod for all response and payload schemas, and `Intl.DateTimeFormat` with the `Australia/Sydney` time zone in `sydneyOffsetMs` and `startOfSydneyDay`.

### Review notes (what to check when it changes)

- Check boundary changes in time windows, especially the `(from, to]` convention in `computeFleetDiff`, the entry-id bound in `computeTaskAtTime`, and Sydney day-start calculation across daylight-saving transitions.
- Check any change to anomaly, SLO, or budget thresholds against the nullable-rate contracts; a new denominator of zero must not produce `NaN` in a non-nullable field.
- Check legacy payload handling: new required fields on `exportPayload`, `exportEntry`, or nested task fields can break `summarizeBackup` and restore parsing for older snapshots unless defaulted or normalized.
- Check dependency-graph changes for false positives from short titles, repeated mentions, and the 220-character evidence window, and for cost growth if the 64-occurrence or 2000-entry bounds are raised.
- Check verification changes against the claim-window logic in `verifyClaim`; widening `supportsClaim` or the evidence-host rule changes which done claims are reported as supported.
- Check that `computeTaskAtTime` still distinguishes derived status, override status from entries, and unknown wave states, since digest, diff, and entered-status calculations reuse it.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
