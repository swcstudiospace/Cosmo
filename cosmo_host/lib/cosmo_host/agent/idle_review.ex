defmodule CosmoHost.Agent.IdleReview do
  @moduledoc """
  Idle background learning review (50 logic upgrades, A-11).

  Session reviews (`CosmoHost.Learning.SessionReview`) ran at
  episode close and on demand, but nothing ran them as
  background work: closed episodes nobody revisited were only
  reviewed if their own close hook fired, and a history that
  accumulated while the host was busy waited for an operator.

  This server is the idle queue for those reviews. It watches
  the host's own activity signals — agent turns on the
  `agent:turns` feed and the live-session count — and when the
  host has been idle for a spell (no live sessions, no turn for
  `@idle_for_ms`), it runs one bounded review pass over the
  closed-episode history through the existing review, whose
  outputs land in the existing learning store with efficacy
  tracking unchanged. One pass per idle period: the queue
  drains once, then sleeps until activity has come and gone
  again — dormancy between wake checks, not a polling loop
  over the review itself. A pass that finds the ledger off
  records that and waits for the next idle period.

  Between-turns work, so it lives in the between-turns tree
  beside the curator; tests turn it off with the
  `:agent_idle_review` config and start their own with
  injected `:probe` / `:review` seams.
  """

  use GenServer

  alias CosmoHost.Agent.Scheduler.Store

  require Logger

  @idle_for_ms 5 * 60 * 1_000
  @check_ms 60 * 1_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc """
  Whether the host reads idle from its activity `signals`
  (`:active_sessions`, `:last_activity_at`) at `now`: no live
  sessions, and no activity for at least `idle_for_ms`. A host
  whose session count is unknown never reads idle — reviews
  run on evidence, not on absence.
  """
  @spec idle?(map(), DateTime.t(), pos_integer()) :: boolean()
  def idle?(signals, now, idle_for_ms \\ @idle_for_ms) do
    signals[:active_sessions] == 0 and
      case signals[:last_activity_at] do
        %DateTime{} = last -> DateTime.diff(now, last, :millisecond) >= idle_for_ms
        _ -> false
      end
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(opts) do
    if Keyword.get(opts, :subscribe, true), do: CosmoHost.Agent.subscribe_turns()

    state = %{
      idle_for: Keyword.get(opts, :idle_for_ms, @idle_for_ms),
      check: Keyword.get(opts, :check_ms, @check_ms),
      probe: Keyword.get(opts, :probe, &live_sessions/0),
      review: Keyword.get(opts, :review, &review_history/0),
      store: Keyword.get_lazy(opts, :store, &Store.default/0),
      last_activity_at: DateTime.utc_now(),
      reviewed: false
    }

    Process.send_after(self(), :check, state.check)
    {:ok, state}
  end

  @impl true
  def handle_info({:agent_turn, _id, _summary}, state) do
    {:noreply, %{state | last_activity_at: DateTime.utc_now(), reviewed: false}}
  end

  def handle_info(:check, state) do
    state = maybe_review(state)
    Process.send_after(self(), :check, state.check)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp maybe_review(%{reviewed: true} = state), do: state

  defp maybe_review(state) do
    signals = Map.put(state.probe.(), :last_activity_at, state.last_activity_at)

    if idle?(signals, DateTime.utc_now(), state.idle_for) do
      run_review(state)
      %{state | reviewed: true}
    else
      state
    end
  end

  defp run_review(state) do
    outcome =
      case state.review.() do
        {:ok, records} -> %{"records" => length(records)}
        {:error, reason} -> %{"error" => inspect(reason, limit: 10)}
        other -> %{"error" => "unexpected review result: #{inspect(other, limit: 10)}"}
      end

    record = Map.put(outcome, "at", DateTime.to_iso8601(DateTime.utc_now()))

    with {:error, reason} <- state.store.put("idle-review", "last-run", record) do
      Logger.warning("idle review: run not recorded: #{inspect(reason, limit: 10)}")
    end

    Logger.info("idle review: pass at #{record["at"]}: #{inspect(outcome, limit: 10)}")
  end

  # The host's own activity signal: live agent sessions.
  defp live_sessions do
    %{active_sessions: DynamicSupervisor.count_children(CosmoHost.Agent.SessionSupervisor).active}
  catch
    :exit, _ -> %{active_sessions: :unknown}
  end

  defp review_history, do: CosmoHost.Learning.SessionReview.review_closed_episodes([])
end
