defmodule CosmoHost.Agent.Provider.Slots do
  @moduledoc """
  The model requests a provider may have in flight on this node
  (`:agent_model_slots`, default 3, for each provider). The rest wait in line
  in the order they asked, but those of a caller that holds no slot go first,
  so that one which asks for many at once (planning) holds up no turn. A holder
  or a waiter that dies gives up its place.
  """

  use GenServer

  @slots 3

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_arg), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Waits in the calling process for a slot of `pool`, asked for on behalf of
  `caller`. `:cancelled` on `:agent_cancel`, `:owner_down` when `owner` (the
  caller's monitor) fires: the process must then exit, which gives up its
  place in line.
  """
  @spec acquire(module(), pid(), reference()) :: :ok | :cancelled | :owner_down | :unavailable
  def acquire(pool, caller, owner),
    do: await(:gen_server.send_request(__MODULE__, {:acquire, pool, caller}), owner)

  defp await(request, owner) do
    receive do
      :agent_cancel ->
        :cancelled

      {:DOWN, ^owner, :process, _pid, _reason} ->
        :owner_down

      message ->
        case :gen_server.check_response(message, request) do
          {:reply, :ok} -> :ok
          {:error, _} -> :unavailable
          :no_reply -> await(request, owner)
        end
    end
  end

  @doc "Give back the calling process's slot."
  @spec release() :: :ok
  def release, do: GenServer.cast(__MODULE__, {:release, self()})

  @doc "The place in line of the process's request, from 1; nil when it does not wait."
  @spec queued(pid()) :: pos_integer() | nil
  def queued(pid) do
    GenServer.call(__MODULE__, {:queued, pid})
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(nil), do: {:ok, %{holders: %{}, waiting: []}}

  @impl true
  def handle_call({:acquire, pool, caller}, {pid, _} = from, state) do
    waiter = %{ref: Process.monitor(pid), pid: pid, pool: pool, caller: caller, from: from}
    {:noreply, grant(%{state | waiting: state.waiting ++ [waiter]}, pool)}
  end

  def handle_call({:queued, pid}, _from, state) do
    at =
      with %{pool: pool} <- Enum.find(state.waiting, &(&1.pid == pid)),
           index = Enum.find_index(line(state, pool), &(&1.pid == pid)) do
        index + 1
      end

    {:reply, at, state}
  end

  @impl true
  def handle_cast({:release, pid}, state) do
    case Enum.find(state.holders, fn {_ref, holder} -> holder.pid == pid end) do
      {ref, _holder} ->
        Process.demonitor(ref, [:flush])
        {:noreply, gone(state, ref)}

      nil ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, gone(state, ref)}

  defp gone(state, ref) do
    case Map.pop(state.holders, ref) do
      {nil, _} ->
        %{state | waiting: Enum.reject(state.waiting, &(&1.ref == ref))}

      {%{pool: pool}, holders} ->
        grant(%{state | holders: holders}, pool)
    end
  end

  defp grant(state, pool) do
    held = Enum.count(state.holders, fn {_ref, holder} -> holder.pool == pool end)

    with true <- held < Application.get_env(:cosmo_host, :agent_model_slots, @slots),
         [next | _] <- line(state, pool) do
      GenServer.reply(next.from, :ok)
      holder = Map.take(next, [:pid, :pool, :caller])

      state = %{
        holders: Map.put(state.holders, next.ref, holder),
        waiting: Enum.reject(state.waiting, &(&1.ref == next.ref))
      }

      grant(state, pool)
    else
      _ -> state
    end
  end

  # The pool's waiters in the order they are served.
  defp line(state, pool) do
    holding =
      for {_ref, %{pool: ^pool, caller: caller}} <- state.holders, into: MapSet.new(), do: caller

    state.waiting
    |> Enum.filter(&(&1.pool == pool))
    |> Enum.sort_by(&MapSet.member?(holding, &1.caller))
  end
end
