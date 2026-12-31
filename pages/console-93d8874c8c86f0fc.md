<!-- openwiki:v1 {"module":"console","sourcesHash":"ccc43bc2097428670f7b97ad495ade403c5125038c9f5d3bc086c5cbf736283f","sourceSha":"d6aa3a1a6f326e665346b74166a2aa0b5ebcab4a","sources":["console/client/build.mjs","console/client/src/api.ts","console/client/src/globals.d.ts","console/client/src/main.tsx","console/drizzle-plane/0001_shell_prefs.sql","console/drizzle/0001_initial.sql","console/drizzle/0002_tasks_waves_thread_entries.sql","console/drizzle/0003_realtime_tool_call_lifecycle.sql","console/drizzle/0004_add_sla_limit_minutes.sql","console/drizzle/0005_audit_chain_hashes.sql","console/drizzle/0006_add_tracker_sync.sql","console/drizzle/0007_add_search_filters_table.sql","console/drizzle/0008_add_snapshots_table.sql","console/drizzle/0009_add_approvals_table.sql","console/drizzle/0010_add_budgets_table.sql","console/drizzle/0011_add_evidence_table.sql","console/drizzle/0012_add_decisions_and_probes_tables.sql","console/drizzle/0013_add_subscriptions_table.sql","console/drizzle/0014_add_dashboards_table.sql","console/drizzle/0015_add_entry_attribution.sql","console/drizzle/0016_add_templates_table.sql","console/drizzle/0017_add_event_bus_tables.sql","console/drizzle/0018_add_consumers_and_rules_tables.sql","console/drizzle/0019_add_transport_status_table.sql","console/drizzle/0020_add_tool_status_tables.sql","console/drizzle/0021_add_slash_library_table.sql","console/drizzle/0022_add_swarm_snapshots_and_links_tables.sql","console/drizzle/0023_add_substrate_links_events_and_lane_snapshots.sql","console/drizzle/0024_add_uplift_graphs_table.sql","console/drizzle/0025_add_ci_snapshots_table.sql","console/drizzle/0026_add_ide_shell_tables.sql","console/drizzle/0027_add_issue_trees_table_wave36.sql","console/drizzle/0028_add_dataplane_realm_core_order_tables_wave37.sql","console/drizzle/0029_add_browser_pages_and_router_status_tables.sql","console/drizzle/0030_add_bendsql_results_and_notification_prefs.sql","console/drizzle/0031_add_anchor_attempts_table.sql","console/drizzle/0032_add_view_prefs_table.sql","console/drizzle/0033_add_tool_probe_state_table.sql","console/drizzle/0034_dashboard_categories_and_greptile_font_default.sql","console/drizzle/0035_add_hitl_cards_and_notifications.sql","console/drizzle/0036_add_board_columns_and_prefs.sql","console/drizzle/0037_add_ci_snapshot_started_at_and_read_error.sql","console/drizzle/0038_add_outbox_table_wave_event_architecture_w1.sql","console/drizzle/0039_add_herdr_snapshots_and_terminal_chunks.sql","console/drizzle/0040_add_terminal_input_requests_wave6.sql","console/drizzle/0041_add_bridge_projection_tables.sql","console/drizzle/0042_add_exit_code_and_batch_id_to_thread_entries.sql","console/drizzle/0043_add_task_follow_id.sql","console/drizzle/0044_add_search_filter_status_and_date_range.sql","console/drizzle/0045_add_template_usage_counts.sql","console/scripts/plane-smoke.ts","console/scripts/vendor-registries.mjs","console/scripts/verify-deploy-anchor.mjs","console/scripts/verify-sdk-anchor.mjs","console/scripts/verify-vendor-sdk.mjs"]} -->
# console

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the console space, comprising a React client bundle, SQLite and Databend schema migrations, and operator scripts for data-plane smoke testing, vendoring command registries, and verifying the vendored Space SDK.

## Interface

- `console/client/build.mjs` has no exports; its top level awaits `buildClient()` from `@​hatch/space-sdk/build`.
- `console/client/src/api.ts` exports `api`, created by `createActionClient<​typeof Actions>()`, and re-exports the types `ApiRequest` and `ApiResponse` from `@​hatch/space-sdk/client`. No call site for `api` is shown in the given source.
- `console/client/src/main.tsx` has no exports; it looks up `[data-generated-space-root]`, creates a React root, and renders `App` inside `StrictMode` and `QueryClientProvider` using `spaceQueryClient`, wrapped in a `div` with class `hatch-space-root` and attribute `data-hatch-space-root`.
- `console/client/src/globals.d.ts` declares module `*.css`.
- `console/drizzle/*.sql` and `console/drizzle-plane/0001_shell_prefs.sql` are migration/DDL files with no code exports; they create and alter tables and indexes.
- `console/scripts/plane-smoke.ts`, `console/scripts/vendor-registries.mjs`, `console/scripts/verify-deploy-anchor.mjs`, `console/scripts/verify-sdk-anchor.mjs`, and `console/scripts/verify-vendor-sdk.mjs` are executable top-level scripts configured through process arguments, environment variables, and files on disk.

## Contracts

- `console/client/src/main.tsx` throws `missing generated space root element` when the root selector finds nothing.
- `console/client/src/api.ts` imports `Actions` with `import type` from `console/server/src/actions` (given as `../../server/src/actions`); the runtime import is `createActionClient` from the SDK.
- The core SQLite schema in `console/drizzle/0002_tasks_waves_thread_entries.sql` creates `tasks`, `waves`, and `thread_entries` after dropping `entries` and `entry_details` from `console/drizzle/0001_initial.sql`; later migrations add columns (including tool-call lifecycle, audit hashes, SLA, attribution, board and waiting fields) and tables for filters, snapshots, approvals, budgets, evidence, decisions, probes, subscriptions, dashboards, templates, event bus, consumers, transport/tool status, swarm, substrate, CI, IDE shell, terminal/bridge request queues, outbox, and singleton preference/status rows. Unique indexes enforce one row per key for, among others, `budgets.task_id`, `consumers.name`, `tool_status.tool_key`, `substrate_links.task_id`, `tasks.follow_id`, and `repo_files(root_label, path)`.
- `console/drizzle-plane/0001_shell_prefs.sql` uses `IF NOT EXISTS` for database `omega_console` and table `shell_prefs`, whose columns are all `NOT NULL`.
- `console/scripts/plane-smoke.ts` exits 1 unless Databend DDL succeeds, a shell-prefs write/read round-trip returns `plane: "live"` with `navWidth` 232, and a publish call returns `plane: "live"`; it exits 0 only after printing `PLANE SMOKE PASS`.
- `console/scripts/vendor-registries.mjs` rejects non-40-hex pinned commits, unsafe `owner/repo` slugs, unsafe remote paths, and pin keys that are not a single safe segment under `registries/`. A failed non-gap extraction writes no new manifest for that project (a previous manifest is re-listed in the index when readable), a declared `expectGap` writes a `gap` manifest with zero entries, and any non-gap failure makes the run exit 1 after writing the index.
- `console/scripts/verify-deploy-anchor.mjs` exits 1 on missing or malformed pins, unreadable tarballs, hash mismatches, a target equal to its own console tree, a target tarball that is the repo tarball, or a `file:` dependency resolving outside the target tree; it writes nothing.
- `console/scripts/verify-sdk-anchor.mjs` exits 1 on a missing tarball, malformed pin, or hash matching neither supplied pin; it exits 0 when neither pin file exists, or when the hash matches the current or pending pin.
- `console/scripts/verify-vendor-sdk.mjs` exits 1 unless the tarball sha512 matches `vendor/space-sdk.sha512`, `bun.lock` contains that hash, and every tar member is a regular file with a safe path whose sha256 matches `vendor/space-sdk.contents.json`, with no missing or extra files; base-256 tar size fields and unparsable archives also fail.

## Connections

- Client code depends on `@​hatch/space-sdk/build`, `@​hatch/space-sdk/client`, `react`, `react-dom/client`, and `@​tanstack/react-query`; `console/client/src/main.tsx` also imports `./App` and `./theme.css`, which are not shown.
- `console/scripts/plane-smoke.ts` depends on `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish` from `console/server/src/plane`, on `console/drizzle-plane/0001_shell_prefs.sql`, and on `DATABEND_HTTP_URL`, `DATABEND_USER`, and `DATABEND_PASSWORD` (defaults `[link removed]`, `root`, empty).
- `console/scripts/vendor-registries.mjs` depends on `registries/pins.json`, local git clones, `gh`, `python3`, and `~/workspace/vps-ssh/vps-ssh.sh`, and writes `registries/<​key>/commands.manifest.json` and `registries/index.json`.
- The verify scripts depend on Node `crypto`, `fs`, `path`, and (for `console/scripts/verify-vendor-sdk.mjs`) `zlib`, plus `vendor/space-sdk.tgz`, `vendor/space-sdk.sha512`, `vendor/space-sdk.contents.json`, and `bun.lock`.

## Review notes

- Check that `console/client/src/main.tsx` still renders `App` under `spaceQueryClient` and keeps both the `hatch-space-root` class and `data-hatch-space-root` attribute on the wrapper element, since the given code sets exactly that tree.
- Check new migrations for `NOT NULL` columns without defaults added to existing tables, backfill updates such as those in `console/drizzle/0003_realtime_tool_call_lifecycle.sql` and `console/drizzle/0043_add_task_follow_id.sql`, and whether new unique indexes can collide with existing rows.
- Check that `console/client/src/api.ts` keeps the `Actions` import type-only, so no server runtime is imported by the client entry shown.
- Check validation in `console/scripts/vendor-registries.mjs` before any new interpolation of pin fields into `git`, `gh`, or SSH arguments, and that failure paths still write nothing for failed non-gap projects.
- Check that the verify scripts still hash bytes without extracting or executing tarball contents, and that any new exit-0 path is limited to the bootstrap case in `console/scripts/verify-sdk-anchor.mjs`.

<!-- openwiki:generated -->

## Files

- `console/client/build.mjs`
- `console/client/src/api.ts`
- `console/client/src/globals.d.ts`
- `console/client/src/main.tsx`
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
- `console/scripts/plane-smoke.ts`
- `console/scripts/vendor-registries.mjs`
- `console/scripts/verify-deploy-anchor.mjs`
- `console/scripts/verify-sdk-anchor.mjs`
- `console/scripts/verify-vendor-sdk.mjs`
