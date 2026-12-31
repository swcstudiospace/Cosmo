defmodule CosmoHost.Agent.Scheduler.Store do
  @moduledoc """
  Keyed records of the engine's between-turn processes (schedules, goals):
  receipts in the continuum ledger when it is enabled, else files. A put
  replaces the record under its key.
  """

  alias CosmoHost.Continuum.Ledger

  @callback put(collection :: String.t(), key :: String.t(), map()) :: :ok | {:error, term()}
  @callback all(collection :: String.t()) :: {:ok, [map()]} | {:error, term()}

  @doc "The configured store, else the ledger when it is enabled, else files."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_store) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.File)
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

defmodule CosmoHost.Agent.Scheduler.Store.File do
  @moduledoc """
  One JSON file per record under `config :cosmo_host, :agent_store_dir`
  (default `~/.omega-host/store`), replaced by rename once it is on disk.
  """

  @behaviour CosmoHost.Agent.Scheduler.Store

  require Logger

  @impl true
  def put(collection, key, %{"deleted" => true}) do
    case File.rm(path(collection, key)) do
      {:error, :enoent} -> :ok
      result -> result
    end
  end

  def put(collection, key, value) do
    path = path(collection, key)
    draft = path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.chmod(Path.dirname(path), 0o700),
         :ok <- write(draft, Jason.encode!(value)),
         :ok <- File.chmod(draft, 0o600) do
      File.rename(draft, path)
    end
  end

  @impl true
  def all(collection) do
    dir = Path.join(root(), collection)

    case File.ls(dir) do
      {:ok, names} ->
        read_all(for(name <- names, String.ends_with?(name, ".json"), do: Path.join(dir, name)))

      {:error, :enoent} ->
        {:ok, []}

      {:error, _} = error ->
        error
    end
  end

  # A damaged record is left where it is: it must not hold back the others.
  defp read_all(paths) do
    Enum.reduce_while(paths, {:ok, []}, fn path, {:ok, records} ->
      case File.read(path) do
        {:ok, bytes} ->
          case Jason.decode(bytes) do
            {:ok, record} ->
              {:cont, {:ok, [record | records]}}

            {:error, _} ->
              Logger.warning("agent store: #{path} is damaged and was skipped")
              {:cont, {:ok, records}}
          end

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp write(path, bytes) do
    case File.open(path, [:write, :raw, :binary], fn io ->
           with :ok <- :file.write(io, bytes), do: :file.sync(io)
         end) do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp path(collection, key),
    do: Path.join([root(), collection, URI.encode_www_form(key) <> ".json"])

  defp root do
    Application.get_env(:cosmo_host, :agent_store_dir) || Path.expand("~/.omega-host/store")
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

  Prompts are submitted from tasks, one at a time per session, so a session that
  does not answer holds back only its own schedules. A one-shot that could not be
  submitted is `firing` while it is out, then tried again with backoff; after 5
  tries it is `failed` and can be resumed. A heartbeat that fails 5 times in a
  row is paused.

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
  @max_failures 5
  @submit_retry_ms {30_000, 3_600_000}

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
      call({:add, session_id, spec, prompt, opts[:tag]})
    end
  end

  @doc "The schedules of one session, or of all with `nil`, oldest first."
  @spec list(String.t() | nil) :: {:ok, [map()]} | {:error, term()}
  def list(session_id \\ nil), do: call({:list, session_id})

  @spec pause(String.t()) :: {:ok, map()} | {:error, term()}
  def pause(id), do: call({:pause, id})

  @doc "A resumed heartbeat continues at its next future instant; a failed one-shot fires now."
  @spec resume(String.t()) :: {:ok, map()} | {:error, term()}
  def resume(id), do: call({:resume, id})

  @spec remove(String.t()) :: :ok | {:error, term()}
  def remove(id), do: call({:remove, id})

  @doc "Remove a session's schedules carrying `tag`."
  @spec remove_tagged(String.t(), String.t()) :: :ok | {:error, term()}
  def remove_tagged(session_id, tag), do: call({:remove_tagged, session_id, tag})

  @doc """
  Schedule one durable wake of a running session at `at` (a UTC DateTime or
  epoch milliseconds). A wake does not submit an input: it calls the session
  with `{:quota_wake, id, instant}` when it is due, so a parked turn resumes.
  At most one active wake per session and `:tag` exists; asking again returns
  the existing schedule instead of adding a duplicate.
  """
  @spec wake(String.t(), DateTime.t() | integer(), keyword()) :: {:ok, map()} | {:error, term()}
  def wake(session_id, at, opts \\ []) do
    at_ms =
      case at do
        %DateTime{} = datetime -> DateTime.to_unix(datetime, :millisecond)
        ms when is_integer(ms) -> ms
        _other -> nil
      end

    if is_integer(at_ms),
      do: call({:wake, session_id, at_ms, opts[:tag]}),
      else: {:error, :invalid_time}
  end

  # A scheduler that is down or busy is an error tuple for the caller, not an exit.
  defp call(request) do
    GenServer.call(__MODULE__, request)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init(_opts) do
    state = %{
      store: Store.default(),
      schedules: %{},
      loaded: false,
      timer: nil,
      # The submits that are out: task ref => {schedule id, instant, session id, task pid}.
      in_flight: %{}
    }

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
        s["session_id"] == session_id and s["state"] not in ["done", "failed"]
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

  def handle_call({:wake, session_id, at_ms, tag}, _from, state) do
    case existing_wake(state, session_id, tag) do
      %{} = existing ->
        {:reply, {:ok, view(existing)}, state}

      nil ->
        schedule = new_wake_schedule(session_id, at_ms, tag)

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
    do: change(state, id, ["active"], &%{&1 | "state" => "paused"})

  def handle_call({:resume, id}, _from, state) do
    change(state, id, ["paused", "failed"], fn schedule ->
      schedule
      |> Map.merge(%{"state" => "active", "next_at" => future(schedule, now())})
      |> Map.put("failures", 0)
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

  def handle_info({:timeout, timer, :due}, %{timer: timer} = state) do
    now = now()

    due =
      for {_id, %{"state" => "active", "next_at" => at} = s} <- state.schedules,
          at <= now,
          do: s

    {state, _busy, failed?} =
      due
      |> Enum.sort_by(& &1["next_at"])
      |> Enum.reduce({%{state | timer: nil}, busy(state), false}, fn schedule, acc ->
        {state, busy, failed?} = acc
        session_id = schedule["session_id"]

        # Behind a submit of its session: it fires when that one has answered.
        if MapSet.member?(busy, session_id) do
          acc
        else
          case claim(state, schedule, now) do
            {:ok, state} -> {state, MapSet.put(busy, session_id), failed?}
            {:error, state} -> {state, busy, true}
          end
        end
      end)

    {:noreply, state |> dispatch() |> arm(if(failed?, do: @retry_ms, else: 0))}
  end

  def handle_info({ref, result}, %{in_flight: in_flight} = state)
      when is_map_key(in_flight, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, answered(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{in_flight: in_flight} = state)
      when is_map_key(in_flight, ref),
      do: {:noreply, answered(state, ref, {:error, :session_unavailable})}

  def handle_info(_stale, state), do: {:noreply, state}

  # ------------------------------------------------------------------

  defp load(state) do
    case state.store.all(@collection) do
      {:ok, records} ->
        schedules = Map.new(records, &{&1["id"], &1})
        %{state | loaded: true, schedules: schedules} |> dispatch() |> arm()

      {:error, reason} ->
        Logger.warning("agent scheduler: store unavailable: #{inspect(reason)}")
        Process.send_after(self(), :load, @retry_ms)
        state
    end
  end

  # The claim is durable before the prompt goes out.
  defp claim(state, %{"next_at" => at} = schedule, now) do
    {instant, missed, next, status} =
      case schedule do
        %{"every_ms" => every} when is_integer(every) ->
          missed = div(now - at, every)
          instant = at + missed * every
          {instant, missed, instant + every, "active"}

        # A retried one-shot keeps its first instant, and so its input key.
        _once ->
          {schedule["retry_of"] || at, 0, nil, "firing"}
      end

    occurrence = %{"instant" => instant, "fired_at" => now, "missed" => missed}
    earlier = Enum.reject(schedule["occurrences"], &(&1["instant"] == instant))

    claimed = %{
      schedule
      | "next_at" => next,
        "state" => status,
        "occurrences" => Enum.take([occurrence | earlier], @history)
    }

    case save(state, claimed) do
      {:ok, state} ->
        {:ok, state}

      {:error, reason} ->
        Logger.warning("agent scheduler: cannot claim #{schedule["id"]}: #{inspect(reason)}")
        {:error, state}
    end
  end

  # An occurrence without a result has still to be submitted.
  defp unsent?(%{"occurrences" => [latest | _]}), do: not is_map_key(latest, "result")
  defp unsent?(_schedule), do: false

  # The sessions with a submit out or waiting.
  defp busy(state) do
    out = for {_ref, {_id, _instant, session_id, _pid}} <- state.in_flight, do: session_id
    waiting = for {_id, s} <- state.schedules, unsent?(s), do: s["session_id"]
    MapSet.new(out ++ waiting)
  end

  # Start the waiting submits, one per session at a time.
  defp dispatch(state) do
    out = MapSet.new(state.in_flight, fn {_ref, {_id, _instant, session_id, _}} -> session_id end)

    {state, _out} =
      state.schedules
      |> Map.values()
      |> Enum.filter(&unsent?/1)
      |> Enum.sort_by(&hd(&1["occurrences"])["instant"])
      |> Enum.reduce({state, out}, fn schedule, {state, out} ->
        %{"id" => id, "session_id" => session_id, "occurrences" => [latest | _]} = schedule

        if MapSet.member?(out, session_id) do
          {state, out}
        else
          task =
            Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
              submit(schedule)
            end)

          entry = {id, latest["instant"], session_id, task.pid}
          {put_in(state.in_flight[task.ref], entry), MapSet.put(out, session_id)}
        end
      end)

    state
  end

  # The answer is noted on the schedule as it is now; a removed one is forgotten.
  defp answered(state, ref, result) do
    {{id, instant, _session_id, _pid}, in_flight} = Map.pop(state.in_flight, ref)
    state = %{state | in_flight: in_flight}

    state =
      case state.schedules do
        %{^id => %{"occurrences" => [%{"instant" => ^instant} | _]} = schedule} ->
          state |> record_result(schedule, result) |> prune(schedule["session_id"])

        _ ->
          state
      end

    state |> dispatch() |> arm()
  end

  defp submit(%{"wake" => true} = schedule), do: wake_session(schedule)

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

  defp wake_session(%{"session_id" => session_id} = schedule) do
    %{"id" => id, "occurrences" => [%{"instant" => instant} | _]} = schedule

    pid =
      case Agent.whereis(session_id) do
        nil ->
          case Agent.revive(session_id) do
            {:ok, pid} -> pid
            _other -> nil
          end

        pid ->
          pid
      end

    if pid do
      try do
        GenServer.call(pid, {:quota_wake, id, instant}, 5_000)
      catch
        :exit, _reason -> {:error, :session_unavailable}
      end
    else
      {:error, :session_unavailable}
    end
  end

  defp send_prompt(%{"session_id" => session_id, "prompt" => prompt} = schedule) do
    %{"id" => id, "occurrences" => [%{"instant" => instant} | _]} = schedule

    notice = %{
      "type" => "scheduler",
      "content" => prompt,
      "lane" => "continuation",
      "source" => "runtime",
      "key" => "#{id}@#{instant}"
    }

    case Agent.inbox_notice(session_id, notice) do
      {:ok, _input} -> :ok
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp record_result(state, %{"occurrences" => [latest | rest]} = schedule, result) do
    {text, schedule} = outcome(schedule, latest["instant"], result)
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

  defp outcome(%{"wake" => true} = schedule, _instant, :ok), do: {"woke", succeeded(schedule)}
  defp outcome(schedule, _instant, :ok), do: {"submitted", succeeded(schedule)}

  defp outcome(schedule, _instant, {:error, :input_queued}),
    do: {"skipped: input already queued", schedule}

  defp outcome(%{"every_ms" => every} = schedule, _instant, {:error, reason})
       when is_integer(every) do
    failures = Map.get(schedule, "failures", 0) + 1
    note_failure(schedule, reason, failures)
    schedule = Map.put(schedule, "failures", failures)

    schedule =
      if schedule["state"] == "active" and (reason == :not_found or failures >= @max_failures),
        do: %{schedule | "state" => "paused"},
        else: schedule

    {"failed: " <> describe(reason), schedule}
  end

  # A session that is gone will not answer a retry either.
  defp outcome(schedule, instant, {:error, reason}) do
    failures = Map.get(schedule, "failures", 0) + 1
    note_failure(schedule, reason, failures)
    schedule = Map.merge(schedule, %{"failures" => failures, "retry_of" => instant})

    schedule =
      if reason == :not_found or failures >= @max_failures,
        do: %{schedule | "state" => "failed", "next_at" => nil},
        else: %{schedule | "state" => "active", "next_at" => now() + retry_delay(failures)}

    {"failed: " <> describe(reason), schedule}
  end

  defp succeeded(%{"every_ms" => every} = schedule) when is_integer(every),
    do: Map.put(schedule, "failures", 0)

  defp succeeded(schedule), do: %{schedule | "state" => "done", "next_at" => nil}

  defp describe(:not_found), do: "not_found"
  defp describe(reason), do: inspect(reason)

  defp note_failure(schedule, reason, failures) do
    detail = "#{schedule["id"]} failed (#{failures} in a row): #{inspect(reason)}"
    Telemetry.record_later("agent.schedule", "failed", detail, "agent/" <> schedule["session_id"])
  end

  defp retry_delay(failures) do
    {first, longest} =
      Application.get_env(:cosmo_host, :agent_schedule_retry_ms, @submit_retry_ms)

    min(first * Integer.pow(4, failures - 1), longest)
  end

  # Fired and failed one-shots are kept for reading, a few per session: failed
  # ones first, as they can be resumed, then the most recently fired.
  defp prune(state, session_id) do
    state.schedules
    |> Map.values()
    |> Enum.filter(&(&1["session_id"] == session_id and &1["state"] in ["done", "failed"]))
    |> Enum.sort_by(&{&1["state"] == "failed", last_fired(&1)}, :desc)
    |> Enum.drop(@max_done)
    |> Enum.reduce(state, fn schedule, acc ->
      case drop(acc, schedule["id"]) do
        {:ok, acc} -> acc
        {:error, _} -> acc
      end
    end)
  end

  defp last_fired(%{"occurrences" => [%{"fired_at" => at} | _]}), do: at
  defp last_fired(%{"created_at" => at}), do: at

  defp change(state, id, from, fun) do
    case state.schedules do
      %{^id => %{"state" => current} = schedule} ->
        if current in from do
          schedule = fun.(schedule)

          case save(state, schedule) do
            {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
            {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
          end
        else
          {:reply, {:error, :invalid_state}, state}
        end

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

    busy = busy(state)

    instants =
      for {_id, %{"state" => "active", "next_at" => at} = s} <- state.schedules,
          not MapSet.member?(busy, s["session_id"]),
          do: at

    case instants do
      [] ->
        %{state | timer: nil}

      _ ->
        delay = (Enum.min(instants) - now()) |> max(at_least) |> min(@max_sleep_ms)
        %{state | timer: :erlang.start_timer(delay, self(), :due)}
    end
  end

  defp existing_wake(state, session_id, tag) do
    Enum.find_value(state.schedules, fn
      {_id,
       %{
         "session_id" => ^session_id,
         "wake" => true,
         "tag" => ^tag,
         "state" => state
       } = schedule}
      when state in ["active", "firing"] ->
        schedule

      _other ->
        nil
    end)
  end

  defp new_wake_schedule(session_id, at_ms, tag) do
    %{
      "id" => "sch-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)),
      "session_id" => session_id,
      "every_ms" => nil,
      "next_at" => at_ms,
      "prompt" => nil,
      "wake" => true,
      "tag" => tag,
      "state" => "active",
      "occurrences" => [],
      "created_at" => now()
    }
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

  # The first instant of the heartbeat's grid after `now`; a one-shot keeps its
  # time, and a failed one has none left.
  defp future(%{"every_ms" => every, "next_at" => at}, now)
       when is_integer(every) and at <= now,
       do: at + (div(now - at, every) + 1) * every

  defp future(%{"next_at" => nil}, now), do: now
  defp future(%{"next_at" => at}, _now), do: at

  defp view(schedule) do
    kind =
      cond do
        schedule["wake"] == true -> "wake"
        schedule["every_ms"] -> "every"
        true -> "once"
      end

    %{
      "id" => schedule["id"],
      "session_id" => schedule["session_id"],
      "kind" => kind,
      "every_seconds" => schedule["every_ms"] && div(schedule["every_ms"], 1000),
      "next_at" => iso(schedule["next_at"]),
      "prompt" => schedule["prompt"],
      "wake" => schedule["wake"] == true,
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
