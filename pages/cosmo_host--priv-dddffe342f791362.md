<!-- openwiki:v1 {"module":"cosmo_host/priv","sourcesHash":"82b576a379b08231a8b0793cc0d5c77ca97fea54924b21007baa4fa8b3c085fc","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/priv/board/ddl/0001_board_core.sql"]} -->
# cosmo_host/priv

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/priv/board/ddl/0001_board_core.sql` defines the storage schema for board tasks, their waves, and their thread entries.

## Interface

The file contains three `CREATE TABLE IF NOT EXISTS` statements, with no other code definitions:

| Table | Purpose by column shape |
|---|---|
| `board_tasks` | 13 columns: `id`, `title`, `prompt`, optional uplift / status-override / SLA fields, optional hash-chain head and checkpoint fields, optional `tracker_sync`, and `created_at` / `updated_at` |
| `board_waves` | 9 columns: `id`, `task_id`, `wave_position`, `title`, `detail`, `status`, plus `created_at` / `updated_at` / `status_changed_at` |
| `board_thread_entries` | 18 columns: `id`, `task_id`, `kind`, `author`, `body`, optional tool / seat / session / model and timing fields, optional `prev_hash` / `entry_hash`, and `created_at` |

No caller is implemented in this file. A header comment names `CosmoHost.Board.ensure_tables/0` as the applier, but that relationship is not shown in the SQL itself.

## Contracts

- Only column types used are `BIGINT` and `STRING`.
- `board_tasks`: `id`, `title`, `prompt`, `created_at`, and `updated_at` are `NOT NULL`; uplift, override, SLA, chain, and tracker columns are nullable.
- `board_waves`: all columns are `NOT NULL`, including `task_id`, `wave_position`, `status`, and all three timestamps.
- `board_thread_entries`: `id`, `task_id`, `kind`, `author`, `body`, and `created_at` are `NOT NULL`; tool, seat, session, model, timing, heartbeat, and hash columns are nullable.
- All timestamps (`created_at`, `updated_at`, `status_changed_at`, `started_at`, `completed_at`, `heartbeat_at`) are stored as `STRING`, not a temporal type, so the DDL performs no format validation on them.
- No `PRIMARY KEY`, `UNIQUE`, `FOREIGN KEY`, `CHECK`, `DEFAULT`, index, or auto-increment is declared on any table, so uniqueness of `id`, referential integrity of `task_id`, and valid `status` / `kind` values are not enforced by this DDL.
- Because each statement uses `IF NOT EXISTS`, re-applying the file does not alter a table that already exists, even if its existing definition differs from this one.

## Connections

- Table names are unqualified, so which database the tables are created in depends entirely on the executor's ambient database context; no database is selected in this file.
- There are no cross-table constraints declared here, so any relationship between `board_waves.task_id` / `board_thread_entries.task_id` and `board_tasks.id` must be handled outside this file.
- Hash-chain continuity (`chain_head_hash`, `chain_genesis_entry_id`, `prev_hash`, `entry_hash`, `chain_checkpoint`) is represented only as nullable columns; ordering and hash correctness are not enforced by the schema.

## Review notes

- Changing a column here will not take effect on already-created tables because of `IF NOT EXISTS`; check that schema changes are delivered another way.
- Adding a `NOT NULL` column without a default can break existing insert paths; confirm writers populate it.
- Do not assume `id` uniqueness, task-wave/thread referential integrity, or timestamp/hash formats are guaranteed by the database — verify the enforcing code when changing writers or readers.
- Widening or renaming `status`, `kind`, hash, or timestamp-as-string fields needs checking against any code that parses or compares those strings, since the DDL accepts any string value.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/board/ddl/0001_board_core.sql`
