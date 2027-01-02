defmodule CosmoHost.DataPlane.Schema do
  @moduledoc """
  GPC Data-Plane Upgrade, Wave 1 (BUILD-PLAN §3.1): the additive
  `kanbanos_bridge` schema for the shared planes.

  Additive only — the kernel schema rule (SPEC §9) applied to the
  Wave 1 surfaces: new tables and new nullable columns, never a
  dropped or altered column, never a shortened anything. Every
  statement is idempotent (`IF NOT EXISTS`), so `ensure_tables/0`
  can run on every boot and in tests exactly like the Data Mesh and
  Event Currents registries do.

  What the Wave 1 inventory found already serving (adopted, not
  duplicated — programme record wave1/WAVE1-INVENTORY.md):

    * `continuum_anchors` — the anchoring-checkpoint table, written
      hourly by `CosmoHost.Anchor.Worker`. §3.1 asks for watermark
      range (window + from/to_seq), canonical hash (root) and status
      — all present — plus a previous-checkpoint hash and a devnet
      transaction reference, which are added here as columns.
    * `continuum_data_products` — the mesh registry, written by
      `CosmoHost.DataMesh.Registry`. §3.1 asks for product, owner,
      schema version and read path; schema version and read path are
      added here as columns. (Per-dataset versions keep living in
      `continuum_data_contracts`, as designed.)

  What did not exist (created here):

    * `continuum_telemetry_span_index` — the telemetry span index:
      one row per span the Wave 0 OTel bridge emits, keyed by the
      invocation id the span and its `continuum_receipts` row share,
      so a span can be found from the ledger without opening the
      collector export. Written through the evidence-path write gate
      (`CosmoHost.DataPlane.WriteGate`, telemetry class — sheddable).

  The same DDL was rehearsed on scratch tables and then applied to
  production `kanbanos_bridge` by the Wave 1 seat before this module
  landed (programme record wave1/WAVE1-RECORD.md); this module is
  the artefact of record so any future boot can re-assert it.
  """

  alias CosmoHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_telemetry_span_index (
        invocation_id      VARCHAR NOT NULL,
        receipt_id         VARCHAR,
        trace_id           VARCHAR,
        span_id            VARCHAR,
        tool               VARCHAR,
        outcome            VARCHAR,
        correlation_id     VARCHAR,
        span_shape_version VARCHAR,
        started_at         VARCHAR,
        duration_ms        BIGINT,
        recorded_at        VARCHAR
    )
    """,
    "ALTER TABLE continuum_data_products ADD COLUMN IF NOT EXISTS schema_version VARCHAR",
    "ALTER TABLE continuum_data_products ADD COLUMN IF NOT EXISTS read_path VARCHAR",
    "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS prev_root VARCHAR",
    "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS devnet_tx_ref VARCHAR",
    "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS network VARCHAR"
  ]

  def ddl, do: @ddl

  @doc "The tables this schema creates (extensions ride on existing tables)."
  def tables, do: ["continuum_telemetry_span_index"]

  @doc "The existing tables this schema extends additively, with their new columns."
  def extensions do
    %{
      "continuum_data_products" => ["schema_version", "read_path"],
      "continuum_anchors" => ["prev_root", "devnet_tx_ref", "network"]
    }
  end

  @doc "Apply the migration (idempotent — every statement carries IF NOT EXISTS)."
  def ensure_tables do
    Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
      case Ledger.exec(stmt) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
