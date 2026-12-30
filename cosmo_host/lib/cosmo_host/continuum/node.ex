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

  An idle node process stops; the next use starts it again from the
  ledger. After an aborted transition (the row may or may not have
  committed) the ledger is read again before anything else is done.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Flow, Ledger, Machine}

  @idle_ms :timer.minutes(15)
  @resave_ms 5_000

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
      restart: :transient
    }
  end

  @doc """
  Start a node from `{node_id, title, owner}`, or with a fourth
  element replacing the `:snapshot` and `:transitions` ledger reads
  used to restore it, the `:save` and `:republish` repairs, or
  `:idle_ms` (test seam).
  """
  def start_link({node_id, title, owner}), do: start_link({node_id, title, owner, %{}})

  def start_link({node_id, _title, _owner, _io} = arg) do
    GenServer.start_link(__MODULE__, arg, name: via(node_id))
  end

  def via(node_id), do: {:via, Registry, {CosmoHost.Continuum.Registry, node_id}}

  def whereis(node_id) do
    case Registry.lookup(CosmoHost.Continuum.Registry, node_id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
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

  Unmirrored is not unguarded: a `LAND` here must still resolve its
  evidence ref in the ledger when the ledger is enabled (layer 2 of
  the evidence guard — this path never reaches the Driver, so the
  node applies the resolution itself).
  """
  @spec send_event(String.t(), map()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def send_event(node_id, event), do: call(node_id, {:send_event, event})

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
    do: call(node_id, {:transition, event, commit})

  @doc """
  The node's full machine (state + context incl. history), or why it is not
  known: a node whose ledger could not be restored has no state to report.
  """
  @spec read(String.t()) :: {:ok, map()} | {:error, term()}
  def read(node_id), do: call(node_id, :read)

  @doc "`read/1` for a node known to be restorable."
  def machine(node_id) do
    {:ok, machine} = read(node_id)
    machine
  end

  @doc "The node's persisted-snapshot map (the ledger's snapshot shape)."
  def persisted_snapshot(node_id), do: Machine.persisted_snapshot(machine(node_id))

  @doc """
  From inside a commit function: the snapshot write failed, so this node
  retries `save` with its then current machine until it succeeds.
  """
  def resave_snapshot_later(save, graph_id), do: send(self(), {:snapshot_failed, save, graph_id})

  @doc """
  From inside the node process: hand a committed row to `republish`,
  trying again later for as long as it cannot be queued.
  """
  def queue_republish(republish, node_id, seq, record) do
    with {:error, reason} <- republish.(node_id, seq, record) do
      Logger.error(
        "continuum node #{node_id}: republish of seq #{seq} not queued: #{inspect(reason)}"
      )

      Process.send_after(self(), {:republish, republish, node_id, seq, record}, @resave_ms)
    end

    :ok
  end

  # An idle stop can race a call: the message was not handled, so send it to a
  # fresh process.
  defp call(node_id, message, retries \\ 2) do
    GenServer.call(via(node_id), message, @call_timeout)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] and retries > 0 ->
      with {:ok, _pid} <- ensure_node(node_id), do: call(node_id, message, retries - 1)
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init({node_id, title, owner, io}) do
    defaults = %{
      snapshot: &Ledger.fetch_snapshot/1,
      transitions: &ledger_rows/1,
      save: &Ledger.upsert_snapshot/3,
      republish: &Flow.republish_later/3,
      idle_ms: @idle_ms
    }

    data = %{
      machine: Machine.new(node_id, title, owner),
      restored?: false,
      io: Map.merge(defaults, io),
      unconfirmed: nil,
      resave: nil
    }

    {:ok, data, {:continue, :restore}}
  end

  @impl true
  def handle_continue(:restore, data) do
    case restore(data) do
      {:ok, data} ->
        noreply(data)

      {:error, reason} ->
        node_id = data.machine["context"]["nodeId"]
        Logger.warning("continuum node #{node_id}: snapshot restore failed: #{inspect(reason)}")
        noreply(data)
    end
  end

  @impl true
  def handle_call({:send_event, event}, _from, data) do
    case restore(data) do
      {:ok, data} ->
        case send_event_guard(event, data.machine) do
          :ok ->
            case Machine.send(data.machine, event) do
              {:ok, machine, record} -> reply({:ok, record}, %{data | machine: machine})
              :refused -> reply({:refused, Machine.state(data.machine)}, data)
            end

          :refused ->
            reply({:refused, Machine.state(data.machine)}, data)

          {:error, reason} ->
            reply({:error, reason}, data)
        end

      {:error, reason} ->
        reply(unrestored(reason), data)
    end
  end

  def handle_call({:transition, event, commit}, _from, data) do
    case restore(data) do
      {:ok, data} -> apply_transition(data, event, commit)
      {:error, reason} -> reply(unrestored(reason), data)
    end
  end

  def handle_call(:read, _from, data) do
    case restore(data) do
      {:ok, data} -> reply({:ok, data.machine}, data)
      {:error, reason} -> reply(unrestored(reason), data)
    end
  end

  @impl true
  def handle_info(:timeout, %{unconfirmed: nil} = data), do: {:stop, :normal, data}

  # An aborted transition is only known here: stopping before the ledger has
  # been read again would lose the repair of a row that did commit.
  def handle_info(:timeout, data) do
    case restore(data) do
      {:ok, data} -> noreply(data)
      {:error, _} -> noreply(data)
    end
  end

  def handle_info({:snapshot_failed, save, graph_id}, data) do
    if data.resave == nil, do: Process.send_after(self(), :resave, @resave_ms)
    noreply(%{data | resave: {save, graph_id}})
  end

  def handle_info(:resave, %{resave: {save, graph_id}} = data) do
    with {:ok, data} <- restore(data),
         :ok <- save.(data.machine["context"]["nodeId"], graph_id, data.machine) do
      noreply(%{data | resave: nil})
    else
      _ ->
        Process.send_after(self(), :resave, @resave_ms)
        noreply(data)
    end
  end

  def handle_info({:republish, republish, node_id, seq, record}, data) do
    queue_republish(republish, node_id, seq, record)
    noreply(data)
  end

  def handle_info(_other, data), do: noreply(data)

  # The unmirrored path is not a bypass (edge-case fixes W2): the
  # host-level guards the Driver enforces must hold here too,
  # because this path never reaches the Driver.
  #
  # LAND — a LAND sent directly to the node must still carry a
  # ledger-resolvable evidence ref: layer 2 of the SPEC §4.1
  # guard, the same resolution the Driver performs. The machine's
  # own layer 1 (a non-empty ref) applies either way. With the
  # ledger disabled there is no ledger to resolve against, and
  # layer 1 is the guard — the disabled plane's posture everywhere
  # (the storefront's local mode records the same rule).
  #
  # RESUME — a budget-held node returns only via REPROPOSE (EC-2);
  # the Driver's budget precheck refuses the RESUME there, and this
  # path must refuse it identically (review F-7 on PR #423), or
  # the only-return rule is a Driver courtesy, not a mechanism.
  defp send_event_guard(%{"type" => "LAND"} = event, _machine) do
    if Ledger.enabled?() do
      case Ledger.lookup_evidence(event["evidenceRef"]) do
        {:ok, _receipt_id} -> :ok
        :unresolvable -> :refused
        {:error, reason} -> {:error, {:evidence_unreadable, reason}}
      end
    else
      :ok
    end
  end

  defp send_event_guard(%{"type" => "RESUME"}, machine) do
    if Continuum.Attempts.budget_hold?(machine), do: :refused, else: :ok
  end

  defp send_event_guard(_event, _machine), do: :ok

  defp reply(reply, data), do: {:reply, reply, data, data.io.idle_ms}
  defp noreply(data), do: {:noreply, data, data.io.idle_ms}

  defp unrestored({:snapshot_stale, _} = reason), do: {:error, reason}
  defp unrestored(reason), do: {:error, {:snapshot_unavailable, reason}}

  defp apply_transition(data, event, commit) do
    case Machine.send(data.machine, event) do
      {:ok, next, record} ->
        case commit.(next, record) do
          {:commit, reply} ->
            reply(reply, %{data | machine: next})

          {:abort, reply} ->
            unconfirmed = {length(Machine.history(next)), record}
            reply(reply, %{data | restored?: false, unconfirmed: unconfirmed})
        end

      :refused ->
        reply({:refused, Machine.state(data.machine)}, data)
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
      {:ok, confirm(%{data | machine: machine, restored?: true}, node_id)}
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

  # An aborted transition whose row turns out to be committed was neither
  # published nor snapshotted.
  defp confirm(%{unconfirmed: nil} = data, _node_id), do: data

  defp confirm(%{unconfirmed: {seq, %{"from" => from, "to" => to, "event" => event}}} = data, id) do
    case Enum.at(Machine.history(data.machine), seq - 1) do
      %{"from" => ^from, "to" => ^to, "event" => ^event} = record ->
        queue_republish(data.io.republish, id, seq, record)
        resave_snapshot_later(data.io.save, Continuum.graph_of(id))

      _ ->
        :ok
    end

    %{data | unconfirmed: nil}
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
  # the row's note (and, for LAND, the evidence ref). Machine 1.2.0
  # lease events (ACTIVATE / ADOPT / TRANSFER / REPARENT) record a
  # JSON payload in the note when the lease
  # differs from the defaults; replay merges the payload's known keys
  # back into the event so the lease, holder and parent are rebuilt
  # exactly. A plain-text note never decodes to those keys.
  # Machine 1.3.0 adds payload notes of the same shape: a GATE that
  # carries its expiry/subject, a DORMANT (always — its claim is the
  # payload) and a CHECKIN that names a monitor. Replay merges their
  # known keys back the same way, or a restored node would refuse
  # its own DORMANT row for a missing wake condition.
  @lease_payload_keys ["holder", "leaseSlaSeconds", "parent", "newParent", "oldHolder"]
  @gate_payload_keys ["question", "gateOwner", "gateExpiresAt", "gateSubject"]
  @dormancy_payload_keys ["wakeCondition", "checkinSeconds", "checkinMonitor"]

  defp row_event(%{"event" => type, "at" => at, "note" => note} = row) do
    base = %{
      "type" => type,
      "at" => at,
      "note" => note,
      "question" => note,
      "reason" => note,
      "evidenceRef" => row["evidence_ref"] || note
    }

    # Only payload events carry payload notes; a plain-text note on
    # any other event that happens to be JSON with a payload-shaped
    # key is text, not a payload (review F-19 on PR #418).
    cond do
      type in ["ACTIVATE", "ADOPT", "TRANSFER", "REPARENT", "HEARTBEAT"] ->
        case payload_note(note, @lease_payload_keys) do
          nil -> base
          payload -> merge_lease_payload(base, type, payload)
        end

      type == "GATE" ->
        case payload_note(note, @gate_payload_keys) do
          nil -> base
          payload -> Map.merge(base, Map.take(payload, @gate_payload_keys))
        end

      type in ["DORMANT", "CHECKIN"] ->
        case payload_note(note, @dormancy_payload_keys) do
          nil -> base
          payload -> Map.merge(base, Map.take(payload, @dormancy_payload_keys))
        end

      true ->
        base
    end
  end

  defp payload_note(note, keys) when is_binary(note) do
    with "{" <> _ <- note,
         {:ok, %{} = decoded} <- Jason.decode(note),
         true <- Enum.any?(keys, &Map.has_key?(decoded, &1)) do
      decoded
    else
      _ -> nil
    end
  end

  defp payload_note(_note, _keys), do: nil

  defp merge_lease_payload(event, type, payload) do
    event = Map.merge(event, Map.take(payload, @lease_payload_keys))

    event =
      if type == "TRANSFER",
        do: Map.put(event, "newHolder", payload["holder"]),
        else: event

    # A TRANSFER payload's reason is the transfer's reason, not the
    # note-as-reason default the other events read.
    if is_binary(payload["reason"]),
      do: Map.put(event, "reason", payload["reason"]),
      else: event
  end
end
