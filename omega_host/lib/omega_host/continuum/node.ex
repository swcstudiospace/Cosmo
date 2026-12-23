defmodule OmegaHost.Continuum.Node do
  @moduledoc """
  One OTP process per continuum node (ADR-001 §1: the BEAM's process
  model is the native shape of the continuum). The process owns its
  node's phase machine and nothing else — persistence is the driver's
  discipline (SPEC §6), and the ledger snapshot is the restore truth:
  a node started (or restarted by its supervisor) adopts the ledger's
  current snapshot whenever it is newer than the state it was started
  with (SPEC §6: restore = load snapshot into a fresh actor).

  Nodes are started on demand under
  `OmegaHost.Continuum.NodeSupervisor` (a DynamicSupervisor) and
  registered by node id in `OmegaHost.Continuum.Registry`. One writer
  per node (SPEC §4.5): the owning host drives a node through the
  `OmegaHost.Continuum.Driver`, which serialises through this process.
  """

  use GenServer

  alias OmegaHost.Continuum.{Ledger, Machine}

  # ------------------------------------------------------------------
  # Lifecycle

  def child_spec(arg) do
    %{
      id: {__MODULE__, node_id_of(arg)},
      start: {__MODULE__, :start_link, [arg]},
      restart: :permanent
    }
  end

  def start_link(arg) do
    GenServer.start_link(__MODULE__, arg, name: via(node_id_of(arg)))
  end

  def via(node_id), do: {:via, Registry, {OmegaHost.Continuum.Registry, node_id}}

  def whereis(node_id) do
    case Registry.lookup(OmegaHost.Continuum.Registry, node_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp node_id_of({:fresh, node_id, _title, _owner}), do: node_id
  defp node_id_of({:restore, node_id, _snapshot}), do: node_id

  @doc """
  Ensure a process exists for the node: the running process if there
  is one, else a fresh one restored from the ledger snapshot when the
  ledger has one.
  """
  def ensure_node(node_id, title \\ nil, owner \\ nil) do
    case whereis(node_id) do
      pid when is_pid(pid) ->
        {:ok, pid}

      nil ->
        arg =
          case Ledger.fetch_snapshot(node_id) do
            {:ok, snapshot} -> {:restore, node_id, snapshot}
            _ -> {:fresh, node_id, title || node_id, owner || ""}
          end

        case DynamicSupervisor.start_child(OmegaHost.Continuum.NodeSupervisor, {__MODULE__, arg}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, _} = error -> error
        end
    end
  end

  # ------------------------------------------------------------------
  # Client API

  @doc """
  Send an event to the node's machine. `{:ok, record}` when the
  transition was taken, `{:refused, state}` when the machine refused
  it (nothing changed).
  """
  def send_event(node_id, event), do: GenServer.call(via(node_id), {:send_event, event})

  @doc "The node's full machine (state + context incl. history)."
  def machine(node_id), do: GenServer.call(via(node_id), :machine)

  @doc "The node's persisted-snapshot map (the ledger's snapshot shape)."
  def persisted_snapshot(node_id), do: GenServer.call(via(node_id), :persisted_snapshot)

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init({:fresh, node_id, title, owner}) do
    {:ok, adopt_newer_snapshot(Machine.new(node_id, title, owner), node_id)}
  end

  def init({:restore, _node_id, snapshot}) do
    machine = Machine.from_persisted_snapshot(snapshot)
    {:ok, adopt_newer_snapshot(machine, machine["context"]["nodeId"])}
  end

  # A (re)started process reuses its start argument, which may predate
  # transitions mirrored since; the ledger snapshot is the truth, so
  # adopt it whenever its history is longer.
  defp adopt_newer_snapshot(machine, node_id) do
    case Ledger.fetch_snapshot(node_id) do
      {:ok, snapshot} ->
        current = Machine.from_persisted_snapshot(snapshot)

        if length(Machine.history(current)) > length(Machine.history(machine)) do
          current
        else
          machine
        end

      _ ->
        machine
    end
  end

  @impl true
  def handle_call({:send_event, event}, _from, machine) do
    case Machine.send(machine, event) do
      {:ok, machine, record} -> {:reply, {:ok, record}, machine}
      :refused -> {:reply, {:refused, Machine.state(machine)}, machine}
    end
  end

  def handle_call(:machine, _from, machine), do: {:reply, machine, machine}

  def handle_call(:persisted_snapshot, _from, machine) do
    {:reply, Machine.persisted_snapshot(machine), machine}
  end
end
