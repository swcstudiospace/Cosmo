<!-- openwiki:v1 {"module":"console","sourcesHash":"d0990d506578277f075711df6b61d077932fedfda3ef03779e049c12a59505e1","sourceSha":"437250e83ae5737485b9ade2fd42c9ac6a042d09","sources":["console/client/build.mjs","console/client/src/api.ts","console/client/src/globals.d.ts","console/client/src/jest-dom.d.ts","console/client/src/main.tsx","console/drizzle-plane/0001_shell_prefs.sql","console/drizzle/0001_initial.sql","console/drizzle/0002_tasks_waves_thread_entries.sql","console/drizzle/0003_realtime_tool_call_lifecycle.sql","console/drizzle/0004_add_sla_limit_minutes.sql","console/drizzle/0005_audit_chain_hashes.sql","console/drizzle/0006_add_tracker_sync.sql","console/drizzle/0007_add_search_filters_table.sql","console/drizzle/0008_add_snapshots_table.sql","console/drizzle/0009_add_approvals_table.sql","console/drizzle/0010_add_budgets_table.sql","console/drizzle/0011_add_evidence_table.sql","console/drizzle/0012_add_decisions_and_probes_tables.sql","console/drizzle/0013_add_subscriptions_table.sql","console/drizzle/0014_add_dashboards_table.sql","console/drizzle/0015_add_entry_attribution.sql","console/drizzle/0016_add_templates_table.sql","console/drizzle/0017_add_event_bus_tables.sql","console/drizzle/0018_add_consumers_and_rules_tables.sql","console/drizzle/0019_add_transport_status_table.sql","console/drizzle/0020_add_tool_status_tables.sql","console/drizzle/0021_add_slash_library_table.sql","console/drizzle/0022_add_swarm_snapshots_and_links_tables.sql","console/drizzle/0023_add_substrate_links_events_and_lane_snapshots.sql","console/drizzle/0024_add_uplift_graphs_table.sql","console/drizzle/0025_add_ci_snapshots_table.sql","console/drizzle/0026_add_ide_shell_tables.sql","console/drizzle/0027_add_issue_trees_table_wave36.sql","console/drizzle/0028_add_dataplane_realm_core_order_tables_wave37.sql","console/drizzle/0029_add_browser_pages_and_router_status_tables.sql","console/drizzle/0030_add_bendsql_results_and_notification_prefs.sql","console/drizzle/0031_add_anchor_attempts_table.sql","console/drizzle/0032_add_view_prefs_table.sql","console/drizzle/0033_add_tool_probe_state_table.sql","console/drizzle/0034_dashboard_categories_and_greptile_font_default.sql","console/drizzle/0035_add_hitl_cards_and_notifications.sql","console/drizzle/0036_add_board_columns_and_prefs.sql","console/drizzle/0037_add_ci_snapshot_started_at_and_read_error.sql","console/drizzle/0038_add_outbox_table_wave_event_architecture_w1.sql","console/drizzle/0039_add_herdr_snapshots_and_terminal_chunks.sql","console/drizzle/0040_add_terminal_input_requests_wave6.sql","console/drizzle/0041_add_bridge_projection_tables.sql","console/drizzle/0042_add_exit_code_and_batch_id_to_thread_entries.sql","console/drizzle/0043_add_task_follow_id.sql","console/drizzle/0044_add_search_filter_status_and_date_range.sql","console/drizzle/0045_add_template_usage_counts.sql","console/eslint.config.mjs","console/scripts/plane-smoke.ts","console/scripts/vendor-registries.mjs","console/scripts/verify-deploy-anchor.mjs","console/scripts/verify-sdk-anchor.mjs","console/scripts/verify-vendor-sdk.mjs","console/vitest.config.ts","console/vitest.setup.ts"]} -->
# console

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

The `console` module is a React client, database schema history, and operator scripts for building, persisting, and verifying a console space.

## Interface

- `console/client/build.mjs` exports nothing; it top-level awaits `buildClient()` from `@​hatch/space-sdk/build`.
- `console/client/src/api.ts` exports `api` from `createActionClient<​typeof Actions>()` and re-exports the types `ApiRequest` and `ApiResponse`; `Actions` is imported as `import type` from `../../server/src/actions`.
- `console/client/src/main.tsx` exports nothing; it renders `App` into the element matching `[data-generated-space-root]` under `StrictMode`, `QueryClientProvider` with `spaceQueryClient`, and a `div` with class `hatch-space-root` and attribute `data-hatch-space-root`.
- `console/client/src/globals.d.ts` declares module `*.css`; `console/client/src/jest-dom.d.ts` and `console/vitest.setup.ts` import `@​testing-library/jest-dom/vitest`.
- `console/drizzle/*.sql` and `console/drizzle-plane/0001_shell_prefs.sql` are sequential DDL files, not code interfaces; later files alter or drop tables created by earlier files.
- Executable scripts: `console/scripts/plane-smoke.ts` takes configuration from environment variables, `console/scripts/vendor-registries.mjs` reads `registries/pins.json`, `console/scripts/verify-deploy-anchor.mjs` takes `[--pin <​base64-sha512>] <​target>` or `VERIFY_DEPLOY_ANCHOR_SHA512`, `console/scripts/verify-sdk-anchor.mjs` takes `<​tarball> [pinFile] [pendingPinFile]`, and `console/scripts/verify-vendor-sdk.mjs` takes no arguments.

## Contracts

- `console/client/src/main.tsx` throws `Error("missing generated space root element")` if the root selector matches nothing.
- `console/drizzle/0001_initial.sql` through `console/drizzle/0045_add_template_usage_counts.sql` enforce the column constraints written in each file, including `NOT NULL` columns, defaults such as `waves.status` default `'running'`, and unique indexes including `budgets_task_id_unique`, `consumers_name_unique`, `tool_status_tool_key_unique`, `substrate_links_task_id_unique`, `repo_files_root_path_unique`, and `tasks_follow_id_unique`.
- `console/drizzle-plane/0001_shell_prefs.sql` creates database `omega_console` and table `omega_console.shell_prefs` with non-null `actor`, `nav_width`, `nav_collapsed`, `last_view`, and `updated_at` if not already present.
- `console/scripts/plane-smoke.ts` exits `1` if any DDL statement fails, if saved or read shell prefs do not report `plane: "live"` with `navWidth` `232`, or if `planePublish` does not report `plane: "live"`; it prints `PLANE SMOKE PASS` only after all three succeed.
- `console/scripts/vendor-registries.mjs` throws unless `pinnedCommit` matches a 40-hex pattern where checked, `sourceRepo` is a two-segment slug, remote paths match its allowlist pattern, and each `pin.key` is a single segment resolving directly under `registries/`; a non-gap extraction failure writes no manifest for that project, preserves any previous manifest row in the index if readable, and exits `1` after writing `registries/index.json`.
- `console/scripts/verify-vendor-sdk.mjs` exits `1` unless the tarball sha512 equals `vendor/space-sdk.sha512`, `bun.lock` contains `sha512-<​pin>`, and every regular, non-absolute, non-`..`, non-backslash member's sha256 matches `vendor/space-sdk.contents.json` with no extra or missing files.
- `console/scripts/verify-sdk-anchor.mjs` exits `0` with a bootstrap message when neither supplied pin file exists, otherwise exits `1` unless the tarball sha512 equals the current or pending pin.
- `console/scripts/verify-deploy-anchor.mjs` exits `1` on a malformed or disagreeing out-of-band pin, a repo or target hash mismatch, a target equal to its own `console/` tree or its own tarball, or a `file:` dependency resolving outside the target tree.
- `console/eslint.config.mjs` applies `max-lines` `500` to `client/src` and `server/src`, with higher caps only for `client/src/App.tsx` (`31643`), `server/src/actions.ts` (`26474`), `server/src/schema.ts` (`1663`), and `server/src/logic.test.ts` (`566`), and applies the type-checked unsafe and floating-promise rules only to the listed modular client directories and `server/src/logic.ts`, `server/src/plane.ts`, and `server/src/redact.ts`.

## Connections

- The client depends on `@​hatch/space-sdk/build`, `@​hatch/space-sdk/client`, `react`, `react-dom/client`, and `@​tanstack/react-query`.
- `console/scripts/plane-smoke.ts` depends on `server/src/plane` (`planeGetShellPrefs`, `planeSaveShellPrefs`, `planePublish`), a Databend HTTP endpoint from `DATABEND_HTTP_URL` defaulting to `[link removed]`, and `console/drizzle-plane/0001_shell_prefs.sql`.
- `console/scripts/vendor-registries.mjs` depends on `git`, `gh`, `python3`, a VPS SSH wrapper at `~/workspace/vps-ssh/vps-ssh.sh`, and local clones or helpers named in each pin.
- The verify scripts depend on `vendor/space-sdk.tgz`, `vendor/space-sdk.sha512`, `vendor/space-sdk.contents.json`, and `bun.lock` under `console/`.
- `console/vitest.config.ts` runs only `client/src/**/*.test.{ts,tsx}` under `jsdom` and inlines `@​hatch/space-sdk` in the test server dependencies.

## Review notes

- Check that `console/client/src/api.ts` keeps the `Actions` import type-only, and that `console/client/src/main.tsx` keeps the `QueryClientProvider`, `hatch-space-root` class, and `data-hatch-space-root` attribute together.
- Check new migrations against all prior files in numeric order for dropped tables, added columns, backfills such as the `thread_entries` and `tasks.follow_id` updates, and index name collisions.
- Check pin, manifest, or tarball changes across `vendor/space-sdk.sha512`, `vendor/space-sdk.contents.json`, and `bun.lock` together, and run all three verify scripts that apply.
- Check that changes to `console/scripts/vendor-registries.mjs` keep the commit, slug, remote-path, and pin-key validations before any interpolation into `git`, `gh`, or SSH arguments, and keep the no-write-on-failure path for non-gap projects.
- Check that raised `max-lines` caps or widened restricted-import patterns in `console/eslint.config.mjs` are intentional, since the config enforces transport, feature, and framework boundaries per directory.

<!-- openwiki:generated -->

## Files

- `console/client/build.mjs`
- `console/client/src/api.ts`
- `console/client/src/globals.d.ts`
- `console/client/src/jest-dom.d.ts`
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
- `console/eslint.config.mjs`
- `console/scripts/plane-smoke.ts`
- `console/scripts/vendor-registries.mjs`
- `console/scripts/verify-deploy-anchor.mjs`
- `console/scripts/verify-sdk-anchor.mjs`
- `console/scripts/verify-vendor-sdk.mjs`
- `console/vitest.config.ts`
- `console/vitest.setup.ts`
