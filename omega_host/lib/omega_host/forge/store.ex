defmodule OmegaHost.Forge.Store do
  @moduledoc """
  The forge's ledger store (design §5.1/§5.3): two new tables in
  the Texas Databend ledger, additive only (the kernel schema rule,
  census P-ES-21 — new tables, never altered columns), timestamps
  in the ledger's standing convention (host-supplied ISO-8601
  strings).

    * `continuum_forge_runs` — the autoresearch run ledger (§5.3):
      one row per candidate iteration;
    * `continuum_forge_registry` — one row per forged artefact
      version: its pipeline state (`shadow · promoted · archived`),
      its forge graph, its §7.4 category and risk class, and its
      content hash. The registry is the forge's address book — a
      forged artefact is discoverable here and nowhere else until
      it is promoted.

  Writes follow the ledger's snapshot convention (delete + insert
  by key; Databend enforces no primary keys).
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_forge_runs (
        run_id        VARCHAR NOT NULL,
        graph_id      VARCHAR,
        artefact      VARCHAR,
        candidate_ref VARCHAR,
        metric_name   VARCHAR,
        metric_value  DOUBLE,
        direction     VARCHAR,
        verdict       VARCHAR,
        commit_ref    VARCHAR,
        flagged       VARCHAR,
        recorded_at   VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_forge_registry (
        artefact_kind  VARCHAR,
        artefact_id    VARCHAR,
        version        VARCHAR,
        state          VARCHAR,
        graph_id       VARCHAR,
        category       VARCHAR,
        risk_class     VARCHAR,
        content_sha256 VARCHAR,
        note           VARCHAR,
        registered_at  VARCHAR,
        updated_at     VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS). Pre-existing forge_runs tables from before `flagged` existed gain the column, verified by a probe before returning :ok."
  def ensure_tables do
    with :ok <-
           Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
             case Ledger.exec(stmt) do
               :ok -> {:cont, :ok}
               {:error, _} = error -> {:halt, error}
             end
           end) do
      _ =
        case Ledger.exec("ALTER TABLE continuum_forge_runs ADD COLUMN IF NOT EXISTS flagged VARCHAR") do
          :ok -> :ok
          _ -> Ledger.exec("ALTER TABLE continuum_forge_runs ADD COLUMN flagged VARCHAR")
        end

      case Ledger.query("SELECT flagged FROM continuum_forge_runs LIMIT 0") do
        {:ok, _} -> :ok
        {:error, _} = error -> error
      end
    end
  end

  # ------------------------------------------------------------------
  # Run ledger (§5.3)

  def insert_run(run) do
    Ledger.exec(
      "INSERT INTO continuum_forge_runs (run_id, graph_id, artefact, candidate_ref, metric_name, " <>
        "metric_value, direction, verdict, commit_ref, flagged, recorded_at) VALUES (" <>
        "#{lit(run["run_id"])}, #{lit(run["graph_id"])}, #{lit(run["artefact"])}, #{lit(run["candidate_ref"])}, " <>
        "#{lit(run["metric_name"])}, #{num(run["metric_value"])}, #{lit(run["direction"])}, #{lit(run["verdict"])}, " <>
        "#{lit(run["commit_ref"])}, #{lit(if(run["flagged"], do: "true", else: "false"))}, #{lit(run["recorded_at"])})"
    )
  end

  def runs_for_graph(graph_id) do
    case Ledger.query(
           "SELECT run_id, graph_id, artefact, candidate_ref, metric_name, metric_value, direction, " <>
             "verdict, commit_ref, flagged, recorded_at FROM continuum_forge_runs WHERE graph_id = #{lit(graph_id)}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &run_row/1)}
      {:error, _} = error -> error
    end
  end

  defp run_row([id, graph, artefact, ref, metric, value, direction, verdict, commit, flagged, at]) do
    %{
      "run_id" => id,
      "graph_id" => graph,
      "artefact" => artefact,
      "candidate_ref" => ref,
      "metric_name" => metric,
      "metric_value" => to_float(value),
      "direction" => direction,
      "verdict" => verdict,
      "commit_ref" => commit,
      "flagged" => flagged in ["true", true, 1, "1"],
      "recorded_at" => at
    }
  end

  # ------------------------------------------------------------------
  # Registry (§5.1)

  def upsert_registry(rec) do
    with :ok <-
           Ledger.exec(
             "DELETE FROM continuum_forge_registry WHERE artefact_kind = #{lit(rec["artefact_kind"])} " <>
               "AND artefact_id = #{lit(rec["artefact_id"])} AND version = #{lit(rec["version"])}"
           ) do
      Ledger.exec(
        "INSERT INTO continuum_forge_registry (artefact_kind, artefact_id, version, state, graph_id, " <>
          "category, risk_class, content_sha256, note, registered_at, updated_at) VALUES (" <>
          "#{lit(rec["artefact_kind"])}, #{lit(rec["artefact_id"])}, #{lit(rec["version"])}, #{lit(rec["state"])}, " <>
          "#{lit(rec["graph_id"])}, #{lit(rec["category"])}, #{lit(rec["risk_class"])}, #{lit(rec["content_sha256"])}, " <>
          "#{lit(rec["note"])}, #{lit(rec["registered_at"])}, #{lit(rec["updated_at"] || Continuum.iso_now())})"
      )
    end
  end

  def fetch_registry(kind, id, version) do
    case Ledger.query(
           "SELECT artefact_kind, artefact_id, version, state, graph_id, category, risk_class, " <>
             "content_sha256, note, registered_at, updated_at FROM continuum_forge_registry " <>
             "WHERE artefact_kind = #{lit(kind)} AND artefact_id = #{lit(id)} AND version = #{lit(version)}"
         ) do
      {:ok, [row | _]} -> {:ok, registry_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "The newest registry row for an artefact id (any version), or :none."
  def registry_for(id) do
    case Ledger.query(
           "SELECT artefact_kind, artefact_id, version, state, graph_id, category, risk_class, " <>
             "content_sha256, note, registered_at, updated_at FROM continuum_forge_registry " <>
             "WHERE artefact_id = #{lit(id)} ORDER BY updated_at DESC LIMIT 1"
         ) do
      {:ok, [row | _]} -> {:ok, registry_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  def list_registry(limit \\ 500) do
    case Ledger.query(
           "SELECT artefact_kind, artefact_id, version, state, graph_id, category, risk_class, " <>
             "content_sha256, note, registered_at, updated_at FROM continuum_forge_registry LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &registry_row/1)}
      {:error, _} = error -> error
    end
  end

  defp registry_row([kind, id, version, state, graph, category, risk, sha, note, registered, updated]) do
    %{
      "artefact_kind" => kind,
      "artefact_id" => id,
      "version" => version,
      "state" => state,
      "graph_id" => graph,
      "category" => category,
      "risk_class" => risk,
      "content_sha256" => sha,
      "note" => note,
      "registered_at" => registered,
      "updated_at" => updated
    }
  end

  # ------------------------------------------------------------------
  # Outcomes about an artefact (the promote gate's evidence read)

  @doc """
  Every outcome row whose `artefact_ref` names this artefact — the
  shadow outcome set the promote gate judges (§5.1). Read from the
  learning layer's `continuum_outcomes` (W3); the forge writes
  nothing there directly.
  """
  def outcomes_for_artefact(artefact_id) do
    case Ledger.query(
           "SELECT outcome_id, episode_id, node_id, artefact_ref, scorer_kind, scorer_id, verdict, " <>
             "score, evidence_refs, scored_at, supersedes, artefact_version, content_sha256 " <>
             "FROM continuum_outcomes " <>
             "WHERE artefact_ref = #{lit(artefact_id)}"
         ) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [id, ep, node, artefact, kind, scorer, verdict, score, ev, at, supersedes, version, sha] ->
           %{
             "outcome_id" => id,
             "episode_id" => ep,
             "node_id" => node,
             "artefact_ref" => artefact,
             "scorer_kind" => kind,
             "scorer_id" => scorer,
             "verdict" => verdict,
             "score" => to_float(score),
             "evidence_refs" => decode(ev, []),
             "scored_at" => at,
             "supersedes" => supersedes,
             "artefact_version" => version,
             "content_sha256" => sha
           }
         end)}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp num(nil), do: "NULL"
  defp num(value) when is_integer(value), do: Integer.to_string(value)
  defp num(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])

  defp decode(nil, fallback), do: fallback
  defp decode("", fallback), do: fallback

  defp decode(raw, fallback) do
    case Jason.decode(raw) do
      {:ok, decoded} -> decoded
      _ -> fallback
    end
  end

  defp to_float(n) when is_float(n), do: n
  defp to_float(n) when is_integer(n), do: n * 1.0
  defp to_float(n) when is_binary(n), do: case(Float.parse(n), do: ({f, _} -> f; :error -> nil))
  defp to_float(nil), do: nil
end
