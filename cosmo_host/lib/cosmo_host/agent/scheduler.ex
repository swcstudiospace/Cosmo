defmodule CosmoHost.Agent.Scheduler.Store do
  @moduledoc """
  Keyed records of the engine's between-turn processes (schedules, goals):
  receipts in the continuum ledger when it is enabled, else memory. A put
  replaces the record under its key.
  """

  alias CosmoHost.Continuum.Ledger

  @callback put(collection :: String.t(), key :: String.t(), map()) :: :ok | {:error, term()}
  @callback all(collection :: String.t()) :: {:ok, [map()]} | {:error, term()}

  @doc "The configured store, else the ledger when it is enabled, else memory."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_store) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.Memory)
  end

  @doc "Remove the record under `key`."
  @spec delete(module(), String.t(), String.t()) :: :ok | {:error, term()}
  def delete(store, collection, key), do: store.put(collection, key, %{"deleted" => true})
end

defmodule CosmoHost.Agent.Scheduler.Store.Memory do
  @moduledoc false

  @behaviour CosmoHost.Agent.Scheduler.Store

  use Agent

  def start_link(_arg), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @impl true
  def put(collection, key, value),
    do: Agent.update(__MODULE__, &Map.put(&1, {collection, key}, value))

  @impl true
  def all(collection) do
    records =
      Agent.get(__MODULE__, fn map ->
        for {{^collection, _key}, value} <- map, value["deleted"] != true, do: value
      end)

    {:ok, records}
  end
end

defmodule CosmoHost.Agent.Scheduler.Store.Ledger do
  @moduledoc false

  @behaviour CosmoHost.Agent.Scheduler.Store

  alias CosmoHost.Continuum.Ledger

  @tool "agent.store"
  @limit 50_000

  @impl true
  def put(collection, key, value) do
    Ledger.seed_receipt(
      "rcpt-agentstore-" <> collection <> "-" <> key,
      @tool,
      "OK",
      Jason.encode!(value),
      "agent-store/" <> collection
    )
  end

  @impl true
  def all(collection) do
    with {:ok, receipts} <-
           Ledger.receipts_for_correlation("agent-store/" <> collection, @limit) do
      records =
        for %{"tool" => @tool, "detail" => detail} <- receipts,
            value = Jason.decode!(detail),
            value["deleted"] != true,
            do: value

      {:ok, records}
    end
  end
end

defmodule CosmoHost.Agent.Scheduler do
  @moduledoc """
  Durable schedules of agent sessions: a heartbeat every `n` milliseconds, or
  once at a UTC time. One timer runs to the next due occurrence.

  An occurrence is identified by its scheduled instant. The schedule is
  persisted as past that instant before the prompt is submitted, so an instant
  fires at most once across restarts. One persisted without a result was cut off
  in between: it is submitted again at load, under the same input key, so the
  session records it once. Instants missed while the scheduler was down or busy
  collapse into one catch-up for the latest of them.

  A fired prompt is submitted in lane `continuation`, source `runtime`.
  """

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.Telemetry

  require Logger

  @collection "schedules"
  @min_every_ms 60_000
  @max_per_session 20
  @max_done 10
  @max_prompt 16_000
  @history 20
  @max_sleep_ms 3_600_000
  @retry_ms 5_000

  @type spec :: {:every, pos_integer()} | {:at, DateTime.t()}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Add a schedule for a session. `{:every, ms}` needs at least a minute
  (`:agent_schedule_min_ms`). Option `:tag` marks schedules the engine owns.
  """
  @spec add(String.t(), spec(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def add(session_id, spec, prompt, opts \\ []) do
    with :ok <- check_prompt(prompt),
         :ok <- check_spec(spec),
         {:ok, _status} <- session(session_id) do
      GenServer.call(__MODULE__, {:add, session_id, spec, prompt, opts[:tag]})
    end
  end

  @doc "The schedules of one session, or of all with `nil`, oldest first."
  @spec list(String.t() | nil) :: {:ok, [map()]} | {:error, term()}
  def list(session_id \\ nil), do: GenServer.call(__MODULE__, {:list, session_id})

  @spec pause(String.t()) :: {:ok, map()} | {:error, term()}
  def pause(id), do: GenServer.call(__MODULE__, {:pause, id})

  @doc "A resumed heartbeat continues at its next future instant."
  @spec resume(String.t()) :: {:ok, map()} | {:error, term()}
  def resume(id), do: GenServer.call(__MODULE__, {:resume, id})

  @spec remove(String.t()) :: :ok | {:error, term()}
  def remove(id), do: GenServer.call(__MODULE__, {:remove, id})

  @doc "Remove a session's schedules carrying `tag`."
  @spec remove_tagged(String.t(), String.t()) :: :ok | {:error, term()}
  def remove_tagged(session_id, tag),
    do: GenServer.call(__MODULE__, {:remove_tagged, session_id, tag})

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init(_opts) do
    state = %{store: Store.default(), schedules: %{}, loaded: false, timer: nil}
    {:ok, state, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state), do: {:noreply, load(state)}

  @impl true
  def handle_call(_request, _from, %{loaded: false} = state),
    do: {:reply, {:error, :unavailable}, state}

  def handle_call({:add, session_id, spec, prompt, tag}, _from, state) do
    live =
      Enum.count(state.schedules, fn {_id, s} ->
        s["session_id"] == session_id and s["state"] != "done"
      end)

    if live >= @max_per_session do
      {:reply, {:error, :too_many_schedules}, state}
    else
      schedule = new_schedule(session_id, spec, prompt, tag)

      case save(state, schedule) do
        {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
        {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
      end
    end
  end

  def handle_call({:list, session_id}, _from, state) do
    schedules =
      state.schedules
      |> Map.values()
      |> Enum.filter(&(session_id == nil or &1["session_id"] == session_id))
      |> Enum.sort_by(&{&1["created_at"], &1["id"]})
      |> Enum.map(&view/1)

    {:reply, {:ok, schedules}, state}
  end

  def handle_call({:pause, id}, _from, state),
    do: change(state, id, "active", &%{&1 | "state" => "paused"})

  def handle_call({:resume, id}, _from, state) do
    change(state, id, "paused", fn schedule ->
      %{schedule | "state" => "active", "next_at" => future(schedule, now())}
    end)
  end

  def handle_call({:remove, id}, _from, state) do
    with true <- is_map_key(state.schedules, id),
         {:ok, state} <- drop(state, id) do
      {:reply, :ok, arm(state)}
    else
      false -> {:reply, {:error, :not_found}, state}
      {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
    end
  end

  def handle_call({:remove_tagged, session_id, tag}, _from, state) do
    ids =
      for {id, %{"session_id" => ^session_id, "tag" => ^tag}} <- state.schedules, do: id

    state =
      Enum.reduce(ids, state, fn id, acc ->
        case drop(acc, id) do
          {:ok, acc} -> acc
          {:error, _} -> acc
        end
      end)

    {:reply, :ok, arm(state)}
  end

  @impl true
  def handle_info(:load, state), do: {:noreply, load(state)}

  def handle_info(:resubmit, state) do
    cut_off =
      for {_id, %{"occurrences" => [latest | _]} = schedule} <- state.schedules,
          not is_map_key(latest, "result"),
          do: schedule

    {:noreply, Enum.reduce(cut_off, state, &record_result(&2, &1, submit(&1)))}
  end

  def handle_info({:timeout, timer, :due}, %{timer: timer} = state) do
    now = now()

    due =
      for {_id, %{"state" => "active", "next_at" => at} = s} <- state.schedules,
          at <= now,
          do: s

    {state, failed?} =
      due
      |> Enum.sort_by(& &1["next_at"])
      |> Enum.reduce({%{state | timer: nil}, false}, fn schedule, {acc, failed?} ->
        case fire(acc, schedule, now) do
          {:ok, acc} -> {acc, failed?}
          {:error, acc} -> {acc, true}
        end
      end)

    {:noreply, arm(state, if(failed?, do: @retry_ms, else: 0))}
  end

  def handle_info(_stale, state), do: {:noreply, state}

  # ------------------------------------------------------------------

  defp load(state) do
    case state.store.all(@collection) do
      {:ok, records} ->
        send(self(), :resubmit)
        arm(%{state | loaded: true, schedules: Map.new(records, &{&1["id"], &1})})

      {:error, reason} ->
        Logger.warning("agent scheduler: store unavailable: #{inspect(reason)}")
        Process.send_after(self(), :load, @retry_ms)
        state
    end
  end

  # The claim is durable before the prompt goes out.
  defp fire(state, %{"next_at" => at} = schedule, now) do
    {instant, missed, next, status} =
      case schedule do
        %{"every_ms" => every} when is_integer(every) ->
          missed = div(now - at, every)
          instant = at + missed * every
          {instant, missed, instant + every, "active"}

        _once ->
          {at, 0, nil, "done"}
      end

    occurrence = %{"instant" => instant, "fired_at" => now, "missed" => missed}

    claimed = %{
      schedule
      | "next_at" => next,
        "state" => status,
        "occurrences" => Enum.take([occurrence | schedule["occurrences"]], @history)
    }

    case save(state, claimed) do
      {:ok, state} ->
        {:ok, state |> record_result(claimed, submit(claimed)) |> prune(schedule["session_id"])}

      {:error, reason} ->
        Logger.warning("agent scheduler: cannot claim #{schedule["id"]}: #{inspect(reason)}")
        {:error, state}
    end
  end

  # A heartbeat does not pile up behind an input still queued.
  defp submit(%{"every_ms" => every, "session_id" => session_id} = schedule)
       when is_integer(every) do
    case Agent.status(session_id) do
      {:ok, %{"queued" => queued}} when queued > 0 -> {:error, :input_queued}
      _ -> send_prompt(schedule)
    end
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp submit(schedule), do: send_prompt(schedule)

  defp send_prompt(%{"session_id" => session_id, "prompt" => prompt} = schedule) do
    %{"id" => id, "occurrences" => [%{"instant" => instant} | _]} = schedule
    opts = [lane: "continuation", source: "runtime", key: "#{id}@#{instant}"]

    case Agent.submit(session_id, prompt, opts) do
      {:ok, _input} -> :ok
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp record_result(state, %{"occurrences" => [latest | rest]} = schedule, result) do
    {text, schedule} =
      case result do
        :ok ->
          {"submitted", schedule}

        # A spent one-shot has no next time to resume to: it stays done.
        {:error, :not_found} when is_integer(:erlang.map_get("next_at", schedule)) ->
          {"failed: not_found", %{schedule | "state" => "paused"}}

        {:error, :input_queued} ->
          {"skipped: input already queued", schedule}

        {:error, reason} ->
          {"failed: " <> inspect(reason), schedule}
      end

    schedule = %{schedule | "occurrences" => [Map.put(latest, "result", text) | rest]}

    case save(state, schedule) do
      {:ok, state} ->
        state

      # The claim is stored; the outcome note goes with the next write.
      {:error, reason} ->
        detail = "result of #{schedule["id"]} not stored: #{inspect(reason)}"
        correlation = "agent/" <> schedule["session_id"]
        Telemetry.record_later("agent.store", "refused", detail, correlation)
        put_in(state.schedules[schedule["id"]], schedule)
    end
  end

  # Fired one-shots are kept for reading, a few per session.
  defp prune(state, session_id) do
    state.schedules
    |> Map.values()
    |> Enum.filter(&(&1["session_id"] == session_id and &1["state"] == "done"))
    |> Enum.sort_by(& &1["created_at"], :desc)
    |> Enum.drop(@max_done)
    |> Enum.reduce(state, fn schedule, acc ->
      case drop(acc, schedule["id"]) do
        {:ok, acc} -> acc
        {:error, _} -> acc
      end
    end)
  end

  defp change(state, id, from, fun) do
    case state.schedules do
      %{^id => %{"state" => ^from} = schedule} ->
        schedule = fun.(schedule)

        case save(state, schedule) do
          {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
          {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
        end

      %{^id => _} ->
        {:reply, {:error, :invalid_state}, state}

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  defp save(state, %{"id" => id} = schedule) do
    with :ok <- state.store.put(@collection, id, schedule),
         do: {:ok, put_in(state.schedules[id], schedule)}
  end

  defp drop(state, id) do
    with :ok <- Store.delete(state.store, @collection, id),
         do: {:ok, %{state | schedules: Map.delete(state.schedules, id)}}
  end

  defp arm(state, at_least \\ 0) do
    if state.timer, do: :erlang.cancel_timer(state.timer)

    instants = for {_id, %{"state" => "active", "next_at" => at}} <- state.schedules, do: at

    case instants do
      [] ->
        %{state | timer: nil}

      _ ->
        delay = (Enum.min(instants) - now()) |> max(at_least) |> min(@max_sleep_ms)
        %{state | timer: :erlang.start_timer(delay, self(), :due)}
    end
  end

  defp new_schedule(session_id, spec, prompt, tag) do
    now = now()

    {every, next} =
      case spec do
        {:every, ms} -> {ms, now + ms}
        {:at, at} -> {nil, DateTime.to_unix(at, :millisecond)}
      end

    %{
      "id" => "sch-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)),
      "session_id" => session_id,
      "every_ms" => every,
      "next_at" => next,
      "prompt" => prompt,
      "tag" => tag,
      "state" => "active",
      "occurrences" => [],
      "created_at" => now
    }
  end

  # The first instant of the heartbeat's grid after `now`; a one-shot keeps its time.
  defp future(%{"every_ms" => every, "next_at" => at}, now)
       when is_integer(every) and at <= now,
       do: at + (div(now - at, every) + 1) * every

  defp future(%{"next_at" => at}, _now), do: at

  defp view(schedule) do
    %{
      "id" => schedule["id"],
      "session_id" => schedule["session_id"],
      "kind" => if(schedule["every_ms"], do: "every", else: "once"),
      "every_seconds" => schedule["every_ms"] && div(schedule["every_ms"], 1000),
      "next_at" => iso(schedule["next_at"]),
      "prompt" => schedule["prompt"],
      "tag" => schedule["tag"],
      "state" => schedule["state"],
      "occurrences" =>
        Enum.map(schedule["occurrences"], fn o ->
          %{o | "instant" => iso(o["instant"]), "fired_at" => iso(o["fired_at"])}
        end)
    }
  end

  defp iso(nil), do: nil
  defp iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp now, do: System.os_time(:millisecond)

  defp session(session_id) do
    case Agent.status(session_id) do
      {:ok, %{"state" => state} = status} when state != "unreadable" -> {:ok, status}
      _ -> {:error, :unknown_session}
    end
  end

  defp check_prompt(prompt) when is_binary(prompt) do
    if String.valid?(prompt) and String.trim(prompt) != "" and byte_size(prompt) <= @max_prompt,
      do: :ok,
      else: {:error, :invalid_prompt}
  end

  defp check_prompt(_prompt), do: {:error, :invalid_prompt}

  defp check_spec({:every, ms}) when is_integer(ms) do
    if ms >= Application.get_env(:cosmo_host, :agent_schedule_min_ms, @min_every_ms),
      do: :ok,
      else: {:error, :invalid_interval}
  end

  defp check_spec({:at, %DateTime{utc_offset: 0, std_offset: 0}}), do: :ok
  defp check_spec({:at, _}), do: {:error, :invalid_time}
  defp check_spec(_spec), do: {:error, :invalid_interval}
end
