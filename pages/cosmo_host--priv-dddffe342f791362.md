<!-- openwiki:v1 {"module":"cosmo_host/priv","sourcesHash":"bfec0acee6a3455cdd5446cb396fafae7ac513ceae7fc39609cad76bf28d8ffa","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":["cosmo_host/priv/board/ddl/0001_board_core.sql"]} -->
# cosmo_host/priv

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/priv/board/ddl/0001_board_core.sql` defines the board storage schema as five tables created with `CREATE TABLE IF NOT EXISTS`.

## Interface

The shown file defines no functions, procedures, or views. Its exported surface is the following tables and columns:

- `board_tasks`: `id`, `title`, `prompt`, `uplifted_prompt`, `status_override`, `sla_limit_minutes`, `chain_head_hash`, `chain_head_entry_id`, `chain_genesis_entry_id`, `chain_checkpoint`, `tracker_sync`, `created_at`, `updated_at`
- `board_waves`: `id`, `task_id`, `wave_position`, `title`, `detail`, `status`, `created_at`, `updated_at`, `status_changed_at`
- `board_thread_entries`: `id`, `task_id`, `kind`, `author`, `body`, `tool_name`, `tool_status`, `call_summary`, `seat`, `session_id`, `model`, `started_at`, `completed_at`, `duration_ms`, `heartbeat_at`, `prev_hash`, `entry_hash`, `created_at`
- `board_mirror`: `id`, `exported_at`, `mirrored_at`, `pending_exported_at`
- `board_idempotency`: `id`, `idem_key`, `kind`, `task_id`, `row_id`

A header comment names `CosmoHost.Board.ensure_tables/0` as the applier, but no caller code is shown in this file.

## Contracts

The DDL assigns `BIGINT` to identifiers, positions, limits, durations, and hash-link identifiers such as `chain_head_entry_id` and `row_id`, and `STRING` to all other fields, including every timestamp and hash. `NOT NULL` is declared for all columns of `board_tasks`, `board_waves`, and `board_idempotency`; for `board_thread_entries`, only `id`, `task_id`, `kind`, `author`, `body`, and `created_at` are `NOT NULL`; for `board_mirror`, only `id` is `NOT NULL`, with `exported_at`, `mirrored_at`, and `pending_exported_at` nullable.

The shown DDL declares no `PRIMARY KEY`, `UNIQUE`, `FOREIGN KEY`, `CHECK`, `DEFAULT`, index, or auto-generation clause. It therefore does not, by itself, enforce unique `id` or `idem_key` values, valid `task_id` references, permitted `status` or `kind` values, ordering by `wave_position`, or a limit of one row in `board_mirror`.

Because every statement uses `IF NOT EXISTS`, re-running a statement against an existing table does not alter that table's existing columns.

## Connections

The executable DDL references no other tables, schemas, or external systems and declares no foreign keys between the five tables; linkage is only by shared columns such as `task_id`, `row_id`, `prev_hash`, and `chain_head_entry_id`. A header comment names a database, but the DDL itself contains no database selection or qualification.

## Review notes

When this file changes, check whether changed column types or nullability will reach already-created tables, given the `IF NOT EXISTS` form. Check any added reliance on uniqueness, referential integrity, single-row behaviour, timestamp format, status vocabularies, or hash-chain ordering, since none of those are enforced by the shown schema. Also check writers that populate the many nullable `board_thread_entries` fields and the nullable mirror stamps, because the DDL permits those fields to be absent.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/board/ddl/0001_board_core.sql`
