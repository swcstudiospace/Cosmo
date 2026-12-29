<!-- openwiki:v1 {"module":"cosmo_host/priv","sourcesHash":"c15643ca69217a50f2d7e99ce744c74e40681f2ad20c8ed899208aea0b7675e0","sourceSha":"4b6dd21e6866eef2fb6ff158b6f00cdf26520301","sources":["cosmo_host/priv/board/ddl/0001_board_core.sql"]} -->
# cosmo_host/priv

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This file defines the persistent storage schema for the board feature's tasks, waves, thread entries, and mirror state.

## Interface

`cosmo_host/priv/board/ddl/0001_board_core.sql` exports no functions; it contains four `CREATE TABLE IF NOT EXISTS` statements defining `board_tasks`, `board_waves`, `board_thread_entries`, and `board_mirror` with the columns listed under Contracts. No caller code is present in this file; a header comment names `CosmoHost.Board.ensure_tables/0` as the applier and the `kanbanos_bridge` database as the target, but neither appears in the SQL itself, which has no database selection or schema qualifier.

## Contracts

All columns use only `BIGINT` or `STRING` types with explicit `NOT NULL` or `NULL` markers; there are no primary keys, unique constraints, foreign keys, check constraints, defaults, or indexes in any table, so uniqueness of `id`, referential integrity of `task_id`, and any value formats are not enforced by this DDL.

`board_tasks` requires `id`, `title`, `prompt`, `created_at`, and `updated_at`; `uplifted_prompt`, `status_override`, `sla_limit_minutes`, `chain_head_hash`, `chain_head_entry_id`, `chain_genesis_entry_id`, `chain_checkpoint`, and `tracker_sync` are nullable. `board_waves` requires all of `id`, `task_id`, `wave_position`, `title`, `detail`, `status`, `created_at`, `updated_at`, and `status_changed_at`. `board_thread_entries` requires `id`, `task_id`, `kind`, `author`, `body`, and `created_at`; `tool_name`, `tool_status`, `call_summary`, `seat`, `session_id`, `model`, `started_at`, `completed_at`, `duration_ms`, `heartbeat_at`, `prev_hash`, and `entry_hash` are nullable. `board_mirror` requires only `id`; `exported_at`, `mirrored_at`, and `pending_exported_at` are nullable, and nothing in the DDL enforces the single-row `id 1` shape described in its comment.

All timestamps and hashes are stored as `STRING`, so no date, hash, or status vocabulary is validated here. `CREATE TABLE IF NOT EXISTS` makes re-execution a no-op for tables that already exist; it does not reconcile an existing table whose columns differ from these definitions.

## Connections

The SQL depends on nothing else in the file: there are no references between tables, no joins, views, triggers, or seed data. Any link between `board_waves.task_id` or `board_thread_entries.task_id` and `board_tasks.id`, and any ordering by `wave_position`, must be maintained by code outside this file, which is not shown here.

## Review notes

Check any column addition or type change against the fact that existing deployments' tables will not be altered by `IF NOT EXISTS`, so a changed definition may silently not take effect. Check nullable-to-required changes on `chain_head_hash`, `entry_hash`, `prev_hash`, and the `board_mirror` timestamp columns, since existing rows may hold `NULL`. Check whether new uniqueness or single-row assumptions for `id` are enforced elsewhere before relying on them, because this DDL does not enforce them.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/board/ddl/0001_board_core.sql`
