# Origin: wanda
defmodule CosmoHost.Agent.Guests.Client do
  @moduledoc """
  The host's end of one executor (`cosmo-executor`, protocol version 1) in a session's guest. It
  starts the program that carries the executor's input and output, with an empty environment but
  what it is given, and a token made for that start, sent as the first frame.

  Any process may make requests. A request whose caller dies is killed in the guest. When the
  executor dies this process stops, every waiting caller is told, and the next call of the session
  attaches again. An executor that no longer reads, or no longer answers, stops it too, as
  `:unresponsive`.
  """

  use GenServer

  @version 1
  @max_frame 8_388_608
  @greet_within 10_000
  @answer_within 60_000
  # How long the guest may take to accept a message, and the executor to answer a kill.
  @hand_over 30_000
  @kill_within 10_000

  @type failure :: {:error, code :: String.t(), message :: String.t()}

  @doc """
  Options: `executor` (the program), `args`, and optionally `env`, a function that gives the pairs
  of strings the program is given (a function, so that no secret is in the start arguments),
  `greet_within` and `kill_within`, the milliseconds the executor may take to greet and to answer a
  kill. The executor takes its token in the first frame (`--token-frame`).
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "How many milliseconds no request has been in flight; 0 while one is, or if it cannot say."
  @spec idle(pid()) :: non_neg_integer()
  def idle(guest) do
    GenServer.call(guest, :idle, 5_000)
  catch
    :exit, _reason -> 0
  end

  @doc "Makes one request and gives its result."
  @spec request(pid(), String.t(), map(), keyword()) :: {:ok, map()} | failure()
  def request(guest, op, fields, opts \\ []) do
    {result, nil} = stream(guest, op, fields, nil, fn _name, _data, nil -> nil end, opts)
    result
  end

  @doc """
  Makes one request and folds its output, as it arrives, into `acc` with `fun`. `timeout` is how
  long to wait for the answer before giving up and killing the request. `hand_over` is how long the
  guest may take to accept a message before it is stopped.
  """
  @spec stream(
          pid(),
          String.t(),
          map(),
          acc,
          (String.t(), binary(), acc -> acc),
          keyword()
        ) :: {{:ok, map()} | failure(), acc}
        when acc: term()
  def stream(guest, op, fields, acc, fun, opts \\ []) do
    monitor = Process.monitor(guest)
    within = Keyword.get(opts, :hand_over, @hand_over)

    try do
      case tell(guest, {:request, op, fields}, within) do
        {:ok, id} ->
          deadline = now() + Keyword.get(opts, :timeout, @answer_within)

          await(
            %{pid: guest, id: id, monitor: monitor, deadline: deadline, hand_over: within},
            acc,
            fun
          )

        refused ->
          {refused, acc}
      end
    catch
      :exit, _reason -> {unavailable(), acc}
    after
      Process.demonitor(monitor, [:flush])
    end
  end

  # A guest that does not take a message in time is stuck writing to an executor that no longer
  # reads. Ending it closes that executor's input, and drops what was not yet handed over, so a
  # request that is given up here does not run later.
  defp tell(pid, message, within) do
    GenServer.call(pid, message, within)
  catch
    :exit, {:timeout, _call} = reason ->
      Process.exit(pid, :unresponsive)
      exit(reason)
  end

  defp await(%{pid: pid, id: id, monitor: monitor} = wait, acc, fun) do
    receive do
      {:cosmo_guest, ^pid, ^id, {:output, name, data}} ->
        await(wait, fun.(name, data, acc), fun)

      {:cosmo_guest, ^pid, ^id, {:final, result}} ->
        {result, acc}

      {:DOWN, ^monitor, :process, _pid, _reason} ->
        {unavailable(), acc}
    after
      max(wait.deadline - now(), 0) ->
        # Once the guest has let the request go, it sends nothing more for it.
        :ok = tell(pid, {:abandon, id}, wait.hand_over)
        flush(pid, id)
        {{:error, "timeout", "the guest did not answer"}, acc}
    end
  end

  defp flush(pid, id) do
    receive do
      {:cosmo_guest, ^pid, ^id, _late} -> flush(pid, id)
    after
      0 -> :ok
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp unavailable, do: {:error, "unavailable", "the guest is not available"}

  @impl true
  def init(opts) do
    executor = Keyword.fetch!(opts, :executor)

    args = Keyword.fetch!(opts, :args)
    env = Keyword.get(opts, :env, fn -> [] end)
    token = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
    unset = for {name, _value} <- System.get_env(), do: {to_charlist(name), false}

    given =
      for {name, value} <- env.(),
          do: {to_charlist(name), to_charlist(value)}

    # Standard error is not part of the port: what the executor logs goes to the host's own.
    options = [
      :binary,
      :exit_status,
      :use_stdio,
      packet: 4,
      args: args,
      env: unset ++ given
    ]

    with {:ok, port} <- open(executor, options),
         :ok <- greet(port, token, Keyword.get(opts, :greet_within, @greet_within)) do
      # `started` holds the job of each caller of `job_start` that may still be on its way, and
      # `probe` the kill whose answer shows that the executor still listens, with the newest one
      # sent since that is still to be answered.
      state = %{port: port, next: 1, pending: %{}, started: %{}, probe: nil, used: now()}
      {:ok, Map.put(state, :kill_within, Keyword.get(opts, :kill_within, @kill_within))}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  defp open(executor, options) do
    {:ok, Port.open({:spawn_executable, executor}, options)}
  rescue
    error in ErlangError -> {:error, {:executor, error.original}}
  end

  defp greet(port, token, within) do
    hello = JSON.encode!(%{type: "hello", v: @version, token: token})
    Enum.each([token, hello], &(true = Port.command(port, &1)))

    receive do
      {^port, {:data, frame}} ->
        case JSON.decode(frame) do
          {:ok, %{"type" => "hello", "v" => @version}} -> :ok
          _other -> {:error, :refused}
        end

      {^port, {:exit_status, code}} ->
        {:error, {:executor_exit, code}}
    after
      within -> {:error, :greeting_timeout}
    end
  end

  @impl true
  def handle_call({:request, op, fields}, {caller, _tag}, state) do
    id = "r#{state.next}"

    case frame(Map.merge(fields, %{"id" => id, "op" => op})) do
      {:ok, frame} ->
        command(state, frame)
        monitor = Process.monitor(caller)
        # Whose job a `job_start` makes, which ending it has to say.
        entry = %{
          caller: caller,
          monitor: monitor,
          seq: 0,
          op: op,
          owner: fields["owner"],
          job: fields["job"]
        }

        state = %{state | next: state.next + 1, pending: Map.put(state.pending, id, entry)}
        state = %{state | used: now()}
        {:reply, {:ok, id}, state}

      refused ->
        {:reply, refused, state}
    end
  end

  def handle_call(:idle, _from, %{pending: pending} = state) do
    idle = if pending == %{}, do: now() - state.used, else: 0
    {:reply, idle, state}
  end

  def handle_call({:abandon, id}, _from, state), do: {:reply, :ok, abandon(state, id)}

  @impl true
  def handle_info({port, {:data, frame}}, %{port: port} = state) do
    case JSON.decode(frame) do
      {:ok, %{"id" => id, "type" => "final"} = final} ->
        {:noreply, state |> heard(id) |> finish(id, final)}

      {:ok, %{"id" => id, "type" => name, "seq" => seq, "data_b64" => data}}
      when name in ["stdout", "stderr"] and is_binary(data) ->
        output(state, id, name, seq, Base.decode64(data))

      _other ->
        {:stop, :protocol, state}
    end
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state),
    do: {:stop, {:executor_exit, status}, state}

  def handle_info({:silent, id}, %{probe: {id, _timer, _later}} = state),
    do: {:stop, :unresponsive, state}

  def handle_info({:DOWN, monitor, :process, _pid, reason}, state)
      when is_map_key(state.started, monitor) do
    {{job, owner, _id}, started} = Map.pop(state.started, monitor)
    state = %{state | started: started}

    if reason == :normal,
      do: {:noreply, state},
      else: {:noreply, end_job(state, job, owner)}
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case Enum.find(state.pending, fn {_id, entry} -> entry.monitor == monitor end) do
      {id, _entry} -> {:noreply, abandon(state, id)}
      nil -> {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # The frames of one request are numbered from 1. One that is missing or cannot be read means
  # that what the guest says can no longer be trusted.
  defp output(state, id, name, seq, decoded) do
    case {state.pending[id], decoded} do
      # A request that nobody waits for any more.
      {nil, _decoded} ->
        {:noreply, state}

      {%{caller: nil}, _decoded} ->
        {:noreply, state}

      {%{seq: last} = entry, {:ok, bytes}} when seq == last + 1 ->
        send(entry.caller, {:cosmo_guest, self(), id, {:output, name, bytes}})
        {:noreply, put_in(state.pending[id].seq, seq)}

      _broken ->
        {:stop, :protocol, state}
    end
  end

  defp finish(state, id, final) do
    state = %{state | used: now()}

    case Map.pop(state.pending, id) do
      {nil, _pending} ->
        state

      # A job that was started for a caller that had gone: nobody will learn its id.
      {%{caller: nil} = entry, pending} ->
        case outcome(final) do
          {:ok, %{"job" => job}} -> end_job(%{state | pending: pending}, job, entry.owner)
          _not_started -> %{state | pending: pending}
        end

      {entry, pending} ->
        answer = outcome(final)
        send(entry.caller, {:cosmo_guest, self(), id, {:final, answer}})
        answered(%{state | pending: pending}, id, entry, answer)
    end
  end

  # A caller that has its job's id still has to hand it on. It is watched until it ends: one that
  # is killed or crashes, before or after this answer, has not, and its job is ended.
  defp answered(state, id, %{op: "job_start"} = entry, {:ok, %{"job" => job}}),
    do: %{state | started: Map.put(state.started, entry.monitor, {job, entry.owner, id})}

  defp answered(state, _id, entry, answer) do
    Process.demonitor(entry.monitor, [:flush])
    if over?(entry.op, answer), do: forget(state, entry.job, entry.owner), else: state
  end

  # Whether an answer about a job says that nothing of it is left to end.
  defp over?("job_kill", {:ok, _result}), do: true
  defp over?("job_wait", {:ok, %{"state" => "exited"}}), do: true
  defp over?(op, {:error, "not_found", _message}), do: op in ["job_kill", "job_wait"]
  defp over?(_op, _answer), do: false

  # A caller that lives long would otherwise be watched once for every job it ever started.
  defp forget(state, job, owner) do
    case Enum.find(state.started, &match?({_monitor, {^job, ^owner, _id}}, &1)) do
      {monitor, _started} ->
        Process.demonitor(monitor, [:flush])
        %{state | started: Map.delete(state.started, monitor)}

      nil ->
        state
    end
  end

  # The caller of request `id` gave up with the answer on its way: it never read the id of the job
  # that the answer named.
  defp end_unread(state, id) do
    case Enum.find(state.started, &match?({_monitor, {_job, _owner, ^id}}, &1)) do
      {monitor, {job, owner, ^id}} ->
        Process.demonitor(monitor, [:flush])
        end_job(%{state | started: Map.delete(state.started, monitor)}, job, owner)

      nil ->
        state
    end
  end

  defp outcome(%{"ok" => true, "result" => result}), do: {:ok, result}

  defp outcome(%{"error" => %{"code" => code, "message" => message}}),
    do: {:error, code, message}

  defp outcome(_final), do: {:error, "internal", "an answer that cannot be read"}

  # A job that nobody is left to end.
  defp end_job(state, job, owner) do
    id = "k#{state.next}"
    fields = %{"id" => id, "op" => "job_kill", "job" => job}
    {:ok, frame} = frame(if owner, do: Map.put(fields, "owner", owner), else: fields)
    command(state, frame)
    %{state | next: state.next + 1} |> watching(id)
  end

  # Nobody waits for the request any more: what it runs is stopped and its answer is dropped. The
  # answer to a `job_start` is waited for, since a job outlives its request.
  defp abandon(state, id) do
    case state.pending[id] do
      nil ->
        end_unread(state, id)

      %{caller: nil} ->
        state

      %{op: "job_start"} = entry ->
        Process.demonitor(entry.monitor, [:flush])
        state = put_in(state.pending[id], %{entry | caller: nil, monitor: nil})
        kill(state, id)

      entry ->
        Process.demonitor(entry.monitor, [:flush])
        kill(%{state | pending: Map.delete(state.pending, id)}, id)
    end
  end

  # The answer to the kill itself has an id that nothing waits for. The executor gives it at once,
  # however busy it is, so one that does not is wedged.
  defp kill(state, target) do
    id = "k#{state.next}"
    {:ok, frame} = frame(%{"id" => id, "op" => "kill", "target" => target})
    command(state, frame)
    state = %{state | next: state.next + 1}
    watching(state, id)
  end

  # The answer to a kill that nothing waits for shows that the executor still listens.
  defp watching(state, id) do
    case state.probe do
      nil -> %{state | probe: probe(state, id)}
      {first, timer, _later} -> %{state | probe: {first, timer, id}}
    end
  end

  # An executor may stop listening between two kills, so one that was sent while another was
  # waited for is watched in its turn.
  defp heard(%{probe: {id, timer, later}} = state, id) do
    _ = Process.cancel_timer(timer)
    %{state | probe: later && probe(state, later)}
  end

  defp heard(%{probe: {first, timer, id}} = state, id),
    do: %{state | probe: {first, timer, nil}}

  defp heard(state, _id), do: state

  defp probe(state, id),
    do: {id, Process.send_after(self(), {:silent, id}, state.kill_within), nil}

  defp frame(message) do
    frame = JSON.encode!(message)

    if byte_size(frame) <= @max_frame,
      do: {:ok, frame},
      else: {:error, "too_large", "the request is too large"}
  rescue
    _error -> {:error, "bad_request", "the request has no JSON form"}
  end

  # A port that has closed says so with its exit status.
  defp command(state, frame) do
    Port.command(state.port, frame)
  rescue
    ArgumentError -> false
  end
end
