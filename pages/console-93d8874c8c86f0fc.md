<!-- openwiki:v1 {"module":"console","sourcesHash":"ba86475ccc5811dfabb065ff0b6e2949055e24ee8cd11be5f7294c52a3215012","sourceSha":"ca225370a27dbd7644b567caccab5fe5a2667045","sources":["console/client/build.mjs","console/client/src/api.ts","console/client/src/app/index.ts","console/client/src/components/index.ts","console/client/src/features/board/index.ts","console/client/src/features/bus/index.ts","console/client/src/features/dashboards/index.ts","console/client/src/features/enterprise/index.ts","console/client/src/features/fleet/index.ts","console/client/src/features/insights/index.ts","console/client/src/features/ops/index.ts","console/client/src/features/runtime/index.ts","console/client/src/features/surfaces/index.ts","console/client/src/features/tasks/index.ts","console/client/src/features/thread/index.ts","console/client/src/globals.d.ts","console/client/src/hooks/index.ts","console/client/src/jest-dom.d.ts","console/client/src/lib/index.ts","console/client/src/main.tsx","console/client/src/services/admin.service.ts","console/client/src/services/bus.service.ts","console/client/src/services/dashboards.service.ts","console/client/src/services/dataplane.service.ts","console/client/src/services/decisions.service.ts","console/client/src/services/fleet.service.ts","console/client/src/services/index.ts","console/client/src/services/misc.service.ts","console/client/src/services/repo.service.ts","console/client/src/services/swarm.service.ts","console/client/src/services/tasks.service.ts","console/client/src/services/tools.service.ts","console/client/src/services/uplift.service.ts","console/client/src/state/index.ts","console/client/src/state/navigation.ts","console/drizzle-plane/0001_shell_prefs.sql","console/drizzle/0001_initial.sql","console/drizzle/0002_tasks_waves_thread_entries.sql","console/drizzle/0003_realtime_tool_call_lifecycle.sql","console/drizzle/0004_add_sla_limit_minutes.sql","console/drizzle/0005_audit_chain_hashes.sql","console/drizzle/0006_add_tracker_sync.sql","console/drizzle/0007_add_search_filters_table.sql","console/drizzle/0008_add_snapshots_table.sql","console/drizzle/0009_add_approvals_table.sql","console/drizzle/0010_add_budgets_table.sql","console/drizzle/0011_add_evidence_table.sql","console/drizzle/0012_add_decisions_and_probes_tables.sql","console/drizzle/0013_add_subscriptions_table.sql","console/drizzle/0014_add_dashboards_table.sql","console/drizzle/0015_add_entry_attribution.sql","console/drizzle/0016_add_templates_table.sql","console/drizzle/0017_add_event_bus_tables.sql","console/drizzle/0018_add_consumers_and_rules_tables.sql","console/drizzle/0019_add_transport_status_table.sql","console/drizzle/0020_add_tool_status_tables.sql","console/drizzle/0021_add_slash_library_table.sql","console/drizzle/0022_add_swarm_snapshots_and_links_tables.sql","console/drizzle/0023_add_substrate_links_events_and_lane_snapshots.sql","console/drizzle/0024_add_uplift_graphs_table.sql","console/drizzle/0025_add_ci_snapshots_table.sql","console/drizzle/0026_add_ide_shell_tables.sql","console/drizzle/0027_add_issue_trees_table_wave36.sql","console/drizzle/0028_add_dataplane_realm_core_order_tables_wave37.sql","console/drizzle/0029_add_browser_pages_and_router_status_tables.sql","console/drizzle/0030_add_bendsql_results_and_notification_prefs.sql","console/drizzle/0031_add_anchor_attempts_table.sql","console/drizzle/0032_add_view_prefs_table.sql","console/drizzle/0033_add_tool_probe_state_table.sql","console/drizzle/0034_dashboard_categories_and_greptile_font_default.sql","console/drizzle/0035_add_hitl_cards_and_notifications.sql","console/drizzle/0036_add_board_columns_and_prefs.sql","console/drizzle/0037_add_ci_snapshot_started_at_and_read_error.sql","console/drizzle/0038_add_outbox_table_wave_event_architecture_w1.sql","console/drizzle/0039_add_herdr_snapshots_and_terminal_chunks.sql","console/drizzle/0040_add_terminal_input_requests_wave6.sql","console/drizzle/0041_add_bridge_projection_tables.sql","console/drizzle/0042_add_exit_code_and_batch_id_to_thread_entries.sql","console/drizzle/0043_add_task_follow_id.sql","console/drizzle/0044_add_search_filter_status_and_date_range.sql","console/drizzle/0045_add_template_usage_counts.sql","console/eslint.config.mjs","console/vitest.config.ts","console/vitest.setup.ts"]} -->
# console

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the `console` space, containing a React client entry point and typed RPC surface, scaffolded client layers, navigation view identifiers, and SQL migrations for its local and data-plane stores.

## Interface

- `console/client/build.mjs` exports nothing; at top level it awaits `buildClient()` imported from `@​hatch/space-sdk/build`.
- `console/client/src/api.ts` exports `api`, the result of `createActionClient<​typeof Actions>()`, and re-exports the types `ApiRequest` and `ApiResponse` from `@​hatch/space-sdk/client`. Its `Actions` import from `../../server/src/actions` is `import type` only.
- `console/client/src/state/navigation.ts` exports the `TopView` string union and `TOP_VIEWS`, a `readonly TopView[]` containing the same 43 identifiers, from `"tasks"` to `"anchoring"`.
- `console/client/src/main.tsx` is a side-effect entry point: it queries the DOM, calls `createRoot(rootEl).render(...)`, and renders `App` imported from `./App` inside `StrictMode`, a `QueryClientProvider`, and a `div` with class `hatch-space-root` and attribute `data-hatch-space-root`.
- `console/client/src/globals.d.ts` declares module `*.css`; `console/client/src/jest-dom.d.ts` imports `@​testing-library/jest-dom/vitest`.
- All other shown client modules export only an empty object: `console/client/src/app/index.ts`, `console/client/src/components/index.ts`, `console/client/src/hooks/index.ts`, `console/client/src/lib/index.ts`, `console/client/src/state/index.ts`, the twelve files under `console/client/src/features/` (`board`, `bus`, `dashboards`, `enterprise`, `fleet`, `insights`, `ops`, `runtime`, `surfaces`, `tasks`, `thread`), and the twelve service files plus `index.ts` under `console/client/src/services/`. No other code in the shown sources imports them.
- The files under `console/drizzle/` (`0001_initial.sql` through `0045_add_template_usage_counts.sql`) and `console/drizzle-plane/0001_shell_prefs.sql` are SQL text, not imported by any shown code.

## Contracts

- `console/client/src/main.tsx` throws `Error("missing generated space root element")` if `document.querySelector("[data-generated-space-root]")` returns no element; rendering only proceeds with a found element.
- The shown SQL enforces its stated column constraints directly: `NOT NULL` on most columns, defaults such as `waves.status` `'running'`, `approvals.status` `'pending'`, and `consumers.enabled` `1`, and unique indexes including `budgets_task_id_unique` on `budgets(task_id)`, `consumers_name_unique`, `substrate_links_task_id_unique`, `repo_files_root_path_unique` on `(root_label, path)`, `tasks_follow_id_unique`, and unique `request_id` indexes on `terminal_input_requests` and `bridge_action_requests`. No foreign-key clauses appear in the shown DDL.
- `console/drizzle/0002_tasks_waves_thread_entries.sql` drops `entries` and `entry_details` before creating `tasks`, `waves`, and `thread_entries`; later migrations only add columns or tables, apart from backfill `UPDATE` statements in `0003`, `0034`, and `0043`.
- `console/eslint.config.mjs` encodes executable lint rules: `max-lines` of 500 for `client/src/**` and `server/src/**` with higher registered caps for `client/src/App.tsx` (31643), `server/src/actions.ts` (26474), `server/src/schema.ts` (1663), and `server/src/logic.test.ts` (566); `no-restricted-imports` patterns blocking `**/api` and `**/features/*/**` imports for the file sets listed there, with an additional framework import group for `client/src/lib/**`; and type-checked rules including `no-explicit-any`, the `no-unsafe-*` family, and `no-floating-promises` as errors for the listed modular client paths and `server/src/logic.ts`, `server/src/plane.ts`, and `server/src/redact.ts`.

## Connections

- `console/client/src/api.ts` depends on `@​hatch/space-sdk/client` at runtime and on the type of `../../server/src/actions` at compile time.
- `console/client/src/main.tsx` depends on `@​hatch/space-sdk/client` (`spaceQueryClient`), `@​tanstack/react-query`, `react`, `react-dom/client`, `./App`, and `./theme.css`.
- `console/vitest.config.ts` configures Vitest with `jsdom`, setup file `./vitest.setup.ts`, test inclusion limited to `client/src/**/*.test.{ts,tsx}`, and inlining of `/@​hatch\/space-sdk/`; `console/vitest.setup.ts` imports `@​testing-library/jest-dom/vitest`.
- `console/drizzle-plane/0001_shell_prefs.sql` creates database `omega_console` and table `omega_console.shell_prefs`, separate from the tables created under `console/drizzle/`.

## Review notes

- Check that any change to `console/client/src/state/navigation.ts` keeps the `TopView` union and the `TOP_VIEWS` array containing the same identifiers in the same form; both are defined separately in that file.
- Check that changes to `console/client/src/main.tsx` preserve the rendered wrapper structure present in the code: `StrictMode`, `QueryClientProvider` with `spaceQueryClient`, and the outer `div` carrying both the `hatch-space-root` class and the `data-hatch-space-root` attribute.
- Check that `console/client/src/api.ts` keeps its server import type-only, since that is the only form shown and the client bundle's sole runtime dependency there is `@​hatch/space-sdk/client`.
- Check new SQL against existing migrations rather than editing applied ones: the shown sequence is append-numbered, and `0043` backfills `tasks.follow_id` before creating its unique index.
- Check changes to the scaffold `index.ts` and service files against the lint patterns in `console/eslint.config.mjs`, which restrict `**/api` and cross-feature deep imports by file location.

<!-- openwiki:generated -->

## Files

- `console/client/build.mjs`
- `console/client/src/api.ts`
- `console/client/src/app/index.ts`
- `console/client/src/components/index.ts`
- `console/client/src/features/board/index.ts`
- `console/client/src/features/bus/index.ts`
- `console/client/src/features/dashboards/index.ts`
- `console/client/src/features/enterprise/index.ts`
- `console/client/src/features/fleet/index.ts`
- `console/client/src/features/insights/index.ts`
- `console/client/src/features/ops/index.ts`
- `console/client/src/features/runtime/index.ts`
- `console/client/src/features/surfaces/index.ts`
- `console/client/src/features/tasks/index.ts`
- `console/client/src/features/thread/index.ts`
- `console/client/src/globals.d.ts`
- `console/client/src/hooks/index.ts`
- `console/client/src/jest-dom.d.ts`
- `console/client/src/lib/index.ts`
- `console/client/src/main.tsx`
- `console/client/src/services/admin.service.ts`
- `console/client/src/services/bus.service.ts`
- `console/client/src/services/dashboards.service.ts`
- `console/client/src/services/dataplane.service.ts`
- `console/client/src/services/decisions.service.ts`
- `console/client/src/services/fleet.service.ts`
- `console/client/src/services/index.ts`
- `console/client/src/services/misc.service.ts`
- `console/client/src/services/repo.service.ts`
- `console/client/src/services/swarm.service.ts`
- `console/client/src/services/tasks.service.ts`
- `console/client/src/services/tools.service.ts`
- `console/client/src/services/uplift.service.ts`
- `console/client/src/state/index.ts`
- `console/client/src/state/navigation.ts`
- `console/drizzle-plane/0001_shell_prefs.sql`
- `console/drizzle/0001_initial.sql`
- `console/drizzle/0002_tasks_waves_thread_entries.sql`
- `console/drizzle/0003_realtime_tool_call_lifecycle.sql`
- `console/drizzle/0004_add_sla_limit_minutes.sql`
- `console/drizzle/0005_audit_chain_hashes.sql`
- `console/drizzle/0006_add_tracker_sync.sql`
- `console/drizzle/0007_add_search_filters_table.sql`
- `console/drizzle/0008_add_snapshots_table.sql`
- `console/drizzle/0009_add_approvals_table.sql`
- `console/drizzle/0010_add_budgets_table.sql`
- `console/drizzle/0011_add_evidence_table.sql`
- `console/drizzle/0012_add_decisions_and_probes_tables.sql`
- `console/drizzle/0013_add_subscriptions_table.sql`
- `console/drizzle/0014_add_dashboards_table.sql`
- `console/drizzle/0015_add_entry_attribution.sql`
- `console/drizzle/0016_add_templates_table.sql`
- `console/drizzle/0017_add_event_bus_tables.sql`
- `console/drizzle/0018_add_consumers_and_rules_tables.sql`
- `console/drizzle/0019_add_transport_status_table.sql`
- `console/drizzle/0020_add_tool_status_tables.sql`
- `console/drizzle/0021_add_slash_library_table.sql`
- `console/drizzle/0022_add_swarm_snapshots_and_links_tables.sql`
- `console/drizzle/0023_add_substrate_links_events_and_lane_snapshots.sql`
- `console/drizzle/0024_add_uplift_graphs_table.sql`
- `console/drizzle/0025_add_ci_snapshots_table.sql`
- `console/drizzle/0026_add_ide_shell_tables.sql`
- `console/drizzle/0027_add_issue_trees_table_wave36.sql`
- `console/drizzle/0028_add_dataplane_realm_core_order_tables_wave37.sql`
- `console/drizzle/0029_add_browser_pages_and_router_status_tables.sql`
- `console/drizzle/0030_add_bendsql_results_and_notification_prefs.sql`
- `console/drizzle/0031_add_anchor_attempts_table.sql`
- `console/drizzle/0032_add_view_prefs_table.sql`
- `console/drizzle/0033_add_tool_probe_state_table.sql`
- `console/drizzle/0034_dashboard_categories_and_greptile_font_default.sql`
- `console/drizzle/0035_add_hitl_cards_and_notifications.sql`
- `console/drizzle/0036_add_board_columns_and_prefs.sql`
- `console/drizzle/0037_add_ci_snapshot_started_at_and_read_error.sql`
- `console/drizzle/0038_add_outbox_table_wave_event_architecture_w1.sql`
- `console/drizzle/0039_add_herdr_snapshots_and_terminal_chunks.sql`
- `console/drizzle/0040_add_terminal_input_requests_wave6.sql`
- `console/drizzle/0041_add_bridge_projection_tables.sql`
- `console/drizzle/0042_add_exit_code_and_batch_id_to_thread_entries.sql`
- `console/drizzle/0043_add_task_follow_id.sql`
- `console/drizzle/0044_add_search_filter_status_and_date_range.sql`
- `console/drizzle/0045_add_template_usage_counts.sql`
- `console/eslint.config.mjs`
- `console/vitest.config.ts`
- `console/vitest.setup.ts`
