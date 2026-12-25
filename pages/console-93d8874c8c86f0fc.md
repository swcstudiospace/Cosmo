<!-- openwiki:v1 {"module":"console","sourcesHash":"572675da507cacb7fb1661b75682d4c3e2ec3ff2cbcd6e711b5e5b98578e06bf","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["console/drizzle-plane/0001_shell_prefs.sql","console/drizzle/0001_initial.sql","console/drizzle/0002_tasks_waves_thread_entries.sql","console/drizzle/0003_realtime_tool_call_lifecycle.sql","console/drizzle/0004_add_sla_limit_minutes.sql","console/drizzle/0005_audit_chain_hashes.sql","console/drizzle/0006_add_tracker_sync.sql","console/drizzle/0007_add_search_filters_table.sql","console/drizzle/0008_add_snapshots_table.sql","console/drizzle/0009_add_approvals_table.sql","console/drizzle/0010_add_budgets_table.sql","console/drizzle/0011_add_evidence_table.sql","console/drizzle/0012_add_decisions_and_probes_tables.sql","console/drizzle/0013_add_subscriptions_table.sql","console/drizzle/0014_add_dashboards_table.sql","console/drizzle/0015_add_entry_attribution.sql","console/drizzle/0016_add_templates_table.sql","console/drizzle/0017_add_event_bus_tables.sql","console/drizzle/0018_add_consumers_and_rules_tables.sql","console/drizzle/0019_add_transport_status_table.sql","console/drizzle/0020_add_tool_status_tables.sql","console/drizzle/0021_add_slash_library_table.sql","console/drizzle/0022_add_swarm_snapshots_and_links_tables.sql","console/drizzle/0023_add_substrate_links_events_and_lane_snapshots.sql","console/drizzle/0024_add_uplift_graphs_table.sql","console/drizzle/0025_add_ci_snapshots_table.sql","console/drizzle/0026_add_ide_shell_tables.sql","console/drizzle/0027_add_issue_trees_table_wave36.sql","console/drizzle/0028_add_bus_events_seq_unique_indexes.sql","console/drizzle/0029_library_state.sql","console/drizzle/0030_templates_name_unique.sql","console/drizzle/0031_waves_status_changed_at.sql","console/drizzle/0032_deleted_tasks.sql","console/drizzle/0033_swarm_links_unique.sql","console/scripts/plane-smoke.ts","console/scripts/vendor-registries.mjs","console/scripts/verify-deploy-anchor.mjs","console/scripts/verify-sdk-anchor.mjs","console/scripts/verify-vendor-sdk.mjs"]} -->
# console

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module defines the console's persistent schemas and its standalone apply, vendoring, and verification scripts.

## Interface

- No given file exports names; the SQL files are data definitions and the `.ts`/`.mjs` files are executable scripts.
- `console/drizzle-plane/0001_shell_prefs.sql` defines `omega_console.shell_prefs(actor, nav_width, nav_collapsed, last_view, updated_at)` in Databend SQL.
- `console/drizzle/0001_initial.sql` through `console/drizzle/0033_swarm_links_unique.sql` define and alter the local schema. Core tables are `tasks`, `waves`, and `thread_entries` in `console/drizzle/0002_tasks_waves_thread_entries.sql`; later files add `search_filters`, `snapshots`, `approvals`, `budgets`, `evidence`, `decisions`, `probes`, `subscriptions`, `dashboards`, `templates`, `bus_events`, `dead_letters`, `consumers`, `consumer_rules`, `transport_status`, `tool_status`, `tool_refresh_requests`, `slash_library`, `swarm_snapshots`, `swarm_links`, `substrate_links`, `substrate_events`, `lane_snapshots`, `uplift_graphs`, `ci_snapshots`, `repo_trees`, `repo_files`, `terminal_requests`, `issue_trees`, `library_state`, and `deleted_tasks`, plus columns on `tasks`, `waves`, and `thread_entries`.
- `console/scripts/plane-smoke.ts` imports `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish` from `../server/src/plane`, reads `console/drizzle-plane/0001_shell_prefs.sql`, and posts each statement to `${DATABEND_HTTP_URL}/v1/query`.
- `console/scripts/vendor-registries.mjs` reads `registries/pins.json`, dispatches per-project extractors by `pin.method`, and writes `registries/<​key>/commands.manifest.json` plus `registries/index.json`.
- `console/scripts/verify-deploy-anchor.mjs`, `console/scripts/verify-sdk-anchor.mjs`, and `console/scripts/verify-vendor-sdk.mjs` expose only command-line entry points; their helper functions are file-local.

## Contracts

- Most columns are `NOT NULL`; stated defaults include `waves.status='running'`, `waves.detail=''`, `approvals.status='pending'`, `budgets`-adjacent event `schema_version=1`, `consumers.cursor=0`, `consumers.enabled=1`, `terminal_requests.status='queued'`, and `waves.status_changed_at=0` before backfill in `console/drizzle/0031_waves_status_changed_at.sql`.
- Unique indexes enforce one row per key for `budgets(task_id)`, `consumers(name)`, `tool_status(tool_key)`, `repo_files(root_label, path)`, `substrate_links(task_id)`, `bus_events(global_seq)`, `bus_events(task_id, task_seq)`, `templates(name)`, and `swarm_links(task_id, correlation_id)`.
- `console/drizzle/0002_tasks_waves_thread_entries.sql` drops `entries` and `entry_details` if present before recreating the task schema.
- `console/scripts/plane-smoke.ts` exits `1` if a DDL statement fails, if the write/read round-trip is not `plane === "live"` with `navWidth === 232`, or if publish is not live.
- `console/scripts/vendor-registries.mjs` throws on non-40-hex pins, unsafe `sourceRepo`/remote paths, unsafe `pin.key`, unknown methods, missing entry names, or zero entries; undeclared failures are collected and cause exit `1`, while `expectGap` projects write a `status: "gap"` manifest with zero entries.
- All three verify scripts call `fail`/`process.exit(1)` on pin-format, hash, lockfile, manifest, path-confinement, or self-target violations. `console/scripts/verify-sdk-anchor.mjs` exits `0` when neither supplied pin file exists, and exits `0` on a match to either supplied pin.

## Connections

- `console/scripts/plane-smoke.ts` depends on Bun file reading, `fetch`, `AbortSignal.timeout`, environment variables `DATABEND_HTTP_URL`, `DATABEND_USER`, and `DATABEND_PASSWORD`, and the imported plane functions.
- `console/scripts/vendor-registries.mjs` depends on Node `child_process`, `fs`, `os`, and `path`; on external `git`, `gh`, and `python3` commands; on `~/workspace/vps-ssh/vps-ssh.sh`; and on local clones, helper paths, and `registries/pins.json` values supplied per pin.
- The verify scripts depend on Node `crypto`, `fs`, `path`, `url`, and, in `console/scripts/verify-vendor-sdk.mjs`, `zlib` gunzip plus `vendor/space-sdk.tgz`, `vendor/space-sdk.sha512`, `vendor/space-sdk.contents.json`, and `bun.lock`.

## Review notes

- Check migration order and `--&​gt; statement-breakpoint` separation, and confirm any new unique index is preceded by the deduplication or renumbering its data requires, as in `console/drizzle/0028_add_bus_events_seq_unique_indexes.sql`, `console/drizzle/0030_templates_name_unique.sql`, and `console/drizzle/0033_swarm_links_unique.sql`.
- In `console/drizzle/0028_add_bus_events_seq_unique_indexes.sql`, verify `global_seq`/`task_seq` are reassigned by insertion `id`, consumer and rule cursors are remapped through `__seq_remap`, and out-of-range cursors clamp to the event count.
- In verify-script changes, check that every failure path still exits non-zero, no file is written, tarball bytes are hashed or parsed in-process without extraction, and the target-tarball resolution in `console/scripts/verify-deploy-anchor.mjs` still rejects the script's own tree, its own tarball, and `file:` paths resolving outside the target tree.
- In `console/scripts/vendor-registries.mjs` changes, check that pin, repo, path, and key validation runs before any `mkdirSync`/`writeFileSync` for that project, and that a failed non-gap extraction does not fabricate a manifest or index row.

<!-- openwiki:generated -->

## Files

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
- `console/drizzle/0028_add_bus_events_seq_unique_indexes.sql`
- `console/drizzle/0029_library_state.sql`
- `console/drizzle/0030_templates_name_unique.sql`
- `console/drizzle/0031_waves_status_changed_at.sql`
- `console/drizzle/0032_deleted_tasks.sql`
- `console/drizzle/0033_swarm_links_unique.sql`
- `console/scripts/plane-smoke.ts`
- `console/scripts/vendor-registries.mjs`
- `console/scripts/verify-deploy-anchor.mjs`
- `console/scripts/verify-sdk-anchor.mjs`
- `console/scripts/verify-vendor-sdk.mjs`
