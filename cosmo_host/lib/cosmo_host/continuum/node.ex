defmodule CosmoHost.Continuum.Node do
  @moduledoc """
  One OTP process per continuum node (ADR-001 §1: the BEAM's process
  model is the native shape of the continuum). The process owns its
  node's phase machine and serialises every transition on it; what
  "mirrored" means is the driver's discipline (SPEC §6), handed in as
  the commit function of `transition/3`. The ledger snapshot is the
  restore truth: a node started (or restarted by its supervisor)
  adopts the ledger's current snapshot unless the state it holds is
  newer (SPEC §6: restore = load snapshot into a fresh actor). The
  snapshot is read after `init/1` returns, so starting a node never
  blocks its supervisor on the ledger.

  Nodes are started on demand under
  `CosmoHost.Continuum.NodeSupervisor` (a DynamicSupervisor) and
  registered by node id in `CosmoHost.Continuum.Registry`. One writer
  per node (SPEC §4.5): the owning host drives a node through the
  `CosmoHost.Continuum.Driver`, which serialises through this process.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum.{Ledger, Machine}

  # A call may queue behind one whole transition: snapshot restore
  # (60s), ledger insert (60s), flow publish (30s) and the two snapshot
  # statements (2 × 60s).
  @call_timeout 300_000

  @typedoc "Verdict of a commit function: keep or discard the next machine."
  @type verdict :: {:commit, term()} | {:abort, term()}

  # ------------------------------------------------------------------
  # Lifecycle

  def child_spec(arg) do
    %{
      id: {__MODULE__, elem(arg, 0)},
      start: {__MODULE__, :start_link, [arg]},
      restart: :permanent
    }
  end

  @doc """
  Start a node from `{node_id, title, owner}`, or with a fourth
  element replacing the `:snapshot` and `:transitions` ledger reads
  used to restore it (test seam).
  """
  def start_link({node_id, title, owner}), do: start_link({node_id, title, owner, %{}})

  def start_link({node_id, _title, _owner, _io} = arg) do
    GenServer.start_link(__MODULE__, arg, name: via(node_id))
  end

  def via(node_id), do: {:via, Registry, {CosmoHost.Continuum.Registry, node_id}}

  def whereis(node_id) do
    case Registry.lookup(CosmoHost.Continuum.Registry, node_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc """
  Ensure a process exists for the node: the running process if there
  is one, else a new one that restores itself from the ledger snapshot
  when the ledger has one.
  """
  @spec ensure_node(String.t(), String.t() | nil, String.t() | nil) ::
          {:ok, pid()} | {:error, term()}
  def ensure_node(node_id, title \\ nil, owner \\ nil) do
    case whereis(node_id) do
      pid when is_pid(pid) ->
        {:ok, pid}

      nil ->
        arg = {node_id, title || node_id, owner || ""}

        case DynamicSupervisor.start_child(CosmoHost.Continuum.NodeSupervisor, {__MODULE__, arg}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, _} = error -> error
        end
    end
  end

  # ------------------------------------------------------------------
  # Client API

  @doc """
  Send an event to the node's machine without mirroring it.
  `{:ok, record}` when the transition was taken, `{:refused, state}`
  when the machine refused it (nothing changed).
  """
  @spec send_event(String.t(), map()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def send_event(node_id, event),
    do: GenServer.call(via(node_id), {:send_event, event}, @call_timeout)

  @doc """
  Take one transition atomically inside the node process. The next
  machine is computed purely and passed with its record to `commit`,
  which runs in the node process (it must not call this node). The
  next machine is adopted only on `{:commit, reply}`; either way
  `reply` is returned. A refusal returns `{:refused, state}` without
  calling `commit`. When the ledger snapshot could not be restored the
  state is unknown and nothing is attempted:
  `{:error, {:snapshot_unavailable, reason}}`.
  """
  @spec transition(String.t(), map(), (map(), map() -> verdict())) :: term()
  def transition(node_id, event, commit) when is_function(commit, 2),
    do: GenServer.call(via(node_id), {:transition, event, commit}, @call_timeout)

  @doc """
  The node's full machine (state + context incl. history), or why it is not
  known: a node whose ledger could not be restored has no state to report.
  """
  @spec read(String.t()) :: {:ok, map()} | {:error, term()}
  def read(node_id), do: GenServer.call(via(node_id), :read, @call_timeout)

  @doc "`read/1` for a node known to be restorable."
  def machine(node_id) do
    {:ok, machine} = read(node_id)
    machine
  end

  @doc "The node's persisted-snapshot map (the ledger's snapshot shape)."
  def persisted_snapshot(node_id), do: Machine.persisted_snapshot(machine(node_id))

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init({node_id, title, owner, io}) do
    io = Map.merge(%{snapshot: &Ledger.fetch_snapshot/1, transitions: &ledger_rows/1}, io)
    data = %{machine: Machine.new(node_id, title, owner), restored?: false, io: io}
    {:ok, data, {:continue, :restore}}
  end

  @impl true
  def handle_continue(:restore, data) do
    case restore(data) do
      {:ok, data} ->
        {:noreply, data}

      {:error, reason} ->
        node_id = data.machine["context"]["nodeId"]
        Logger.warning("continuum node #{node_id}: snapshot restore failed: #{inspect(reason)}")
        {:noreply, data}
    end
  end

  @impl true
  def handle_call({:send_event, event}, _from, data) do
    case restore(data) do
      {:ok, data} ->
        case Machine.send(data.machine, event) do
          {:ok, machine, record} -> {:reply, {:ok, record}, %{data | machine: machine}}
          :refused -> {:reply, {:refused, Machine.state(data.machine)}, data}
        end

      {:error, reason} ->
        {:reply, unrestored(reason), data}
    end
  end

  def handle_call({:transition, event, commit}, _from, data) do
    case restore(data) do
      {:ok, data} -> apply_transition(data, event, commit)
      {:error, reason} -> {:reply, unrestored(reason), data}
    end
  end

  def handle_call(:read, _from, data) do
    case restore(data) do
      {:ok, data} -> {:reply, {:ok, data.machine}, data}
      {:error, reason} -> {:reply, unrestored(reason), data}
    end
  end

  defp unrestored({:snapshot_stale, _} = reason), do: {:error, reason}
  defp unrestored(reason), do: {:error, {:snapshot_unavailable, reason}}

  defp apply_transition(data, event, commit) do
    case Machine.send(data.machine, event) do
      {:ok, next, record} ->
        case commit.(next, record) do
          {:commit, reply} -> {:reply, reply, %{data | machine: next}}
          {:abort, reply} -> {:reply, reply, data}
        end

      :refused ->
        {:reply, {:refused, Machine.state(data.machine)}, data}
    end
  end

  # A (re)started process begins from its start argument, which may
  # predate transitions mirrored since; the ledger snapshot is the
  # truth unless the history held in memory is longer. The snapshot is
  # only a cache: a failed write leaves it behind the transition rows,
  # which are replayed on top so their seqs are never assigned again.
  defp restore(%{restored?: true} = data), do: {:ok, data}

  defp restore(data) do
    node_id = data.machine["context"]["nodeId"]

    with {:ok, base} <- snapshot_machine(data, node_id),
         {:ok, rows} <- data.io.transitions.(node_id),
         {:ok, machine} <- replay(base, rows) do
      {:ok, %{data | machine: machine, restored?: true}}
    else
      :stale -> {:error, {:snapshot_stale, node_id}}
      {:error, _} = error -> error
    end
  rescue
    # A corrupt record or an unreadable ledger makes the state unknown; it
    # never crashes the node into a restart loop.
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp snapshot_machine(data, node_id) do
    case data.io.snapshot.(node_id) do
      {:ok, %{"value" => _, "context" => %{"nodeId" => id, "history" => history}} = snapshot}
      when is_binary(id) and is_list(history) ->
        cond do
          not Enum.all?(history, &match?(%{"from" => _, "to" => _, "event" => _}, &1)) ->
            {:error, :malformed_snapshot}

          length(history) >= length(Machine.history(data.machine)) ->
            {:ok, Machine.from_persisted_snapshot(snapshot)}

          true ->
            {:ok, data.machine}
        end

      {:ok, _malformed} ->
        {:error, :malformed_snapshot}

      :none ->
        {:ok, data.machine}

      {:error, _} = error ->
        error
    end
  end

  # A disabled ledger holds no rows.
  defp ledger_rows(node_id) do
    if Ledger.enabled?(), do: Ledger.transitions(node_id), else: {:ok, []}
  end

  # Apply the rows the machine has not seen. `:stale` when the rows are not
  # seqs 1..n exactly, disagree with the history they cover, or do not continue
  # it (a row the machine would not take).
  defp replay(machine, rows) do
    history = Machine.history(machine)

    if Enum.map(rows, & &1["seq"]) == Enum.to_list(1..length(rows)//1) do
      {seen, unseen} = Enum.split(rows, length(history))
      if agree?(history, seen), do: replay_unseen(machine, unseen), else: :stale
    else
      :stale
    end
  end

  defp agree?(history, rows) do
    records = history |> Enum.with_index(1) |> Map.new(fn {record, seq} -> {seq, record} end)

    Enum.all?(rows, fn row ->
      case records[row["seq"]] do
        %{"from" => from, "to" => to, "event" => event} ->
          from == row["from"] and to == row["to"] and event == row["event"]

        nil ->
          false
      end
    end)
  end

  defp replay_unseen(machine, rows) do
    Enum.reduce_while(rows, {:ok, machine}, fn row, {:ok, machine} ->
      %{"seq" => seq, "from" => from, "to" => to} = row

      with true <- seq == length(Machine.history(machine)) + 1,
           ^from <- Machine.state(machine),
           {:ok, next, %{"to" => ^to}} <- Machine.send(machine, row_event(row)) do
        {:cont, {:ok, next}}
      else
        _ -> {:halt, :stale}
      end
    end)
  end

  # The event that produced a row: the machine records its payload as
  # the row's note (and, for LAND, the evidence ref).
  defp row_event(%{"event" => type, "at" => at, "note" => note} = row) do
    %{
      "type" => type,
      "at" => at,
      "note" => note,
      "question" => note,
      "reason" => note,
      "evidenceRef" => row["evidence_ref"] || note
    }
  end
end
