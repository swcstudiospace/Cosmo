-- Board core tables (console migration T1), in the ledger's database
-- (kanbanos_bridge). Applied by CosmoHost.Board.ensure_tables/0, one
-- statement at a time. Additive only: rollback is DROP of these five.
-- Timestamps are the export's ISO-8601 strings, kept verbatim (the
-- chain hashes cover createdAt in epoch milliseconds).
CREATE TABLE IF NOT EXISTS board_tasks (
  id BIGINT NOT NULL,
  title STRING NOT NULL,
  prompt STRING NOT NULL,
  uplifted_prompt STRING NULL,
  status_override STRING NULL,
  sla_limit_minutes BIGINT NULL,
  chain_head_hash STRING NULL,
  chain_head_entry_id BIGINT NULL,
  chain_genesis_entry_id BIGINT NULL,
  chain_checkpoint STRING NULL,
  tracker_sync STRING NULL,
  created_at STRING NOT NULL,
  updated_at STRING NOT NULL
);

CREATE TABLE IF NOT EXISTS board_waves (
  id BIGINT NOT NULL,
  task_id BIGINT NOT NULL,
  wave_position BIGINT NOT NULL,
  title STRING NOT NULL,
  detail STRING NOT NULL,
  status STRING NOT NULL,
  created_at STRING NOT NULL,
  updated_at STRING NOT NULL,
  status_changed_at STRING NOT NULL
);

CREATE TABLE IF NOT EXISTS board_thread_entries (
  id BIGINT NOT NULL,
  task_id BIGINT NOT NULL,
  kind STRING NOT NULL,
  author STRING NOT NULL,
  body STRING NOT NULL,
  tool_name STRING NULL,
  tool_status STRING NULL,
  call_summary STRING NULL,
  seat STRING NULL,
  session_id STRING NULL,
  model STRING NULL,
  started_at STRING NULL,
  completed_at STRING NULL,
  duration_ms BIGINT NULL,
  heartbeat_at STRING NULL,
  prev_hash STRING NULL,
  entry_hash STRING NULL,
  created_at STRING NOT NULL
);

-- One row (id 1): the mirrored export's stamp. pending_exported_at is
-- set while an import has started and not finished.
CREATE TABLE IF NOT EXISTS board_mirror (
  id BIGINT NOT NULL,
  exported_at STRING NULL,
  mirrored_at STRING NULL,
  pending_exported_at STRING NULL
);

-- Idempotency-Key -> the row a write starts with (row_id: a task, wave
-- or entry id, by kind). Written before that row.
CREATE TABLE IF NOT EXISTS board_idempotency (
  id BIGINT NOT NULL,
  idem_key STRING NOT NULL,
  kind STRING NOT NULL,
  task_id BIGINT NOT NULL,
  row_id BIGINT NOT NULL
);
