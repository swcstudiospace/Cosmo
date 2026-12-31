defmodule CosmoHost.Agent.ChildPool do
  @moduledoc """
  A small keep-alive pool of idle delegated child sessions.

  A child session returned here after a normal completion stays alive and idle
  under its key (its parent, role, depth, tools, hooks, budgets, provider and
  result schema). The next delegation with the same key claims it again by
  submitting its new task, so the child keeps its session id and process.

  Idle entries expire after their TTL, children of a parent whose process ends
  are closed, and explicit cleanup closes them at once. A child that is busy,
  failed, was cancelled or is no longer idle is never handed out.
  """

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Agent.ChildRegistry

  @name __MODULE__
  @default_size 2
  @default_ttl_ms 60_000

  @type key :: term()
  @type entry :: %{
          child_id: String.t(),
          parent_id: String.t() | nil,
          role: String.t() | nil,
          depth: non_neg_integer() | nil,
          turn: non_neg_integer(),
          pooled_at: integer()
        }

  @doc false
  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, %{}, name: @name)

  @doc "Start the pool lazily when the agent supervisor tree is available."
  @spec ensure_started() :: :ok
  def ensure_started do
    case Process.whereis(@name) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        start_child()
    end
  end

  defp start_child do
    spec = %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}, restart: :temporary}

    result =
      try do
        DynamicSupervisor.start_child(CosmoHost.Agent.SessionSupervisor, spec)
      rescue
        _ -> {:error, :unavailable}
      catch
        _, _ -> {:error, :unavailable}
      end

    case result do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      _other -> start_plain()
    end
  end

  defp start_plain do
    case GenServer.start(__MODULE__, %{}, name: @name) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      _other -> :ok
    end
  end

  @doc "Claim one idle child for `key`, or `:miss`."
  @spec acquire(key()) :: {:ok, entry()} | :miss
  def acquire(key) do
    ensure_started()

    try do
      GenServer.call(@name, {:acquire, key}, 5_000)
    catch
      :exit, _reason -> :miss
    end
  end

  @doc """
  Return an idle child to the pool under `key`. The entry accepts atom or
  string keys: `:child_id`, `:parent_id`, `:role`, `:depth`, `:turn`, `:size`
  and `:ttl_ms`. A child that is not alive, not idle or has queued work is
  refused.
  """
  @spec release(key(), map()) :: :ok | {:error, :not_idle | :disabled | :unavailable}
  def release(key, entry) do
    ensure_started()

    try do
      GenServer.call(@name, {:release, key, entry}, 5_000)
    catch
      :exit, _reason -> {:error, :unavailable}
    end
  end

  @doc "The idle children of `parent_id` (one map each)."
  @spec idle_children(String.t()) :: [entry()]
  def idle_children(parent_id) do
    if Process.whereis(@name) do
      try do
        GenServer.call(@name, {:idle_children, parent_id}, 5_000)
      catch
        :exit, _reason -> []
      end
    else
      []
    end
  end

  @doc "Close and forget every idle child of `parent_id`."
  @spec cleanup(String.t()) :: :ok
  def cleanup(parent_id) do
    if Process.whereis(@name) do
      try do
        GenServer.call(@name, {:cleanup, parent_id}, 5_000)
      catch
        :exit, _reason -> :ok
      end
    else
      :ok
    end
  end

  @doc "`cleanup/1` for a terminating session callback: never blocks."
  @spec cleanup_async(String.t()) :: :ok
  def cleanup_async(parent_id) do
    case Process.whereis(@name) do
      pid when is_pid(pid) -> GenServer.cast(pid, {:cleanup, parent_id})
      nil -> :ok
    end

    :ok
  end

  @doc "Stop a child session process, if it is running."
  @spec terminate_child(String.t()) :: :ok
  def terminate_child(child_id) when is_binary(child_id) do
    case Agent.whereis(child_id) do
      nil ->
        :ok

      pid ->
        try do
          DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
        catch
          _, _ -> :ok
        end

        :ok
    end
  end

  def terminate_child(_child_id), do: :ok

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init(_opts), do: {:ok, %{idle: %{}, monitors: %{}, refs: %{}}}

  @impl true
  def handle_call({:acquire, key}, _from, state) do
    entries = Map.get(state.idle, key, [])

    case take_valid(entries) do
      {:ok, entry, keep, dropped} ->
        state = put_idle(state, key, keep)
        Enum.each(dropped, &discard/1)
        {:reply, {:ok, public(entry)}, state}

      :miss ->
        state = put_idle(state, key, [])
        Enum.each(entries, &discard/1)
        {:reply, :miss, state}
    end
  end

  def handle_call({:release, key, entry}, _from, state) do
    entry = normalize(entry)

    cond do
      not valid_idle?(entry) ->
        {:reply, {:error, :not_idle}, state}

      true ->
        size = max(Map.get(entry, :size) || default_size(), 0)
        ttl = max(Map.get(entry, :ttl_ms) || default_ttl_ms(), 1)

        if size == 0 do
          {:reply, {:error, :disabled}, state}
        else
          now = now_ms()
          token = make_ref()
          timer = Process.send_after(self(), {:expire, key, entry.child_id, token}, ttl)

          stored =
            Map.merge(entry, %{
              pooled_at: now,
              expires_at: now + ttl,
              ttl_ms: ttl,
              token: token,
              timer: timer
            })

          entries = Map.get(state.idle, key, [])
          entries = Enum.reject(entries, &(&1.child_id == stored.child_id))
          entries = Enum.sort_by([stored | entries], & &1.pooled_at, :desc)
          {keep, evict} = Enum.split(entries, size)
          Enum.each(evict, &discard/1)

          state = state |> put_idle(key, keep) |> monitor_parent(entry.parent_id)
          {:reply, :ok, state}
        end
    end
  end

  def handle_call({:idle_children, parent_id}, _from, state) do
    entries =
      for {_key, entries} <- state.idle,
          entry <- entries,
          entry.parent_id == parent_id,
          do: public(entry)

    {:reply, entries, state}
  end

  def handle_call({:cleanup, parent_id}, _from, state) do
    {:reply, :ok, drop_parent(state, parent_id)}
  end

  @impl true
  def handle_cast({:cleanup, parent_id}, state), do: {:noreply, drop_parent(state, parent_id)}

  @impl true
  def handle_info({:expire, key, child_id, token}, state) do
    entries = Map.get(state.idle, key, [])

    case Enum.split_with(entries, &(&1.child_id == child_id and &1.token == token)) do
      {[entry], keep} ->
        state = put_idle(state, key, keep)
        spawn(fn -> discard(entry) end)
        {:noreply, state}

      _other ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, _monitors} ->
        {:noreply, state}

      {parent_id, monitors} ->
        state = %{state | monitors: monitors, refs: Map.delete(state.refs, parent_id)}
        {:noreply, drop_parent(state, parent_id)}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  # ------------------------------------------------------------------

  defp take_valid([]), do: :miss

  defp take_valid([entry | rest]) do
    if valid_idle?(entry) do
      cancel_timer(entry)
      {:ok, entry, rest, []}
    else
      case take_valid(rest) do
        {:ok, valid, keep, dropped} -> {:ok, valid, keep, [entry | dropped]}
        :miss -> :miss
      end
    end
  end

  defp valid_idle?(%{child_id: child_id}) do
    is_binary(child_id) and Agent.whereis(child_id) != nil and idle_status?(child_id)
  end

  defp valid_idle?(_entry), do: false

  defp idle_status?(child_id) do
    case Agent.status(child_id) do
      {:ok, %{"state" => "idle", "queued" => 0}} -> true
      _other -> false
    end
  catch
    :exit, _reason -> false
  end

  defp discard(entry) do
    cancel_timer(entry)

    if is_binary(entry[:child_id]) do
      if is_binary(entry[:parent_id]) do
        _ =
          ChildRegistry.record(
            entry.parent_id,
            entry.child_id,
            %{"status" => "closed", "pooled" => false}
          )
      end

      terminate_child(entry.child_id)
    end
  end

  defp cancel_timer(%{timer: timer}) when is_reference(timer) do
    Process.cancel_timer(timer)
    :ok
  end

  defp cancel_timer(_entry), do: :ok

  defp drop_parent(state, parent_id) when is_binary(parent_id) do
    {idle, removed} =
      Enum.reduce(state.idle, {%{}, []}, fn {key, entries}, {idle, removed} ->
        {mine, keep} = Enum.split_with(entries, &(&1.parent_id == parent_id))
        {Map.put(idle, key, keep), removed ++ mine}
      end)

    {monitors, refs} =
      case Map.pop(state.refs, parent_id) do
        {nil, refs} ->
          {state.monitors, refs}

        {ref, refs} ->
          Process.demonitor(ref, [:flush])
          {Map.delete(state.monitors, ref), refs}
      end

    Enum.each(removed, &discard/1)
    %{state | idle: idle, monitors: monitors, refs: refs}
  end

  defp drop_parent(state, _parent_id), do: state

  defp put_idle(state, key, []), do: %{state | idle: Map.delete(state.idle, key)}
  defp put_idle(state, key, entries), do: %{state | idle: Map.put(state.idle, key, entries)}

  defp monitor_parent(state, parent_id) when is_binary(parent_id) do
    case Map.has_key?(state.refs, parent_id) do
      true ->
        state

      false ->
        case Agent.whereis(parent_id) do
          nil ->
            state

          pid ->
            ref = Process.monitor(pid)

            %{
              state
              | monitors: Map.put(state.monitors, ref, parent_id),
                refs: Map.put(state.refs, parent_id, ref)
            }
        end
    end
  end

  defp monitor_parent(state, _parent_id), do: state

  defp normalize(entry) do
    %{
      child_id: get(entry, :child_id),
      parent_id: get(entry, :parent_id),
      role: get(entry, :role),
      depth: get(entry, :depth),
      turn: get(entry, :turn) || 0,
      size: get(entry, :size),
      ttl_ms: get(entry, :ttl_ms)
    }
  end

  defp public(entry) do
    Map.take(entry, [:child_id, :parent_id, :role, :depth, :turn, :pooled_at])
  end

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp default_size do
    Application.get_env(:cosmo_host, :agent_child_pool_size, @default_size)
  end

  defp default_ttl_ms do
    Application.get_env(:cosmo_host, :agent_child_pool_ttl_ms, @default_ttl_ms)
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
