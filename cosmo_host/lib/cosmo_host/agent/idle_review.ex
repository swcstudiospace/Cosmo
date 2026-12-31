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
  over the review itself.

  The pass runs in its own task, never in this server's
  message loop: turns keep recording activity while a pass is
  in flight, and a pass that raises, exits or returns an
  unexpected shape is recorded as a failed pass, never a
  crashed server. Boot counts as activity — a host that just
  started has not proven itself idle, so the first pass waits
  a full idle spell like any other.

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
    if Keyword.get(opts, :subscribe, true), do: subscribe_turns()

    state = %{
      idle_for: Keyword.get(opts, :idle_for_ms, @idle_for_ms),
      check: Keyword.get(opts, :check_ms, @check_ms),
      probe: Keyword.get(opts, :probe, &live_sessions/0),
      review: Keyword.get(opts, :review, &review_history/0),
      store: Keyword.get_lazy(opts, :store, &Store.default/0),
      last_activity_at: DateTime.utc_now(),
      reviewed: false,
      running: false
    }

    Process.send_after(self(), :check, state.check)
    {:ok, state}
  end

  @impl true
  def handle_info({:agent_turn, _id, _summary}, state) do
    {:noreply, %{state | last_activity_at: DateTime.utc_now(), reviewed: false}}
  end

  def handle_info({:review_done, outcome}, state) do
    record_run(state, outcome)
    {:noreply, %{state | reviewed: true, running: false}}
  end

  def handle_info(:check, state) do
    state = maybe_review(state)
    Process.send_after(self(), :check, state.check)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # A subscription that cannot be taken (the turns feed not up
  # yet at boot) must not crash the between-turns tree: activity
  # then rests on the live-session probe alone.
  defp subscribe_turns do
    CosmoHost.Agent.subscribe_turns()
  catch
    :exit, reason ->
      Logger.warning("idle review: turns subscription failed: #{inspect(reason, limit: 10)}")
      :ok
  end

  defp maybe_review(%{reviewed: true} = state), do: state
  defp maybe_review(%{running: true} = state), do: state

  defp maybe_review(state) do
    signals = Map.put(safe_probe(state.probe), :last_activity_at, state.last_activity_at)

    if idle?(signals, DateTime.utc_now(), state.idle_for) do
      start_review(state)
      %{state | running: true}
    else
      state
    end
  end

  # The pass runs off the message loop, so activity keeps
  # recording while it works; its outcome arrives as a message.
  defp start_review(state) do
    server = self()
    review = state.review

    {:ok, _pid} =
      Task.start(fn -> send(server, {:review_done, run_safely(review)}) end)

    :ok
  end

  defp run_safely(review) do
    case review.() do
      {:ok, records} when is_list(records) -> %{"records" => length(records)}
      {:error, reason} -> %{"error" => inspect(reason, limit: 10)}
      other -> %{"error" => "unexpected review result: #{inspect(other, limit: 10)}"}
    end
  rescue
    exception -> %{"error" => "review raised: #{inspect(exception, limit: 10)}"}
  catch
    kind, reason -> %{"error" => "review #{kind}: #{inspect(reason, limit: 10)}"}
  end

  defp record_run(state, outcome) do
    record = Map.put(outcome, "at", DateTime.to_iso8601(DateTime.utc_now()))

    stored =
      try do
        state.store.put("idle-review", "last-run", record)
      rescue
        exception -> {:error, exception}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    with {:error, reason} <- stored do
      Logger.warning("idle review: run not recorded: #{inspect(reason, limit: 10)}")
    end

    Logger.info("idle review: pass at #{record["at"]}: #{inspect(outcome, limit: 10)}")
  end

  # A probe that raises, exits or returns a non-map reads as
  # unknown activity — which never reads idle.
  defp safe_probe(probe) do
    case probe.() do
      %{} = signals -> signals
      _other -> %{active_sessions: :unknown}
    end
  rescue
    _exception -> %{active_sessions: :unknown}
  catch
    _kind, _reason -> %{active_sessions: :unknown}
  end

  # The host's own activity signal: live agent sessions.
  defp live_sessions do
    %{active_sessions: DynamicSupervisor.count_children(CosmoHost.Agent.SessionSupervisor).active}
  catch
    :exit, _ -> %{active_sessions: :unknown}
  end

  defp review_history, do: CosmoHost.Learning.SessionReview.review_closed_episodes([])
end
