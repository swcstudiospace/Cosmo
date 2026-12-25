<!-- openwiki:v1 {"module":"console/client/src (1/5)","sourcesHash":"7929ac0968fd639e4cbca20a3961a346491bddc833a5a8fa5d18302240554ccc","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/client/src/App.tsx"]} -->
# console/client/src (1/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/client/src/App.tsx` implements the console client's shared types, formatting helpers, navigation and preference state, and several fleet, enterprise, search, timeline, anomaly, dependency, and live-update views.

## Interface

No `export` declarations appear in the supplied part; the names below are file-local.

- Types derived from `ApiResponse<​typeof api, ...>` cover tasks, waves, entries, evidence, telemetry, fleet health, search, restore, routing, seats, SLOs, replay, diff, query, anomalies, and dependency data. `ListView` enumerates 25 views including `programmes`, `board`, `fleet`, `telemetry`, `search`, `enterprise`, `timeline`, `anomalies`, `dependencies`, `ide`, and `api`.
- Constants and helpers: `FIELDS`, `G_JUMPS`, `NAV_GROUPS`, `NAV_LABELS`, `EVIDENCE_KINDS`, `WAVE_STATUSES`, `SEARCH_KINDS`, `loadShellPrefs()`, `loadViewPrefs()`, `viewPrefsPersist()`, `statusColor()`, `formatTime()`, `formatRelativeTime()`, `formatEntryTime()`, `formatDuration()`, `healthColor()`, and `anomalyMetricsLine()`.
- Components and hooks in this part: `TrackerConflictBadge`, `ExternalTrackersPanel`, `LivenessBadge`, `TelemetryPanel`, `FleetTelemetryView`, `FleetCommandView`, `EnterpriseView`, `SearchView`, `ReplayPanel`, `DiffSummary`, `DiffPanel`, `QueryPanel`, `FleetTimelineView`, `AnomaliesView`, `DependenciesView`, `useNow()`, `LiveElapsed`, `PulsingDot`, `PresenceDot`, `useLiveUpdates()`, `TransportBadge`, `StatusLine`, `WaveProgress`, and the start of `Expandable`.
- Callbacks supplied by unseen callers include `onOpen(taskId)`, `onViewPrefsChange(next)`, and view-preference props to `EnterpriseView`.

## Contracts

- `loadShellPrefs()` clamps `navWidth` to 180–420, defaults to 232, requires `navCollapsed === true` for collapse, and falls back to `programmes` unless `lastView` is a key of `NAV_LABELS`. Parse or storage errors return the same defaults.
- `loadViewPrefs()` defaults to `dense`, `m`, and `absolute`; only `comfortable`, `s`/`l`, and `relative` are accepted from storage. `viewPrefsPersist()` probes `localStorage` with a set/remove cycle and returns `false` on exception.
- `formatRelativeTime()` returns absolute time for unparseable input and for timestamps more than 45 seconds in the future; otherwise it yields `just now`, minutes under one hour, hours under one day, days under seven days, then absolute time.
- `FleetTelemetryView` and `FleetCommandView` render a skeleton while pending, a retry state on error, and an empty state when successful data has no tasks. `FleetCommandView` sorts by health, velocity, or title, with title as the health tie-breaker.
- `EnterpriseView` rejects an empty backup name before mutating, validates the conditional-alert threshold as an integer from 1 to 10080 before applying it, and invalidates `backups`, `tasks`, or `search-filters` after the corresponding successful mutations.
- `SearchView` does not submit an empty trimmed query, requires a name before saving a filter, and enables the search query only when `submitted` is non-null. `DeleteFilter` invalidates `search-filters` on settle regardless of outcome.
- `DiffPanel` requires both dates to parse and the end to be after the start before enabling `diffFleet`. `ReplayPanel` keeps the scrubber on the newest entry while `following` is true, pins position when scrubbed away, and resumes following when scrubbed back to the end.
- `useLiveUpdates()` starts as `polling`. It ignores framed messages whose `source` is not `window.parent`, whose origin does not match a non-empty `document.referrer`, or, when unframed, whose origin is not `window.location.origin`. With no referrer it returns without promotion or invalidation. A targeted push that does not overlap `[["tasks"]]` or `[["tasks"], ["task", taskId]]` is ignored. `noteDataStamp()` records only the first sighting of each stamp; two consecutive changes while `live` with no intervening push demote transport to `polling`.

## Connections

- React hooks and types from `react`; `useMutation`, `useQuery`, and `useQueryClient` from `@​tanstack/react-query`; `SafeAreaTopScrim` imported from `@​hatch/space-sdk/client`; `actionFields` imported as a macro from `@​hatch/space-sdk/fields`; the `Actions` type from `console/server/src/actions`; and `api` plus `ApiResponse` from `console/client/src/api`.
- Views call `api` methods including `getTelemetry`, `getFleetHealth`, `getAlertRouting`, `getSeatStats`, `getSloStatus`, `getConditionalAlerts`, `listBackups`, `listTasks`, `exportSpaceData`, `backupSpaceData`, `restoreBackup`, `searchEntries`, `listSearchFilters`, `saveSearchFilter`, `deleteSearchFilter`, `getTaskAtTime`, `diffFleet`, `queryEntries`, `getAnomalies`, and `getDependencyGraph`.
- Browser facilities used directly are `window.localStorage`, `window.addEventListener("message")`, `navigator.clipboard`, `URL.createObjectURL`, and `document.createElement`.

## Review notes

- Check that any new `ListView` value is added to `NAV_GROUPS` where it should be navigable, since `NAV_LABELS` and the `loadShellPrefs()` fallback are derived from that table.
- Check changes to `useLiveUpdates()` against the origin, referrer, key-overlap, and stamp-dedup branches together; altering one affects transport promotion and demotion.
- Check changes to preference loaders for both malformed JSON and values outside the accepted literal sets.
- Check new `api` calls for matching `ApiResponse` type aliases and for the query keys invalidated after mutations.

<!-- openwiki:generated -->

## Files

- `console/client/src/App.tsx`
