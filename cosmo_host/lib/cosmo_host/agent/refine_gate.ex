defmodule CosmoHost.Agent.RefineGate do
  @moduledoc """
  The post-compaction refine gate (A-06): after a compaction lands,
  should a refinement pass run over what it produced? The gate is a
  guard in the Allow/Ask/Deny discipline, with the work separated the
  way the source separates it:

  - `CosmoHost.Agent.RefineGate.Planner` proposes candidate actions
    from the latest `compaction_supervision` record;
  - `CosmoHost.Agent.RefineGate.Ranker` scores and orders them;
  - this module decides;
  - `CosmoHost.Agent.RefineGate.Executor` carries out an `allow`.

  The verdict:

  - `:allow` — the top candidate is deterministic and cost-free (the
    kept-tool-result prune) with a saving at or past
    `:agent_refine_allow_bytes` (default 4_000). It executes at once.
  - `:ask` — anything else worth doing costs a model call, so it is
    an operator question, never self-approved. The gate record in the
    journal is the question's durable form.
  - `:deny` — nothing to refine, a refinement already ran for this
    compaction (one per compaction), or the best score is not
    positive.

  `decide/2` is pure over the journal. `run/3` is the out-of-session
  form: it loads a session's journal, appends the gate record (denials
  are not recorded unless `:record_denials` is set — a denial is the
  common case and would be noise), and executes an `allow`. The live
  session evaluates the same decision at the end of every compaction
  (see `CosmoHost.Agent.Session`), journalling `allow` and `ask`
  verdicts beside the supervision record.
  """

  alias CosmoHost.Agent.{CompactionSupervision, Journal}
  alias CosmoHost.Agent.RefineGate.{Executor, Planner, Ranker}

  @default_allow_bytes 4_000

  @type verdict :: :allow | :ask | :deny

  @type decision :: %{
          verdict: verdict(),
          reason: atom(),
          for_through: non_neg_integer() | nil,
          candidate: map() | nil,
          candidates: [map()]
        }

  @doc "The byte saving at which a deterministic refinement auto-allows."
  @spec allow_bytes() :: non_neg_integer()
  def allow_bytes do
    case Application.get_env(:cosmo_host, :agent_refine_allow_bytes) do
      n when is_integer(n) and n >= 0 -> n
      _other -> @default_allow_bytes
    end
  end

  @doc """
  The gate's decision for a journal (oldest first). Options:
  `:allow_bytes` overrides the auto-allow threshold.
  """
  @spec decide([map()], keyword()) :: decision()
  def decide(records, opts \\ []) do
    case CompactionSupervision.latest(records) do
      nil ->
        %{
          verdict: :deny,
          reason: :no_supervision,
          for_through: nil,
          candidate: nil,
          candidates: []
        }

      %{"through" => through} ->
        if refined?(records, through) do
          %{
            verdict: :deny,
            reason: :already_refined,
            for_through: through,
            candidate: nil,
            candidates: []
          }
        else
          ranked = records |> Planner.plan() |> Ranker.rank()
          judge(ranked, through, Keyword.get(opts, :allow_bytes, allow_bytes()))
        end
    end
  end

  defp judge([], through, _allow_bytes) do
    %{
      verdict: :deny,
      reason: :nothing_to_refine,
      for_through: through,
      candidate: nil,
      candidates: []
    }
  end

  # Judged by candidate class, not by the top rank alone: a prune
  # below the auto-allow threshold must not shadow a model-cost
  # candidate that deserves an operator Ask.
  defp judge(ranked, through, allow_bytes) do
    prune = Enum.find(ranked, &(&1["action"] == "prune_kept_tool_results"))
    costly = Enum.find(ranked, &(&1["cost"] > 0 and &1["benefit"] > 0))
    base = %{for_through: through, candidates: ranked}

    cond do
      prune != nil and prune["score"] >= allow_bytes ->
        Map.merge(base, %{verdict: :allow, reason: :deterministic_saving, candidate: prune})

      costly != nil ->
        Map.merge(base, %{verdict: :ask, reason: :model_cost_needs_operator, candidate: costly})

      prune != nil ->
        Map.merge(base, %{verdict: :deny, reason: :below_threshold, candidate: prune})

      true ->
        Map.merge(base, %{
          verdict: :deny,
          reason: :nothing_to_refine,
          candidate: Ranker.top(ranked)
        })
    end
  end

  @doc "Whether a refinement already ran for the compaction at `through`."
  @spec refined?([map()], non_neg_integer()) :: boolean()
  def refined?(records, through) do
    Enum.any?(records, fn record ->
      record["kind"] == "refinement" and record["for_through"] == through
    end)
  end

  @doc "Every gate record in a journal, oldest first."
  @spec decisions([map()]) :: [map()]
  def decisions(records) do
    records
    |> Enum.sort_by(&(&1["seq"] || 0))
    |> Enum.filter(&(&1["kind"] == "refine_gate"))
  end

  @doc "The journal record of a decision."
  @spec gate_entry(decision()) :: map()
  def gate_entry(decision) do
    %{
      "kind" => "refine_gate",
      "for_through" => decision.for_through,
      "verdict" => Atom.to_string(decision.verdict),
      "reason" => Atom.to_string(decision.reason),
      "action" => decision.candidate && decision.candidate["action"],
      "score" => decision.candidate && decision.candidate["score"],
      "candidates" => decision.candidates
    }
  end

  @doc """
  Evaluate the gate for a session and journal the outcome: the gate
  record for `allow`/`ask` (and for `deny` only with
  `:record_denials`), plus the refinement entries an `allow` executes.
  Returns the decision.
  """
  @spec run(String.t(), keyword(), module()) :: {:ok, decision()} | {:error, term()}
  def run(session_id, opts \\ [], journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id) do
      decision = decide(records, opts)

      cond do
        decision.verdict == :allow ->
          case Executor.execute(session_id, records, decision, journal) do
            {:ok, _entries} -> {:ok, decision}
            {:error, _} = error -> error
          end

        decision.verdict == :ask or Keyword.get(opts, :record_denials, false) ->
          case append(journal, session_id, [gate_entry(decision)], records) do
            :ok -> {:ok, decision}
            {:error, _} = error -> error
          end

        true ->
          {:ok, decision}
      end
    end
  end

  # The warden's append pattern, as in Checkpoints: seq continues from
  # the journal's last record; the file lease is released after an
  # out-of-session write.
  defp append(journal, session_id, entries, records) do
    first = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1

    stamp = %{
      "turn" => (records |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    stamped =
      Enum.with_index(entries, fn entry, at ->
        stamp |> Map.merge(entry) |> Map.put("seq", first + at)
      end)

    result = journal.append(session_id, stamped)
    if journal in [Journal.File, Journal.Tee], do: Journal.File.close(session_id)
    result
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
