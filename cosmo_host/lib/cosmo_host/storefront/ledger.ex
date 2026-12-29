defmodule CosmoHost.Storefront.Ledger do
  @moduledoc """
  The Storefront ledger (DESIGN §8): thirteen `storefront_*` tables
  — append-only event/config tables and derived snapshot tables
  (candidates, listings) that are rebuilt from their event streams,
  never the truth on their own.

  Two backends, one record shape (string-keyed maps; JSON fields are
  nested maps; money fields carry integer AUD cents):

    * when the continuum ledger is enabled, records are written to
      and read from the Databend tables over
      `CosmoHost.Continuum.Ledger`'s SQL binding (`ensure_tables/0`
      applies the DDL below);
    * when it is disabled (the unit suite, a ledger-less dev host),
      records live in the ETS store owned by
      `CosmoHost.Storefront.StoreKeeper`.

  The continuum nodes themselves always reuse
  `continuum_graphs/transitions/snapshots/receipts` unchanged
  (DESIGN §1.7) — this module is the domain record, not a second
  phase ledger.
  """

  alias CosmoHost.Continuum.Ledger, as: ContinuumLedger

  # Column types: :string, :int, :float, :bool, :json (a nested map,
  # stored as JSON text in Databend, as a map in ETS).
  @tables %{
    "storefront_candidates" => %{
      kind: :snapshot,
      key: "candidate_id",
      columns: [
        {"candidate_id", :string},
        {"node_id", :string},
        {"source_lane", :string},
        {"source_ref", :string},
        {"asin", :string},
        {"upc_ean", :string},
        {"title_claim", :string},
        {"weight_kg", :float},
        {"dims_cm", :json},
        {"moq_units", :int},
        {"scope_score", :float},
        {"history_signal", :string},
        {"stage", :string},
        {"brand", :string},
        {"category", :string},
        {"updated_at", :string}
      ]
    },
    "storefront_candidate_events" => %{
      kind: :event,
      key: "event_id",
      columns: [
        {"event_id", :string},
        {"candidate_id", :string},
        {"seq", :int},
        {"kind", :string},
        {"payload", :json},
        {"at", :string},
        {"actor", :string}
      ]
    },
    "storefront_margin_evaluations" => %{
      kind: :event,
      key: "evaluation_id",
      columns: [
        {"evaluation_id", :string},
        {"candidate_id", :string},
        {"engine_version", :string},
        {"fee_table_version", :string},
        {"params", :json},
        {"detail", :json},
        {"cash_landed_aud", :int},
        {"economic_landed_aud", :int},
        {"net_aud_per_unit", :int},
        {"margin_pct", :float},
        {"margin_per_kg", :int},
        {"roi_on_landed", :float},
        {"fx_stressed_net", :int},
        {"verdict", :string},
        {"kill_rule", :int},
        {"at", :string}
      ]
    },
    "storefront_provenance_records" => %{
      kind: :event,
      key: "provenance_id",
      columns: [
        {"provenance_id", :string},
        {"seq", :int},
        {"asin", :string},
        {"lot_ref", :string},
        {"tier", :string},
        {"doc_kind", :string},
        {"supplier_name", :string},
        {"buyer_name_match", :bool},
        {"doc_date", :string},
        {"units_on_doc", :int},
        {"units_covered", :int},
        {"pricing_only_redaction", :bool},
        {"file_ref", :string},
        {"verified_by", :string},
        {"verified_at", :string},
        {"supersedes_id", :string}
      ]
    },
    "storefront_gate_checks" => %{
      kind: :event,
      key: "check_id",
      columns: [
        {"check_id", :string},
        {"account_ref", :string},
        {"subject", :string},
        {"gate_kind", :string},
        {"state", :string},
        {"config_used", :json},
        {"source", :string},
        {"checker", :string},
        {"checked_at", :string},
        {"ttl_until", :string}
      ]
    },
    "storefront_compliance_checks" => %{
      kind: :event,
      key: "check_id",
      columns: [
        {"check_id", :string},
        {"seq", :int},
        {"candidate_id", :string},
        {"asin", :string},
        {"class", :string},
        {"standard_ref", :string},
        {"item", :string},
        {"result", :string},
        {"evidence_ref", :string},
        {"checked_at", :string},
        {"checker", :string}
      ]
    },
    "storefront_listings" => %{
      kind: :snapshot,
      key: "listing_id",
      columns: [
        {"listing_id", :string},
        {"node_id", :string},
        {"candidate_id", :string},
        {"asin", :string},
        {"sku", :string},
        {"kind", :string},
        {"condition_assertion", :string},
        {"price_aud", :int},
        {"provenance_tier_at_draft", :string},
        {"mode", :string},
        {"spapi_submission_ref", :string},
        {"brand_registry", :bool},
        {"updated_at", :string}
      ]
    },
    "storefront_listing_events" => %{
      kind: :event,
      key: "event_id",
      columns: [
        {"event_id", :string},
        {"listing_id", :string},
        {"seq", :int},
        {"kind", :string},
        {"payload", :json},
        {"at", :string},
        {"actor", :string}
      ]
    },
    "storefront_tag_assignments" => %{
      kind: :event,
      key: "assignment_id",
      columns: [
        {"assignment_id", :string},
        {"subject", :string},
        {"facet", :string},
        {"tag", :string},
        {"provenance", :string},
        {"evidence_ref", :string},
        {"at", :string},
        {"supersedes_id", :string},
        {"removed", :bool}
      ]
    },
    "storefront_tag_vocabulary" => %{
      kind: :config,
      # One row per (version, facet, tag); row_id is the composite.
      key: "row_id",
      columns: [
        {"row_id", :string},
        {"vocab_version", :string},
        {"facet", :string},
        {"tag", :string},
        {"definition", :string},
        {"auto_rule", :string},
        {"added_at", :string},
        {"retired_at", :string}
      ]
    },
    "storefront_upsell_plans" => %{
      kind: :event,
      key: "plan_id",
      columns: [
        {"plan_id", :string},
        {"node_id", :string},
        {"listing_id", :string},
        {"mechanic", :string},
        {"rank", :int},
        {"forecast", :json},
        {"eligibility", :json},
        {"overlap_guard", :string},
        {"overlap_detail", :json},
        {"execution_checklist", :json},
        {"at", :string}
      ]
    },
    "storefront_keepa_snapshots" => %{
      kind: :event,
      key: "snapshot_id",
      columns: [
        {"snapshot_id", :string},
        {"asin", :string},
        {"marketplace", :string},
        {"fetched_at", :string},
        {"tokens_spent", :int},
        {"request_fingerprint", :string},
        {"payload_ref", :string},
        {"summary", :json}
      ]
    },
    "storefront_config" => %{
      kind: :config,
      key: "config_version",
      columns: [
        {"config_version", :int},
        {"key", :string},
        {"value", :json},
        {"set_by", :string},
        {"set_at", :string},
        {"source_note", :string}
      ]
    }
  }

  @doc "The §8 table definitions."
  def tables, do: @tables

  @doc "The table names, in definition order."
  def table_names, do: Map.keys(@tables)

  @doc "Whether the Databend backend is in use."
  def sql_backend?, do: ContinuumLedger.enabled?()

  # ------------------------------------------------------------------
  # DDL (Databend backend)

  @doc "CREATE TABLE statements for every storefront table."
  @spec ddl() :: [binary()]
  def ddl do
    Enum.map(@tables, fn {name, %{columns: columns}} ->
      cols =
        Enum.map_join(columns, ",\n    ", fn {col, type} ->
          "#{col} #{sql_type(type)}"
        end)

      "CREATE TABLE IF NOT EXISTS #{name} (\n    #{cols}\n)"
    end)
  end

  defp sql_type(:string), do: "VARCHAR"
  defp sql_type(:int), do: "BIGINT"
  defp sql_type(:float), do: "DOUBLE"
  defp sql_type(:bool), do: "BOOLEAN"
  defp sql_type(:json), do: "VARCHAR"

  @doc "Apply the DDL over the continuum ledger binding (idempotent)."
  @spec ensure_tables() :: :ok | {:error, term()}
  def ensure_tables do
    Enum.reduce_while(ddl(), :ok, fn statement, :ok ->
      case ContinuumLedger.exec(statement) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Record API

  @doc """
  Append a record to an event/config table. The record must carry
  the table's key field. Returns `{:ok, record}`.
  """
  @spec insert(binary(), map()) :: {:ok, map()} | {:error, binary()}
  def insert(table, record) when is_map(record) do
    with {:ok, spec} <- spec(table),
         :ok <- require_key(spec, record) do
      if sql_backend?(), do: sql_insert(table, spec, record), else: ets_insert(table, record)
    end
  end

  @doc "Write (insert or replace) a snapshot-table record by its key."
  @spec put(binary(), map()) :: {:ok, map()} | {:error, binary()}
  def put(table, record) when is_map(record) do
    with {:ok, spec} <- spec(table),
         :ok <- require_key(spec, record) do
      if sql_backend?(), do: sql_put(table, spec, record), else: ets_insert(table, record)
    end
  end

  @doc "One record by key, or nil."
  @spec get(binary(), binary() | integer()) :: map() | nil
  def get(table, key_value) do
    with {:ok, spec} <- spec(table) do
      if sql_backend?() do
        case sql_select(table, spec, spec.key, key_value) do
          {:ok, [row | _]} -> row
          _ -> nil
        end
      else
        case :ets.lookup(ets_table(table), key_value) do
          [{_key, record}] -> record
          [] -> nil
        end
      end
    else
      _ -> nil
    end
  end

  @doc "Every record in a table (insertion order is not guaranteed)."
  @spec all(binary()) :: [map()]
  def all(table) do
    with {:ok, spec} <- spec(table) do
      if sql_backend?() do
        case sql_select_all(table, spec) do
          {:ok, rows} -> rows
          _ -> []
        end
      else
        :ets.tab2list(ets_table(table)) |> Enum.map(fn {_k, record} -> record end)
      end
    else
      _ -> []
    end
  end

  @doc "Every record in a table for which `fun` returns true."
  @spec filter(binary(), (map() -> boolean())) :: [map()]
  def filter(table, fun) when is_function(fun, 1), do: Enum.filter(all(table), fun)

  @doc "The next sequence number for an event stream (max seq + 1)."
  @spec next_seq(binary(), binary(), binary()) :: integer()
  def next_seq(table, id_field, id_value) do
    table
    |> filter(fn record -> record[id_field] == id_value end)
    |> Enum.map(fn record -> record["seq"] || 0 end)
    |> Enum.max(fn -> 0 end)
    |> Kernel.+(1)
  end

  defp spec(table) do
    case Map.fetch(@tables, table) do
      {:ok, spec} -> {:ok, spec}
      :error -> {:error, "unknown storefront table: #{table}"}
    end
  end

  defp require_key(spec, record) do
    case record[spec.key] do
      value when is_binary(value) and value != "" -> :ok
      value when is_integer(value) -> :ok
      _ -> {:error, "record is missing its key field #{spec.key}"}
    end
  end

  defp ets_table(table), do: String.to_existing_atom(table)

  defp ets_insert(table, record) do
    spec = @tables[table]
    :ets.insert(ets_table(table), {record[spec.key], record})
    {:ok, record}
  end

  # ------------------------------------------------------------------
  # SQL backend (Databend via the continuum ledger binding). Values
  # are literal-ised with the ledger's own escaping convention;
  # JSON columns travel as encoded text and decode on read.

  defp sql_literal(nil), do: "NULL"
  defp sql_literal(value) when is_integer(value), do: Integer.to_string(value)
  defp sql_literal(value) when is_float(value), do: Float.to_string(value)
  defp sql_literal(true), do: "TRUE"
  defp sql_literal(false), do: "FALSE"
  defp sql_literal(value) when is_binary(value), do: "'" <> ContinuumLedger.esc(value) <> "'"

  defp sql_literal(value) when is_map(value) or is_list(value),
    do: sql_literal(Jason.encode!(value))

  defp present_columns(spec, record) do
    Enum.filter(spec.columns, fn {col, _type} -> Map.has_key?(record, col) end)
  end

  defp sql_insert(table, spec, record) do
    columns = present_columns(spec, record)
    names = Enum.map_join(columns, ", ", fn {col, _} -> col end)

    values =
      Enum.map_join(columns, ", ", fn {col, _type} -> sql_literal(record[col]) end)

    case ContinuumLedger.exec("INSERT INTO #{table} (#{names}) VALUES (#{values})") do
      :ok -> {:ok, record}
      {:error, reason} -> {:error, "storefront ledger insert failed: #{inspect(reason)}"}
    end
  end

  defp sql_put(table, spec, record) do
    key_value = record[spec.key]

    with :ok <-
           ContinuumLedger.exec(
             "DELETE FROM #{table} WHERE #{spec.key} = #{sql_literal(key_value)}"
           ) do
      sql_insert(table, spec, record)
    else
      {:error, reason} -> {:error, "storefront ledger put failed: #{inspect(reason)}"}
    end
  end

  defp sql_select(table, spec, column, value) do
    names = Enum.map_join(spec.columns, ", ", fn {col, _} -> col end)

    case ContinuumLedger.query(
           "SELECT #{names} FROM #{table} WHERE #{column} = #{sql_literal(value)}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &row_to_record(spec, &1))}
      {:error, _} = error -> error
    end
  end

  defp sql_select_all(table, spec) do
    names = Enum.map_join(spec.columns, ", ", fn {col, _} -> col end)

    case ContinuumLedger.query("SELECT #{names} FROM #{table}") do
      {:ok, rows} -> {:ok, Enum.map(rows, &row_to_record(spec, &1))}
      {:error, _} = error -> error
    end
  end

  defp row_to_record(spec, row) do
    spec.columns
    |> Enum.zip(row)
    |> Map.new(fn
      {{col, :json}, value} when is_binary(value) ->
        case Jason.decode(value) do
          {:ok, decoded} -> {col, decoded}
          _ -> {col, value}
        end

      {{col, _type}, value} ->
        {col, value}
    end)
  end
end
