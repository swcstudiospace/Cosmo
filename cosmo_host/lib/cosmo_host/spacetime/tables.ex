defmodule CosmoHost.Spacetime.Tables do
  @moduledoc """
  The durable form of the Spacetime tables (SPEC §11): the three
  insert-only tables, as Databend DDL in the host's style (the
  pattern `CosmoHost.Cognitiveos.Tables` follows) —
  `CREATE TABLE IF NOT EXISTS` statements with `VARCHAR` columns;
  Databend enforces no primary keys, so key discipline is the
  writer's, exactly as the ledger's snapshot convention.

  Additive only: no baseline Continuum Kernel table is altered, no
  column is ever changed (§11, Continuum Kernel SPEC §9). The
  tables are insert-only (I8); the SQL surface here has inserts and
  reads, no update and no delete. (The SPEC names a `storage.sql`
  beside itself as the DDL's home; that file is not in the repo —
  this module is the twin's DDL of record, authored from §11's
  column lists.)

    * `continuum_spacetime_assemblies` — one row per recorded
      field, keyed by `assembly_id`; the same id re-inserted is a
      no-op (`:already_recorded`);
    * `continuum_spacetime_collapses` — one row per collapse, keyed
      by the deterministic `collapse_id`; a duplicate is refused
      (`{:error, "duplicate_collapse"}`), never overwritten;
    * `continuum_spacetime_marks` — one row per re-assembly mark;
      marks are never cleared by edit, only superseded in the audit
      view by a later recorded assembly (§11).

  Flow: no new stream, no new subjects (§11) — nothing here
  publishes.
  """

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Spacetime.Canonical

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_assemblies (
        assembly_id      VARCHAR NOT NULL,
        graph_id         VARCHAR,
        node_id          VARCHAR,
        cut_json         VARCHAR,
        cut_hash         VARCHAR,
        params_hash      VARCHAR,
        assembly_version VARCHAR,
        reconciliation   VARCHAR,
        field_json       VARCHAR,
        recorded_at      VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_collapses (
        collapse_id         VARCHAR NOT NULL,
        node_id             VARCHAR,
        graph_id            VARCHAR,
        kind                VARCHAR,
        assembly_id         VARCHAR,
        transition_seq      BIGINT,
        question            VARCHAR,
        evidence_ref        VARCHAR,
        collapse_receipt_id VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_marks (
        node_id                VARCHAR NOT NULL,
        changed_provenance_ref VARCHAR,
        change_kind            VARCHAR,
        detected_at_cut_json   VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The three table names, in DDL order."
  def tables,
    do: [
      "continuum_spacetime_assemblies",
      "continuum_spacetime_collapses",
      "continuum_spacetime_marks"
    ]

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
      case Ledger.exec(stmt) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Pure row builders (the shape the inserts write; testable with
  # the plane disabled)

  @doc "Build a `continuum_spacetime_assemblies` row from a field."
  def assembly_row(field) do
    %{
      "assembly_id" => field["assembly_id"],
      "graph_id" => field["graph_id"],
      "node_id" => field["node_id"],
      "cut_json" => Canonical.encode(field["cut"]),
      "cut_hash" => field["cut_hash"],
      "params_hash" => field["params_hash"],
      "assembly_version" => field["assembly_version"],
      "reconciliation" => field["reconciliation"],
      "field_json" => Canonical.encode(Map.delete(field, "status")),
      "recorded_at" => nil
    }
  end

  @doc "Build a `continuum_spacetime_collapses` row from a collapse record (§11's columns)."
  def collapse_row(record) do
    %{
      "collapse_id" => record["collapse_id"],
      "node_id" => record["node_id"],
      "graph_id" => record["graph_id"],
      "kind" => record["kind"],
      "assembly_id" => record["assembly_id"],
      "transition_seq" => record["transition_seq"],
      "question" => record["question"],
      "evidence_ref" => record["evidence_ref"],
      "collapse_receipt_id" => record["collapse_receipt_id"]
    }
  end

  @doc "Build a `continuum_spacetime_marks` row from a mark."
  def mark_row(mark) do
    %{
      "node_id" => mark["node_id"],
      "changed_provenance_ref" => Canonical.encode(mark["changed_provenance_ref"]),
      "change_kind" => mark["change_kind"],
      "detected_at_cut_json" => Canonical.encode(mark["detected_at_cut"])
    }
  end

  # ------------------------------------------------------------------
  # Ledger-backed writes (insert-only; the plane seam is Ledger)

  @doc """
  Insert an assembly row; a no-op returning `:already_recorded`
  when the `assembly_id` exists (§6.1: the same id is the same
  field). The id is verified first: a field whose `assembly_id` is
  not the canonical hash of its contents (I3) is refused
  `{:error, :assembly_id_mismatch}` — the durable boundary never
  keys a row by an identity the contents do not carry.
  `recorded_at` is stamped at write time — it is storage metadata,
  never part of the field or its identity.
  """
  def insert_assembly(field, recorded_at \\ nil) do
    if Canonical.assembly_id(field) != field["assembly_id"] do
      {:error, :assembly_id_mismatch}
    else
      insert_assembly_verified(field, recorded_at)
    end
  end

  defp insert_assembly_verified(field, recorded_at) do
    case fetch_assembly(field["assembly_id"]) do
      {:ok, _existing} ->
        :already_recorded

      :none ->
        row = %{
          assembly_row(field)
          | "recorded_at" => recorded_at || CosmoHost.Continuum.iso_now()
        }

        case Ledger.exec(
               "INSERT INTO continuum_spacetime_assemblies (assembly_id, graph_id, node_id, cut_json, " <>
                 "cut_hash, params_hash, assembly_version, reconciliation, field_json, recorded_at) VALUES (" <>
                 "#{lit(row["assembly_id"])}, #{lit(row["graph_id"])}, #{lit(row["node_id"])}, " <>
                 "#{lit(row["cut_json"])}, #{lit(row["cut_hash"])}, #{lit(row["params_hash"])}, " <>
                 "#{lit(row["assembly_version"])}, #{lit(row["reconciliation"])}, #{lit(row["field_json"])}, " <>
                 "#{lit(row["recorded_at"])})"
             ) do
          :ok -> :inserted
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  @doc "A recorded field by id, decoded from its canonical row form: `{:ok, field} | :none | {:error, _}`."
  def fetch_assembly(assembly_id) do
    case Ledger.query(
           "SELECT field_json FROM continuum_spacetime_assemblies " <>
             "WHERE assembly_id = #{lit(assembly_id)}"
         ) do
      {:ok, [[field_json] | _]} ->
        case is_binary(field_json) && Jason.decode(field_json) do
          {:ok, %{"assembly_id" => _} = field} -> {:ok, field}
          _ -> {:error, :undecodable_field}
        end

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  @doc "Every recorded field assembled for a node (the live `Dependents` scan reads these)."
  def assemblies_for_node(node_id) do
    case Ledger.query(
           "SELECT field_json FROM continuum_spacetime_assemblies " <>
             "WHERE node_id = #{lit(node_id)} ORDER BY assembly_id"
         ) do
      {:ok, rows} ->
        decode_fields(rows)

      {:error, _} = error ->
        error
    end
  end

  # A scan decodes every row or fails as a whole: one corrupt or
  # nil field_json is an error return, never a MatchError raised
  # into the caller (the scan's consumers — coupling propagation
  # above all — must see a refusal-shaped result, not a crash).
  defp decode_fields(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn [field_json], {:ok, acc} ->
      case is_binary(field_json) && Jason.decode(field_json) do
        # A row that decodes to a non-field (a bare value, or a
        # map without the field's identity keys) is as unusable
        # as one that does not decode at all.
        {:ok, %{"assembly_id" => _, "components" => _} = field} ->
          {:cont, {:ok, [field | acc]}}

        _ ->
          {:halt, {:error, :undecodable_field}}
      end
    end)
    |> case do
      {:ok, fields} -> {:ok, Enum.reverse(fields)}
      {:error, _} = error -> error
    end
  end

  @doc """
  Every recorded field, in assembly_id order — the full scan the
  live `Dependents` computation (§7.1) is defined over. An index
  table, if ever built, is a cache of this scan, never a source of
  truth (§11).
  """
  def fetch_all_assemblies do
    case Ledger.query(
           "SELECT field_json FROM continuum_spacetime_assemblies ORDER BY assembly_id"
         ) do
      {:ok, rows} ->
        decode_fields(rows)

      {:error, _} = error ->
        error
    end
  end

  @doc "Insert a collapse row. A stored `collapse_id` is `{:error, \"duplicate_collapse\"}` (§12)."
  def insert_collapse(record) do
    with :ok <- check_collapse_absent(record["collapse_id"]) do
      row = collapse_row(record)

      Ledger.exec(
        "INSERT INTO continuum_spacetime_collapses (collapse_id, node_id, graph_id, kind, " <>
          "assembly_id, transition_seq, question, evidence_ref, collapse_receipt_id) VALUES (" <>
          "#{lit(row["collapse_id"])}, #{lit(row["node_id"])}, #{lit(row["graph_id"])}, " <>
          "#{lit(row["kind"])}, #{lit(row["assembly_id"])}, #{num(row["transition_seq"])}, " <>
          "#{lit(row["question"])}, #{lit(row["evidence_ref"])}, #{lit(row["collapse_receipt_id"])})"
      )
    end
  end

  @doc "`:ok` when the table holds no row for `collapse_id`."
  def check_collapse_absent(collapse_id) do
    Ledger.query(
      "SELECT collapse_id FROM continuum_spacetime_collapses " <>
        "WHERE collapse_id = #{lit(collapse_id)}"
    )
    |> collapse_absent()
  end

  @doc "The duplicate decision over the collapse-id query result."
  def collapse_absent({:ok, []}), do: :ok
  def collapse_absent({:ok, [_ | _]}), do: {:error, "duplicate_collapse"}
  def collapse_absent({:error, _} = error), do: error

  @doc "A collapse row by id: `{:ok, record} | :none | {:error, _}` (storage columns; §11)."
  def fetch_collapse(collapse_id) do
    case Ledger.query(
           "SELECT collapse_id, node_id, graph_id, kind, assembly_id, transition_seq, question, " <>
             "evidence_ref, collapse_receipt_id FROM continuum_spacetime_collapses " <>
             "WHERE collapse_id = #{lit(collapse_id)}"
         ) do
      {:ok, [row | _]} ->
        {:ok, collapse_record(row)}

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  @doc "Every collapse row recorded for a node (the live facade's hydration reads these)."
  def collapses_for_node(node_id) do
    case Ledger.query(
           "SELECT collapse_id, node_id, graph_id, kind, assembly_id, transition_seq, question, " <>
             "evidence_ref, collapse_receipt_id FROM continuum_spacetime_collapses " <>
             "WHERE node_id = #{lit(node_id)} ORDER BY collapse_id"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &collapse_record/1)}
      {:error, _} = error -> error
    end
  end

  defp collapse_record([id, node, graph, kind, assembly, seq, question, evidence, receipt]) do
    %{
      "collapse_id" => id,
      "node_id" => node,
      "graph_id" => graph,
      "kind" => kind,
      "assembly_id" => assembly,
      "transition_seq" => to_int(seq),
      "question" => question,
      "evidence_ref" => evidence,
      "collapse_receipt_id" => receipt
    }
  end

  @doc """
  Insert a mark row (insert-only; marks are never cleared by
  edit). Idempotent on the mark's natural key — (node,
  changed_provenance_ref, change_kind, detected_at_cut): the same
  mark written twice (a retried propagation) is one row, returned
  as `:already_recorded`.
  """
  def insert_mark(mark) do
    row = mark_row(mark)

    case mark_present(row) do
      {:ok, true} ->
        :already_recorded

      {:ok, false} ->
        Ledger.exec(
          "INSERT INTO continuum_spacetime_marks (node_id, changed_provenance_ref, change_kind, " <>
            "detected_at_cut_json) VALUES (#{lit(row["node_id"])}, #{lit(row["changed_provenance_ref"])}, " <>
            "#{lit(row["change_kind"])}, #{lit(row["detected_at_cut_json"])})"
        )

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Every recorded mark, decoded to the pure store's mark shape
  (the live propagation hydrates these so its dedup judges the
  record as it stands). A row whose JSON does not decode is
  `{:error, :undecodable_field}`, never a raise.
  """
  def fetch_all_marks do
    case Ledger.query(
           "SELECT node_id, changed_provenance_ref, change_kind, detected_at_cut_json " <>
             "FROM continuum_spacetime_marks ORDER BY node_id"
         ) do
      {:ok, rows} ->
        Enum.reduce_while(rows, {:ok, []}, fn [node, ref_json, kind, cut_json], {:ok, acc} ->
          with {:ok, ref} <- decode_json(ref_json),
               {:ok, cut} <- decode_json(cut_json) do
            mark = %{
              "node_id" => node,
              "changed_provenance_ref" => ref,
              "change_kind" => kind,
              "detected_at_cut" => cut
            }

            {:cont, {:ok, [mark | acc]}}
          else
            _ -> {:halt, {:error, :undecodable_field}}
          end
        end)
        |> case do
          {:ok, marks} -> {:ok, Enum.reverse(marks)}
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp decode_json(json) when is_binary(json), do: Jason.decode(json)
  defp decode_json(_), do: :error

  defp mark_present(row) do
    case Ledger.query(
           "SELECT node_id FROM continuum_spacetime_marks WHERE node_id = #{lit(row["node_id"])} " <>
             "AND changed_provenance_ref = #{lit(row["changed_provenance_ref"])} " <>
             "AND change_kind = #{lit(row["change_kind"])} " <>
             "AND detected_at_cut_json = #{lit(row["detected_at_cut_json"])}"
         ) do
      {:ok, []} -> {:ok, false}
      {:ok, _rows} -> {:ok, true}
      {:error, _} = error -> error
    end
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp num(nil), do: "NULL"
  defp num(value) when is_integer(value), do: Integer.to_string(value)

  defp num(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> Integer.to_string(n)
      _ -> "NULL"
    end
  end

  defp num(_value), do: "NULL"

  # A NULL numeric column is an absent value, carried as nil —
  # never a FunctionClauseError raised into a read path.
  defp to_int(nil), do: nil
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
end
