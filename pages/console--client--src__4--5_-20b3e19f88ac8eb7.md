<!-- openwiki:v1 {"module":"console/client/src (4/5)","sourcesHash":"6a612ed5267e756cbc4e4cc8a1dbd61c19e87d94b7fd4318143eb71a718e03cd","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/client/src/App.tsx"]} -->
# console/client/src (4/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/client/src/App.tsx` implements the command palette, custom dashboards, API-surface view, live activity and task-list shell, kanban board, and several task-creation and task-detail panels.

## Interface

No `export` declarations are visible in this part; all names below are internal to the file.

- `CommandPalette({onClose, onOpenTask, onOpenTaskPanel, onNavigate, onToast})`: renders a modal search over `PALETTE_VIEWS`, four run commands, tasks from `api.listTasks`, and per-task panels from `PALETTE_PANELS` (`waves`, `panels`, `telemetry`, `thread`).
- `DashboardsView({onOpen})`, `DashboardRender({dashboard, onOpen})`, and widgets `DashboardFleetHealthWidget`, `DashboardTelemetryWidget`, `DashboardAnomaliesWidget`, `DashboardDigestWidget`, `DashboardPatternsWidget`, wrapped by `DashboardWidgetShell`. `DashboardRender` switches on widget strings `fleetHealth`, `telemetry`, `anomalies`, `digestSummary`, `patterns`; any other value renders `null`.
- `ApiView()` and `CopyTextButton({text, label})`: renders `api.getApiSurface` data including auth model, invocation envelope, per-action argument tables and examples.
- `ActivityTicker({onOpen, transport, refreshKey})`, `TaskListRow({task, spark, healthScore, onOpen, cursorActive})`, `BoardView({tasks, onOpen, onNotify})` with `BoardCard`, and `ShellNav({listView, onNavigate, width, collapsed, planeState, onPrefs})`.
- `TaskList({...})`: owns `listView`/`shellPrefs` state and dispatches to the views above plus many views not defined in this part. Also defined: `NewTaskForm({onCancel, onCreated})`, `CommissionForm({onCancel, onCreated})`, `LaneActionsPanel({taskId, onDone})`, `SimulatePanel({taskId})`, `BudgetPanel({taskId, onDone})`, `BudgetsView({onOpen})`, `PackPanel({taskId})`, and helpers `safeHttpHref`, `escapeHtml`, `buildPackHtml`, `activityLabel`, `activityDotColor`, `formatEtaDays`.

## Contracts

- `CommandPalette` resets `active` to `0` when `query` changes, clamps `activeIndex` to the filtered range, shows at most 50 commands unfiltered and 40 filtered, sorted descending by `fuzzyScore`. Its four mutations clear `runningLabel` on success or error; errors call `onToast` with the `Error` message or a fixed fallback. `probe` also invalidates `["probe-status"]` on settle.
- `BoardView` guards `requestMove`: it returns early if a move is pending or the target equals current status; `done` requires the confirm dialog before mutating. `pendingMove` is cleared only when the refreshed `tasks` prop shows the task at the target status, or on mutation error, which also toasts. `statusOf` overlays the pending target onto the displayed lane.
- `DashboardsView` form submit rejects an empty trimmed name and an empty widget selection locally before calling `api.saveDashboard`; delete requires a second confirm click. `DashboardRender` drops pinned IDs absent from the task list into `missing` and reports them, leaving the IDs in the dashboard object unchanged.
- `NewTaskForm` requires non-empty title, prompt, and at least one wave title; it sends only waves with non-empty titles, trimming title/detail. `CommissionForm` requires non-empty prompt and at least one non-blank wave line; title and uplift are omitted from the payload when blank after trimming.
- `SimulatePanel` rejects non-integer, negative, or all-zero pause/slip inputs before mutating. `BudgetPanel` rejects all-null limits and requires positive integers for calls/duration and 0–100 for error-rate percent, converting percent via `Math.round(ratePct * 100) / 10000`.
- `safeHttpHref` trims, parses with `new URL`, and returns the canonical `href` only for `http:`/`https:`, otherwise `""`. `escapeHtml` replaces `&`, `<​`, `>`, `"` in that order. `buildPackHtml` applies `escapeHtml` to interpolated pack fields and only emits an evidence `href` when `safeHttpHref` returns non-empty.
- `CopyTextButton` sets `copied` false on clipboard rejection and shows no error. `ActivityTicker` returns `null` when there are no items and renders at most 12.

## Connections

- React Query (`useQuery`, `useMutation`, `useQueryClient`) with keys including `["tasks"]`, `["fleet-health"]`, `["telemetry-fleet"]`, `["anomalies"]`, `["fleet-digest","today"]`, `["patterns"]`, `["dashboards"]`, `["api-surface"]`, `["recent-activity"]`, `["sparklines"]`, `["budgets"]`; several use `POLL_INTERVAL_MS` or `WATCHDOG_INTERVAL_MS` refetch intervals.
- `api` methods called here: `listTasks`, `runProbe`, `getFleetDigest`, `runVerification`, `minePatterns`, `getFleetHealth`, `getTelemetry`, `getAnomalies`, `listDashboards`, `saveDashboard`, `deleteDashboard`, `getApiSurface`, `getRecentActivity`, `getSparklines`, `setTaskStatus`, `getShellPrefs`, `saveShellPrefs`, `createTask`, `commissionTask`, `dispatchLaneAction`, `simulateScenario`, `getBudgets`, `setBudget`, `acknowledgeBudgetTrip`, `getProgrammePack`.
- Helpers and types referenced but not defined in this part include `fuzzyScore`, `healthColor`, `healthBandLabel`, `formatErrorRate`, `formatTime`, `formatClock`, `statusColor`, `useLiveUpdates`, `useNow`, `loadShellPrefs`, `FIELDS`, `NAV_GROUPS`, `NAV_LABELS`, and types such as `ListView`, `TaskSummary`, `DashboardItem`, `ApiSurfaceData`, `ProgrammePackData`.
- Browser APIs: `localStorage` under `SHELL_PREFS_KEY` (writes wrapped in try/catch), `matchMedia("(max-width: 640px)")`, `navigator.clipboard`, `URL.createObjectURL`/`revokeObjectURL`, and `Blob` for the pack download.

## Review notes

- Check query-key and invalidation changes together: e.g. `saveDashboard`/`deleteDashboard` invalidate only `["dashboards"]`, while board moves invalidate only `["tasks"]`.
- Check the `BoardView` pending-move overlay against the server-confirmed status path, including the case where the refreshed list never reaches the target status.
- Check any new interpolation in `buildPackHtml` goes through `escapeHtml`, and any new URL sink goes through `safeHttpHref`.
- Check `TaskList` shell-prefs flow: the mount effect lets a live `getShellPrefs` result override local state and `localStorage`, while `setListView` and `ShellNav` `onPrefs` write both stores and set `planeState` from the `saveShellPrefs` result or its rejection.
- The visible portion of `PackPanel` ends inside its decisions list rendering; nothing is shown here about the rest of that component.

<!-- openwiki:generated -->

## Files

- `console/client/src/App.tsx`
