defmodule OmegaHost.Learning.Episodes do
  @moduledoc """
  The episode layer (design §1.1/§1.2): supervised host operations
  that make the `correlation_id` join real.

  An episode opens when work starts under a correlation id and
  closes when the work's surface says so. Opening registers the
  companion graph `lc-episode-<episode_id>` — born
  `evidence_policy: "outcome-typed"` (amendment A-1), because
  episode and forge graphs are exactly the graphs the design says
  must be outcome-typed from birth — writes the episode row, and
  ledgers an open receipt. Closing materialises the episode's
  invocations from the telemetry join (the `tele-` rows under the
  correlation, plus invocations noted live through this process),
  computes duration from the join, records the closing outcome when
  one is supplied, applies efficacy credit (the outcome's primary
  artefact at full credit; invoked artefacts at the 0.25 support
  share), drives the satellite outcome node on the companion graph
  (proposed → activated → landed on the outcome's own evidence —
  which, on an outcome-typed graph, means a fail or self outcome's
  satellite honestly stays unlanded), and writes the closed row.

  The process holds the open-episode registry; the ledger row is
  the durable record, this process is the live one.
  """

  use GenServer

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning
  alias OmegaHost.Learning.Store

  # ------------------------------------------------------------------
  # Client

  def start_link(_opts), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  @doc """
  Open an episode. Required: `episode_id` (= the work's correlation
  id) and `task_class`. The companion outcome-typed graph is
  registered and the episode row written before this returns.
  """
  def open_episode(attrs), do: GenServer.call(__MODULE__, {:open, attrs}, 60_000)

  @doc "Note one live invocation against an open episode (tool name + outcome class)."
  def note_invocation(episode_id, tool, outcome),
    do: GenServer.cast(__MODULE__, {:note, episode_id, tool, to_string(outcome)})

  @doc """
  Close an episode. `opts` may carry `outcome:` (an outcome attrs
  map per the contract — recorded first, then credited) and
  `state:` (`"closed"` default, `"closed-held"` for hold-age
  closes, §1.1).
  """
  def close_episode(episode_id, opts \\ []), do: GenServer.call(__MODULE__, {:close, episode_id, opts}, 120_000)

  @doc "The live (in-process) view of an open episode, or the ledger row for a closed one."
  def get_episode(episode_id), do: GenServer.call(__MODULE__, {:get, episode_id})

  @doc "The companion graph id for an episode."
  def companion_graph(episode_id), do: "lc-episode-" <> episode_id

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:open, attrs}, _from, state) do
    episode_id = attrs["episode_id"]
    graph_id = companion_graph(episode_id)

    ep = %{
      "episode_id" => episode_id,
      "graph_ids" => Enum.uniq([graph_id | (attrs["graph_ids"] || [])]),
      "opened_at" => Continuum.iso_now(),
      "closed_at" => nil,
      "state" => "open",
      "surface" => attrs["surface"] || "omega-host",
      "principal" => attrs["principal"] || "unknown",
      "task_class" => attrs["task_class"] || "other",
      "task_shape" => attrs["task_shape"] || %{},
      "invocations" => [],
      "duration_ms" => 0,
      "outcome_refs" => [],
      "evidence_refs" => []
    }

    result =
      if Ledger.enabled?() do
        with :ok <- Store.ensure_tables(),
             :ok <- Ledger.register_graph(graph_id, "Learning episode " <> episode_id, ep["surface"]),
             :ok <- Store.declare_policy(graph_id, "outcome-typed"),
             :ok <- Store.insert_episode(ep),
             :ok <-
               Ledger.seed_receipt(
                 receipt_id("epo"),
                 "learning.episode.open",
                 "open",
                 "episode opened; task_class=#{ep["task_class"]} surface=#{ep["surface"]}",
                 episode_id
               ) do
          {:ok, ep}
        end
      else
        {:ok, ep}
      end

    case result do
      {:ok, _} ->
        # §6.1's open seam (Wave 6): the gap detector runs over
        # the opening episode's shape — the Plume shape, the gap
        # named before the stall. Fail-soft by design; the hook's
        # own module guarantees it.
        safe_suggest(fn -> OmegaHost.Learning.Suggest.on_episode_open(ep) end)
        {:reply, {:ok, ep}, Map.put(state, episode_id, %{ep: ep, noted: []})}

      {:error, _} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:close, episode_id, opts}, _from, state) do
    case Map.fetch(state, episode_id) do
      :error ->
        {:reply, {:error, "no open episode: #{episode_id}"}, state}

      {:ok, entry} ->
        {reply, new_entry} = do_close(entry, opts)
        {:reply, reply, Map.put(state, episode_id, new_entry)}
    end
  end

  def handle_call({:get, episode_id}, _from, state) do
    reply =
      case Map.fetch(state, episode_id) do
        {:ok, entry} -> {:ok, entry.ep}
        :error -> if Ledger.enabled?(), do: Store.fetch_episode(episode_id), else: :none
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_cast({:note, episode_id, tool, outcome}, state) do
    case Map.fetch(state, episode_id) do
      {:ok, entry} ->
        noted = entry.noted ++ [%{"tool" => tool, "outcome" => outcome, "at" => Continuum.iso_now()}]
        {:noreply, Map.put(state, episode_id, %{entry | noted: noted})}

      :error ->
        {:noreply, state}
    end
  end

  # ------------------------------------------------------------------
  # Close

  defp do_close(entry, opts) do
    ep = entry.ep
    episode_id = ep["episode_id"]
    invocations = aggregate_invocations(episode_id, entry.noted)
    duration = duration_ms(episode_id, entry.noted, ep)

    outcome_result =
      case Keyword.get(opts, :outcome) do
        nil -> nil
        attrs -> Learning.record_outcome(Map.put(attrs, "episode_id", episode_id))
      end

    {outcome_refs, evidence_refs, satellite} =
      case outcome_result do
        {:ok, outcome} ->
          satellite = drive_satellite(ep, outcome)
          apply_support_credit(ep, outcome, invocations)
          {[outcome["outcome_id"]], outcome["evidence_refs"] || [], satellite}

        _ ->
          {[], [], nil}
      end

    closed =
      ep
      |> Map.merge(%{
        "state" => Keyword.get(opts, :state, "closed"),
        "closed_at" => Continuum.iso_now(),
        "invocations" => invocations,
        "duration_ms" => duration,
        "outcome_refs" => outcome_refs,
        "evidence_refs" => evidence_refs
      })

    write_result =
      if Ledger.enabled?() do
        with :ok <- Store.insert_episode(closed),
             :ok <-
               Ledger.seed_receipt(
                 receipt_id("epc"),
                 "learning.episode.close",
                 closed["state"],
                 "invocations=#{length(invocations)} outcomes=#{length(outcome_refs)} satellite=#{inspect(satellite)}",
                 episode_id
               ) do
          :ok
        end
      else
        :ok
      end

    result = %{
      "episode" => closed,
      "outcome" => if(match?({:ok, _}, outcome_result), do: elem(outcome_result, 1)),
      "satellite" => satellite,
      "write" => write_result
    }

    # The close seams (Wave 6, discharging R-W5-6's entry
    # points): the session review (lesson leg + skill leg) runs
    # first, while the episode's effective outcome is exactly
    # the one it closed with; the §6 detector's close pass runs
    # after it. Both hooks are fail-soft — a review or detector
    # failure can never fail a close — and both ledger their
    # own receipts, so the wiring is auditable from the ledger.
    if write_result == :ok do
      safe_session_review(episode_id)
      safe_suggest(fn -> OmegaHost.Learning.Suggest.on_episode_close(closed) end)
    end

    {{:ok, result}, %{entry | ep: closed}}
  end

  # Fail-soft at the seam itself (in addition to Suggest.safe/1):
  # no raise/exit/throw from a hook may crash this GenServer.
  defp safe_suggest(fun) do
    fun.()
  rescue
    error -> {:error, {:suggest_failed, Exception.message(error)}}
  catch
    kind_, reason -> {:error, {:suggest_failed, {kind_, reason}}}
  end

  # Fail-soft like Suggest.safe/1: a review failure can never fail a close.
  defp safe_session_review(episode_id) do
    OmegaHost.Learning.SessionReview.review_episode(episode_id)
  rescue
    error -> {:error, {:session_review_failed, Exception.message(error)}}
  catch
    kind, reason -> {:error, {:session_review_failed, {kind, reason}}}
  end

  # The telemetry join (§1.2): tele- rows under the correlation,
  # tallied per tool, merged with the invocations noted live.
  defp aggregate_invocations(episode_id, noted) do
    tele =
      if Ledger.enabled?() do
        case Ledger.receipts_for_correlation(episode_id, 500) do
          {:ok, rows} ->
            rows
            |> Enum.filter(&String.starts_with?(&1["receipt_id"], "tele-"))
            |> Enum.map(fn r -> %{"tool" => r["tool"], "outcome" => r["outcome"], "at" => r["ts"]} end)

          _ ->
            []
        end
      else
        []
      end

    (tele ++ noted)
    |> Enum.group_by(& &1["tool"])
    |> Enum.map(fn {tool, rows} ->
      %{
        "tool" => tool,
        "count" => length(rows),
        "outcomes" => Enum.frequencies_by(rows, & &1["outcome"])
      }
    end)
    |> Enum.sort_by(& &1["tool"])
  end

  defp duration_ms(episode_id, noted, ep) do
    stamps =
      if Ledger.enabled?() do
        case Ledger.receipts_for_correlation(episode_id, 500) do
          {:ok, rows} -> Enum.map(rows, & &1["ts"])
          _ -> []
        end
      else
        []
      end

    all = stamps ++ Enum.map(noted, & &1["at"]) ++ [ep["opened_at"], Continuum.iso_now()]

    parsed =
      all
      |> Enum.map(fn ts ->
        case DateTime.from_iso8601(ts) do
          {:ok, dt, _} -> dt
          _ -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)

    case parsed do
      [] -> 0
      _ -> DateTime.diff(Enum.max(parsed, DateTime), Enum.min(parsed, DateTime), :millisecond)
    end
  end

  # Support credit (§2.2): every artefact invoked along the way takes
  # the 0.25 share of the episode's scored outcome — except the
  # primary artefact, which record_outcome already credited in full.
  defp apply_support_credit(ep, outcome, invocations) do
    if OmegaHost.Learning.Outcome.scored?(outcome) do
      primary = outcome["artefact_ref"]

      Enum.each(invocations, fn inv ->
        tool = inv["tool"]

        if tool != primary do
          {kind, id} =
            if String.starts_with?(tool, "skill:") do
              {"skill", String.trim_leading(tool, "skill:")}
            else
              {"tool", tool}
            end

          Learning.apply_efficacy(%{
            "artefact_kind" => kind,
            "artefact_id" => id,
            "version" => outcome["artefact_version"] || Learning.default_version(),
            "score" => outcome["score"],
            "credit" => :support,
            "task_class" => ep["task_class"]
          })
        end
      end)
    end

    :ok
  end

  # The satellite outcome node (§1.1): proposed at close on the
  # companion graph, landed when its outcome row is written — the
  # landing cites the outcome receipt itself, so on this
  # outcome-typed graph a fail/self outcome's satellite stays
  # unlanded and says why. Best-effort by design: the episode's
  # record stands on its rows, the satellite is the audit shape.
  defp drive_satellite(ep, outcome) do
    if Ledger.enabled?() do
      alias OmegaHost.Harness
      graph_id = companion_graph(ep["episode_id"])
      node_name = "outcome-" <> (outcome["outcome_id"] || "none")
      ref = "ledger://receipts/" <> outcome["outcome_id"]

      with {:ok, _} <- Harness.propose(graph_id, node_name, "Outcome " <> outcome["outcome_id"], ep["surface"]),
           {:ok, _} <- Harness.activate(graph_id <> "/" <> node_name) do
        case Harness.land(graph_id <> "/" <> node_name, ref) do
          {:ok, _} -> "landed"
          {:refused, why} -> "refused: " <> why
          {:error, reason} -> "error: " <> inspect(reason)
        end
      else
        {:refused, why} -> "refused: " <> why
        {:error, reason} -> "error: " <> inspect(reason)
      end
    else
      "skipped (ledger disabled)"
    end
  end

  defp receipt_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
