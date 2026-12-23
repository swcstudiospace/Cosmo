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
    * `continuum_teachables` — Teachable Moments minted host-side
      (Wave 5, §3): the design mints them into Substrate memory
      through `memory_write`, a write the host's Substrate
      connection does not admit (see `Learning.Boundaries`), so
      the moment's durable home is this table until the relay is
      admitted; `substrate_ref` stays NULL meanwhile.
    * `continuum_lessons` + `continuum_lesson_links` — Learnt
      Lessons and their relationship links (Wave 5, §4), minted
      host-side under the same boundary; the links carry the
      relations-bank `document_id` shapes so the host rows and
      the future retained episodes agree by construction.
    * `continuum_words` — the Magic Word registry (Wave 6,
      addendum): one payload-JSON row per registered word, the
      vocabulary both surfaces parse against.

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
        supersedes   VARCHAR,
        artefact_version VARCHAR,
        content_sha256 VARCHAR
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
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_teachables (
        moment_id        VARCHAR NOT NULL,
        slug             VARCHAR,
        minted_at        VARCHAR,
        source_surface   VARCHAR,
        source_episode_id VARCHAR,
        target_kind      VARCHAR,
        target_surface   VARCHAR,
        payload          VARCHAR,
        substrate_ref    VARCHAR,
        forwarding       VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_lessons (
        lesson_id        VARCHAR NOT NULL,
        slug             VARCHAR,
        minted_at        VARCHAR,
        trigger_kind     VARCHAR,
        source_episode_id VARCHAR,
        body             VARCHAR,
        trust            VARCHAR,
        supersedes       VARCHAR,
        substrate_ref    VARCHAR,
        forwarding       VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_lesson_links (
        document_id VARCHAR NOT NULL,
        lesson_id   VARCHAR,
        kind        VARCHAR,
        target_ref  VARCHAR,
        created_at  VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_words (
        word_id       VARCHAR NOT NULL,
        payload       VARCHAR,
        registered_at VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    result =
      Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
        case Ledger.exec(stmt) do
          :ok -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)

    # Tables created before the artefact version/content binding
    # existed gain the columns additively (fresh tables already
    # carry them from the DDL above). Verified by probe: a failed
    # ALTER (e.g. IF NOT EXISTS unsupported) must surface here, not
    # as an obscure insert_outcome error later.
    alter_result =
      Enum.reduce_while(["artefact_version", "content_sha256"], :ok, fn col, :ok ->
        case Ledger.exec("ALTER TABLE continuum_outcomes ADD COLUMN IF NOT EXISTS #{col} VARCHAR") do
          :ok ->
            {:cont, :ok}

          _ ->
            case Ledger.exec("ALTER TABLE continuum_outcomes ADD COLUMN #{col} VARCHAR") do
              :ok -> {:cont, :ok}
              {:error, _} = error -> {:halt, error}
            end
        end
      end)

    probe =
      Ledger.query(
        "SELECT artefact_version, content_sha256 FROM continuum_outcomes LIMIT 0"
      )

    case {result, alter_result, probe} do
      {:ok, :ok, {:ok, _}} -> :ok
      {:error, reason, _} -> {:error, reason}
      {_, {:error, _} = error, _} -> error
      {_, _, {:error, _} = error} -> error
      _ -> :ok
    end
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
      {:ok, [row | _]} -> {:ok, episode_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Every episode row (the session review's history pass reads these)."
  def list_episodes(limit \\ 500) do
    case Ledger.query(
           "SELECT episode_id, graph_ids, opened_at, closed_at, state, surface, principal, task_class, " <>
             "task_shape, invocations, duration_ms, outcome_refs, evidence_refs FROM continuum_episodes " <>
             "LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &episode_row/1)}
      {:error, _} = error -> error
    end
  end

  defp episode_row([id, graphs, opened, closed, state, surface, principal, class, shape, inv, dur, outs, ev]) do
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
    }
  end

  # ------------------------------------------------------------------
  # Outcomes (§1.3)

  def insert_outcome(o) do
    Ledger.exec(
      "INSERT INTO continuum_outcomes (outcome_id, episode_id, node_id, artefact_ref, scorer_kind, " <>
        "scorer_id, verdict, score, evidence_refs, scored_at, supersedes, artefact_version, content_sha256) VALUES (" <>
        "#{lit(o["outcome_id"])}, #{lit(o["episode_id"])}, #{lit(o["node_id"])}, #{lit(o["artefact_ref"])}, " <>
        "#{lit(o["scorer_kind"])}, #{lit(o["scorer_id"])}, #{lit(o["verdict"])}, #{num(o["score"])}, " <>
        "#{lit(Jason.encode!(o["evidence_refs"] || []))}, #{lit(o["scored_at"])}, #{lit(o["supersedes"])}, " <>
        "#{lit(o["artefact_version"])}, #{lit(o["content_sha256"])})"
    )
  end

  def fetch_outcome(outcome_id) do
    case Ledger.query(
           "SELECT outcome_id, episode_id, node_id, artefact_ref, scorer_kind, scorer_id, verdict, score, " <>
             "evidence_refs, scored_at, supersedes, artefact_version, content_sha256 FROM continuum_outcomes WHERE outcome_id = #{lit(outcome_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, outcome_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  def outcomes_for_episode(episode_id) do
    case Ledger.query(
           "SELECT outcome_id, episode_id, node_id, artefact_ref, scorer_kind, scorer_id, verdict, score, " <>
             "evidence_refs, scored_at, supersedes, artefact_version, content_sha256 FROM continuum_outcomes WHERE episode_id = #{lit(episode_id)}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &outcome_row/1)}
      {:error, _} = error -> error
    end
  end

  defp outcome_row([id, ep, node, artefact, kind, scorer, verdict, score, ev, at, supersedes, version, sha]) do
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
  # Teachable Moments (§3 — Wave 5)

  def insert_teachable(m) do
    payload =
      Map.take(m, [
        "moment_id",
        "slug",
        "minted_at",
        "source_surface",
        "source_episode_id",
        "target",
        "lesson",
        "evidence_refs",
        "provenance",
        "trust",
        "reverify_after",
        "supersedes",
        "memory_id",
        "forwarding"
      ])

    target = m["target"] || %{}

    with :ok <- Ledger.exec("DELETE FROM continuum_teachables WHERE moment_id = #{lit(m["moment_id"])}") do
      Ledger.exec(
        "INSERT INTO continuum_teachables (moment_id, slug, minted_at, source_surface, source_episode_id, " <>
          "target_kind, target_surface, payload, substrate_ref, forwarding) VALUES (" <>
          "#{lit(m["moment_id"])}, #{lit(m["slug"])}, #{lit(m["minted_at"])}, #{lit(m["source_surface"])}, " <>
          "#{lit(m["source_episode_id"])}, #{lit(target["kind"])}, #{lit(target["surface"])}, " <>
          "#{lit(Jason.encode!(payload))}, #{lit(m["substrate_ref"])}, #{lit(Jason.encode!(m["forwarding"] || %{}))})"
      )
    end
  end

  def fetch_teachable(moment_id) do
    case Ledger.query(
           "SELECT payload, substrate_ref FROM continuum_teachables WHERE moment_id = #{lit(moment_id)}"
         ) do
      {:ok, [[payload, substrate_ref] | _]} ->
        moment = decode(payload, %{})
        {:ok, Map.put(moment, "substrate_ref", substrate_ref)}

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  def list_teachables(limit \\ 500) do
    case Ledger.query("SELECT payload, substrate_ref FROM continuum_teachables LIMIT #{limit}") do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [payload, substrate_ref] ->
           payload |> decode(%{}) |> Map.put("substrate_ref", substrate_ref)
         end)}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Learnt Lessons + links (§4 — Wave 5)

  def insert_lesson(l) do
    body =
      Map.take(l, [
        "lesson_id",
        "slug",
        "minted_at",
        "trigger_kind",
        "source_episode_id",
        "body",
        "task_classes",
        "capability_tags",
        "artefact_refs",
        "trust",
        "supersedes"
      ])

    with :ok <- Ledger.exec("DELETE FROM continuum_lessons WHERE lesson_id = #{lit(l["lesson_id"])}") do
      Ledger.exec(
        "INSERT INTO continuum_lessons (lesson_id, slug, minted_at, trigger_kind, source_episode_id, " <>
          "body, trust, supersedes, substrate_ref, forwarding) VALUES (" <>
          "#{lit(l["lesson_id"])}, #{lit(l["slug"])}, #{lit(l["minted_at"])}, #{lit(l["trigger_kind"])}, " <>
          "#{lit(l["source_episode_id"])}, #{lit(Jason.encode!(body))}, #{lit(l["trust"])}, " <>
          "#{lit(l["supersedes"])}, #{lit(l["substrate_ref"])}, #{lit(l["forwarding"])})"
      )
    end
  end

  def fetch_lesson(lesson_id) do
    case Ledger.query(
           "SELECT body, substrate_ref, forwarding FROM continuum_lessons WHERE lesson_id = #{lit(lesson_id)}"
         ) do
      {:ok, [[body, substrate_ref, forwarding] | _]} ->
        lesson =
          body
          |> decode(%{})
          |> Map.put("substrate_ref", substrate_ref)
          |> Map.put("forwarding", forwarding)

        {:ok, lesson}

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  def fetch_lesson_by_slug(slug) do
    case Ledger.query(
           "SELECT body, substrate_ref, forwarding FROM continuum_lessons WHERE slug = #{lit(slug)}"
         ) do
      {:ok, [[body, substrate_ref, forwarding] | _]} ->
        lesson =
          body
          |> decode(%{})
          |> Map.put("substrate_ref", substrate_ref)
          |> Map.put("forwarding", forwarding)

        {:ok, lesson}

      {:ok, []} ->
        :none

      {:error, _} = error ->
        error
    end
  end

  def list_lessons(limit \\ 500) do
    case Ledger.query("SELECT body, substrate_ref, forwarding FROM continuum_lessons LIMIT #{limit}") do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [body, substrate_ref, forwarding] ->
           body
           |> decode(%{})
           |> Map.put("substrate_ref", substrate_ref)
           |> Map.put("forwarding", forwarding)
         end)}

      {:error, _} = error ->
        error
    end
  end

  def insert_lesson_link(link) do
    with :ok <-
           Ledger.exec("DELETE FROM continuum_lesson_links WHERE document_id = #{lit(link["document_id"])}") do
      Ledger.exec(
        "INSERT INTO continuum_lesson_links (document_id, lesson_id, kind, target_ref, created_at) VALUES (" <>
          "#{lit(link["document_id"])}, #{lit(link["lesson_id"])}, #{lit(link["kind"])}, " <>
          "#{lit(link["target_ref"])}, #{lit(link["created_at"])})"
      )
    end
  end

  def links_for_lesson(lesson_id) do
    case Ledger.query(
           "SELECT document_id, lesson_id, kind, target_ref, created_at FROM continuum_lesson_links " <>
             "WHERE lesson_id = #{lit(lesson_id)}"
         ) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [doc, lid, kind, target, at] ->
           %{
             "document_id" => doc,
             "lesson_id" => lid,
             "kind" => kind,
             "target_ref" => target,
             "created_at" => at
           }
         end)}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Magic Words (§addendum — Wave 6)

  def insert_word(w) do
    payload =
      Map.take(w, [
        "word_id",
        "spellings",
        "capability",
        "capability_tags",
        "description",
        "version",
        "registered_by",
        "registered_at",
        "state"
      ])

    with :ok <- Ledger.exec("DELETE FROM continuum_words WHERE word_id = #{lit(w["word_id"])}") do
      Ledger.exec(
        "INSERT INTO continuum_words (word_id, payload, registered_at) VALUES (" <>
          "#{lit(w["word_id"])}, #{lit(Jason.encode!(payload))}, #{lit(w["registered_at"])})"
      )
    end
  end

  def fetch_word(word_id) do
    case Ledger.query("SELECT payload FROM continuum_words WHERE word_id = #{lit(word_id)}") do
      {:ok, [[payload] | _]} -> {:ok, decode(payload, %{})}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  def list_words(limit \\ 500) do
    case Ledger.query("SELECT payload FROM continuum_words LIMIT #{limit}") do
      {:ok, rows} -> {:ok, Enum.map(rows, fn [payload] -> decode(payload, %{}) end)}
      {:error, _} = error -> error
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

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
  defp to_int(nil), do: 0

  defp to_float(n) when is_float(n), do: n
  defp to_float(n) when is_integer(n), do: n * 1.0
  defp to_float(n) when is_binary(n), do: case(Float.parse(n), do: ({f, _} -> f; :error -> nil))
  defp to_float(nil), do: nil
end
