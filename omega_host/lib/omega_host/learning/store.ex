defmodule OmegaHost.Learning.Store do
  @moduledoc """
  The Learning Continuum's ledger store (design §1.2, §1.3, §2.1):
  three new tables in the Texas Databend ledger, plus the graph
  policy table amendment A-1 needs.

  The kernel schema rule is obeyed (census P-ES-21): **additive
  only** — new tables, never altered columns on the kernel's four
  tables. Timestamps follow the ledger's standing convention
  (host-supplied ISO-8601 strings, as `continuum_receipts.ts`).

    * `continuum_episodes` — one row per episode (the
      `correlation_id` join made real, §1.2);
    * `continuum_outcomes` — one row per scored outcome, its id
      equal to its `continuum_receipts` receipt id (§1.3);
    * `continuum_efficacy` — one row per
      `(artefact_kind, artefact_id, version)` (§2.1);
    * `continuum_graph_policies` — the `evidence_policy` a graph
      declares at creation (§1.4). The kernel's `continuum_graphs`
      table has no policy column and may not gain one under the
      schema rule, so the declaration lives in this companion
      table; a graph with no row here keeps the existence policy,
      byte-for-byte.

  Every write is delete + insert by key, the ledger's existing
  snapshot convention (Databend enforces no primary keys).
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_episodes (
        episode_id   VARCHAR NOT NULL,
        graph_ids    VARCHAR,
        opened_at    VARCHAR,
        closed_at    VARCHAR,
        state        VARCHAR,
        surface      VARCHAR,
        principal    VARCHAR,
        task_class   VARCHAR,
        task_shape   VARCHAR,
        invocations  VARCHAR,
        duration_ms  BIGINT,
        outcome_refs VARCHAR,
        evidence_refs VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_outcomes (
        outcome_id   VARCHAR NOT NULL,
        episode_id   VARCHAR,
        node_id      VARCHAR,
        artefact_ref VARCHAR,
        scorer_kind  VARCHAR,
        scorer_id    VARCHAR,
        verdict      VARCHAR,
        score        DOUBLE,
        evidence_refs VARCHAR,
        scored_at    VARCHAR,
        supersedes   VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_efficacy (
        artefact_kind VARCHAR,
        artefact_id   VARCHAR,
        version       VARCHAR,
        alpha         DOUBLE,
        beta          DOUBLE,
        n             BIGINT,
        n_shadow      BIGINT,
        last_used_at  VARCHAR,
        last_scored_at VARCHAR,
        state         VARCHAR,
        per_class     VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_graph_policies (
        graph_id        VARCHAR NOT NULL,
        evidence_policy VARCHAR,
        declared_at     VARCHAR,
        declared_by     VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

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
  # Graph policies (amendment A-1, §1.4)

  @doc "Declare a graph's evidence policy at creation (learning-layer graphs are born outcome-typed)."
  def declare_policy(graph_id, policy, declared_by \\ "omega-host-learning") do
    with :ok <- Ledger.exec("DELETE FROM continuum_graph_policies WHERE graph_id = #{lit(graph_id)}") do
      Ledger.exec(
        "INSERT INTO continuum_graph_policies (graph_id, evidence_policy, declared_at, declared_by) " <>
          "VALUES (#{lit(graph_id)}, #{lit(policy)}, #{lit(Continuum.iso_now())}, #{lit(declared_by)})"
      )
    end
  end

  @doc "A graph's declared evidence policy, or nil (the existence policy — every pre-existing graph)."
  def policy(graph_id) do
    if Ledger.enabled?() do
      case Ledger.query(
             "SELECT evidence_policy FROM continuum_graph_policies WHERE graph_id = #{lit(graph_id)}"
           ) do
        {:ok, [[policy] | _]} -> policy
        _ -> nil
      end
    else
      nil
    end
  end

  # ------------------------------------------------------------------
  # Episodes (§1.2)

  def insert_episode(ep) do
    with :ok <- Ledger.exec("DELETE FROM continuum_episodes WHERE episode_id = #{lit(ep["episode_id"])}") do
      Ledger.exec(
        "INSERT INTO continuum_episodes (episode_id, graph_ids, opened_at, closed_at, state, surface, " <>
          "principal, task_class, task_shape, invocations, duration_ms, outcome_refs, evidence_refs) VALUES (" <>
          "#{lit(ep["episode_id"])}, #{lit(Jason.encode!(ep["graph_ids"] || []))}, #{lit(ep["opened_at"])}, " <>
          "#{lit(ep["closed_at"])}, #{lit(ep["state"])}, #{lit(ep["surface"])}, #{lit(ep["principal"] || "unknown")}, " <>
          "#{lit(ep["task_class"])}, #{lit(Jason.encode!(ep["task_shape"] || %{}))}, " <>
          "#{lit(Jason.encode!(ep["invocations"] || []))}, #{num(ep["duration_ms"] || 0)}, " <>
          "#{lit(Jason.encode!(ep["outcome_refs"] || []))}, #{lit(Jason.encode!(ep["evidence_refs"] || []))})"
      )
    end
  end

  def fetch_episode(episode_id) do
    case Ledger.query(
           "SELECT episode_id, graph_ids, opened_at, closed_at, state, surface, principal, task_class, " <>
             "task_shape, invocations, duration_ms, outcome_refs, evidence_refs FROM continuum_episodes " <>
             "WHERE episode_id = #{lit(episode_id)}"
         ) do
      {:ok, [[id, graphs, opened, closed, state, surface, principal, class, shape, inv, dur, outs, ev] | _]} ->
        {:ok,
         %{
           "episode_id" => id,
           "graph_ids" => decode(graphs, []),
           "opened_at" => opened,
           "closed_at" => closed,
           "state" => state,
           "surface" => surface,
           "principal" => principal,
           "task_class" => class,
           "task_shape" => decode(shape, %{}),
           "invocations" => decode(inv, []),
           "duration_ms" => to_int(dur),
           "outcome_refs" => decode(outs, []),
           "evidence_refs" => decode(ev, [])
         }}

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Outcomes (§1.3)

  def insert_outcome(o) do
    Ledger.exec(
      "INSERT INTO continuum_outcomes (outcome_id, episode_id, node_id, artefact_ref, scorer_kind, " <>
        "scorer_id, verdict, score, evidence_refs, scored_at, supersedes) VALUES (" <>
        "#{lit(o["outcome_id"])}, #{lit(o["episode_id"])}, #{lit(o["node_id"])}, #{lit(o["artefact_ref"])}, " <>
        "#{lit(o["scorer_kind"])}, #{lit(o["scorer_id"])}, #{lit(o["verdict"])}, #{num(o["score"])}, " <>
        "#{lit(Jason.encode!(o["evidence_refs"] || []))}, #{lit(o["scored_at"])}, #{lit(o["supersedes"])})"
    )
  end

  def fetch_outcome(outcome_id) do
    case Ledger.query(
           "SELECT outcome_id, episode_id, node_id, artefact_ref, scorer_kind, scorer_id, verdict, score, " <>
             "evidence_refs, scored_at, supersedes FROM continuum_outcomes WHERE outcome_id = #{lit(outcome_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, outcome_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  def outcomes_for_episode(episode_id) do
    case Ledger.query(
           "SELECT outcome_id, episode_id, node_id, artefact_ref, scorer_kind, scorer_id, verdict, score, " <>
             "evidence_refs, scored_at, supersedes FROM continuum_outcomes WHERE episode_id = #{lit(episode_id)}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &outcome_row/1)}
      {:error, _} = error -> error
    end
  end

  defp outcome_row([id, ep, node, artefact, kind, scorer, verdict, score, ev, at, supersedes]) do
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
      "supersedes" => supersedes
    }
  end

  # ------------------------------------------------------------------
  # Efficacy (§2.1)

  def upsert_efficacy(rec) do
    with :ok <-
           Ledger.exec(
             "DELETE FROM continuum_efficacy WHERE artefact_kind = #{lit(rec["artefact_kind"])} " <>
               "AND artefact_id = #{lit(rec["artefact_id"])} AND version = #{lit(rec["version"])}"
           ) do
      Ledger.exec(
        "INSERT INTO continuum_efficacy (artefact_kind, artefact_id, version, alpha, beta, n, n_shadow, " <>
          "last_used_at, last_scored_at, state, per_class) VALUES (" <>
          "#{lit(rec["artefact_kind"])}, #{lit(rec["artefact_id"])}, #{lit(rec["version"])}, " <>
          "#{num(rec["alpha"])}, #{num(rec["beta"])}, #{num(rec["n"])}, #{num(rec["n_shadow"] || 0)}, " <>
          "#{lit(rec["last_used_at"])}, #{lit(rec["last_scored_at"])}, #{lit(rec["state"])}, " <>
          "#{lit(Jason.encode!(rec["per_class"] || %{}))})"
      )
    end
  end

  def fetch_efficacy(kind, id, version) do
    case Ledger.query(
           "SELECT artefact_kind, artefact_id, version, alpha, beta, n, n_shadow, last_used_at, " <>
             "last_scored_at, state, per_class FROM continuum_efficacy WHERE artefact_kind = #{lit(kind)} " <>
             "AND artefact_id = #{lit(id)} AND version = #{lit(version)}"
         ) do
      {:ok, [row | _]} -> {:ok, efficacy_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Every efficacy record (the consult read ranks these per task class)."
  def list_efficacy(limit \\ 500) do
    case Ledger.query(
           "SELECT artefact_kind, artefact_id, version, alpha, beta, n, n_shadow, last_used_at, " <>
             "last_scored_at, state, per_class FROM continuum_efficacy LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &efficacy_row/1)}
      {:error, _} = error -> error
    end
  end

  defp efficacy_row([kind, id, version, a, b, n, n_shadow, used, scored, state, per_class]) do
    %{
      "artefact_kind" => kind,
      "artefact_id" => id,
      "version" => version,
      "alpha" => to_float(a) || 1.0,
      "beta" => to_float(b) || 1.0,
      "n" => to_int(n),
      "n_shadow" => to_int(n_shadow),
      "last_used_at" => used,
      "last_scored_at" => scored,
      "state" => state,
      "per_class" => decode(per_class, %{})
    }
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

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
  defp to_int(nil), do: 0

  defp to_float(n) when is_float(n), do: n
  defp to_float(n) when is_integer(n), do: n * 1.0
  defp to_float(n) when is_binary(n), do: case(Float.parse(n), do: ({f, _} -> f; :error -> nil))
  defp to_float(nil), do: nil
end
