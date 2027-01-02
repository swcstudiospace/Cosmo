defmodule CosmoHost.DataPlane.WriteGate do
  @moduledoc """
  GPC Data-Plane Upgrade, Wave 1 (BUILD-PLAN §3.1): evidence-path
  protection for the shared Databend write path.

  Three write classes, one rule set:

    * **evidence** — `continuum_receipts` appends (and the other
      ledger writes a LAND or a transition stands on). Synchronous
      and first-priority: `run_evidence/2` executes the write in the
      caller, immediately, whatever the queue holds. Evidence is
      never queued and never shed.
    * **checkpoint** — anchoring / consumer-checkpoint writes. They
      queue, but ahead of telemetry: the worker always takes a
      queued checkpoint before a queued telemetry write.
    * **telemetry** — telemetry span-index writes. They queue behind
      both, and are the first shed under load.

  Shed order, when the bounded queue is full: **telemetry first,
  checkpoints second, evidence never.** A new telemetry write is
  shed itself; a new checkpoint write sheds the oldest queued
  telemetry write to make room, and is shed only when no telemetry
  is queued to shed. Every shed is counted in `stats/1` and logged —
  shedding is a recorded degradation, never a silent drop.

  The gate is a pacing and ordering device, not a second ledger:
  queued writes run one at a time (serialising the non-evidence
  load on the plane), each in its own task, and a failed write is
  counted and logged, never retried blindly and never allowed to
  fail the caller that submitted it. Callers that need completion
  (the anchor worker) use `await_or_run/3`, which still honours
  queue priority — a checkpoint awaiting completion is processed
  ahead of queued telemetry.

  If the gate is not running (test envs, partial boots), every entry
  point degrades to running the write directly: protection is an
  ordering property of the live host, and its absence must never
  become a reason a write does not happen.
  """

  use GenServer

  require Logger

  @classes [:evidence, :checkpoint, :telemetry]
  @default_max_queue 128

  # ------------------------------------------------------------------
  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}
  end

  @doc "The write classes, in priority order (evidence first)."
  def classes, do: @classes

  @doc """
  Run an evidence write now, in the caller, and record its latency.
  Returns the write's own result. Never queued, never shed.
  """
  def run_evidence(fun, server \\ __MODULE__) when is_function(fun, 0) do
    running = GenServer.whereis(server)
    # Priority pause: while an evidence append is in flight, the
    # gate does not start any queued write (the mechanism the Wave 1
    # load measurement proved: with the pause, evidence p95 under
    # synthetic load was 334 ms against a 500 ms bound; without it,
    # 1,102 ms — programme record wave1 load-test/load-test2). The
    # start is a call, not a cast: the gate has recorded the
    # in-flight append before the write runs, so no queued write
    # can start concurrently with it (review F-5). The done call is
    # sent on every path — success, raise or throw — so a failed
    # evidence write can never wedge the gate in the paused state
    # (review F-1); a raise/throw is re-raised to the caller after
    # the gate is notified, preserving the write's own contract.
    if running, do: GenServer.call(running, :evidence_start)
    started = System.monotonic_time(:millisecond)

    try do
      result = fun.()
      notify_evidence_done(running, started, result)
      result
    rescue
      error ->
        notify_evidence_done(running, started, {:error, {:exception, Exception.message(error)}})
        reraise error, __STACKTRACE__
    catch
      kind, reason ->
        notify_evidence_done(running, started, {:error, {kind, reason}})
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp notify_evidence_done(nil, _started, _result), do: :ok

  defp notify_evidence_done(gate_pid, started, result) do
    latency = System.monotonic_time(:millisecond) - started
    GenServer.call(gate_pid, {:evidence_done, latency, result})
  end

  @doc """
  Queue a telemetry or checkpoint write. Returns `:ok`, or
  `{:shed, class}` when the queue is full and this class is the one
  shed under the shed order. Evidence is refused here — it must go
  through `run_evidence/2`.
  """
  def submit(class, fun, server \\ __MODULE__)
      when class in [:checkpoint, :telemetry] and is_function(fun, 0) do
    if GenServer.whereis(server) do
      GenServer.call(server, {:submit, class, fun, nil})
    else
      fun.()
      :ok
    end
  end

  @doc """
  Queue a checkpoint write and wait for its result (bounded by
  `timeout`). The write still honours queue priority — it runs
  ahead of queued telemetry — and if the gate is not running the
  write runs directly in the caller.
  """
  def await_or_run(class, fun, server \\ __MODULE__)
      when class in [:checkpoint, :telemetry] and is_function(fun, 0) do
    if GenServer.whereis(server) do
      GenServer.call(server, {:submit, class, fun, self()}, 30_000)
      |> case do
        {:queued, ref} ->
          receive do
            {:write_gate_done, ^ref, result} -> result
          after
            30_000 -> {:error, :write_gate_timeout}
          end

        {:shed, _} = shed ->
          shed
      end
    else
      fun.()
    end
  end

  @doc "Counters: per-class submitted / applied / failed / shed, plus evidence latency."
  def stats(server \\ __MODULE__) do
    if GenServer.whereis(server) do
      GenServer.call(server, :stats)
    else
      {:error, :not_running}
    end
  end

  @doc "Wait until the queue is empty and no write is in flight (tests, proofs, shutdown)."
  def drain(server \\ __MODULE__, timeout \\ 10_000) do
    if GenServer.whereis(server) do
      ref = GenServer.call(server, :drain, timeout)

      receive do
        {:write_gate_drained, ^ref} -> :ok
      after
        timeout -> {:error, :drain_timeout}
      end
    else
      :ok
    end
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(opts) do
    {:ok, state(opts), {:continue, :ensure_schema}}
  end

  @impl true
  def handle_continue(:ensure_schema, state) do
    # The gate is the Wave 1 schema's boot-time caller: assert the
    # additive DDL (CosmoHost.DataPlane.Schema) so the span index and
    # the registry/anchor extensions exist before writes queue. The
    # DDL runs in a task, off the gate's mailbox: six synchronous
    # Databend statements must not delay the gate answering submits
    # (review F-6). Fail-soft, like the other activation workers: a
    # plane fault is logged and the gate still runs — writes then
    # fail on their own terms and are counted, never silently
    # rerouted.
    Task.start(fn ->
      case CosmoHost.DataPlane.Schema.ensure_tables() do
        :ok -> :ok
        {:error, reason} -> Logger.warning("write gate: schema ensure held: #{inspect(reason)}")
      end
    end)

    {:noreply, state}
  end

  defp state(opts) do
    %{
      max_queue: Keyword.get(opts, :max_queue, @default_max_queue),
      queue: [],
      current: nil,
      evidence_in_flight: 0,
      drainers: [],
      stats: %{
        evidence: %{submitted: 0, applied: 0, failed: 0, shed: 0},
        checkpoint: %{submitted: 0, applied: 0, failed: 0, shed: 0},
        telemetry: %{submitted: 0, applied: 0, failed: 0, shed: 0},
        evidence_latency_last_ms: nil,
        evidence_latency_max_ms: 0
      }
    }
  end

  @impl true
  def handle_call({:submit, class, fun, waiter}, _from, state) do
    state = bump(state, class, :submitted)

    cond do
      length(state.queue) < state.max_queue ->
        ref = make_ref()
        entry = %{class: class, fun: fun, waiter: waiter, ref: ref}

        {:reply, if(waiter, do: {:queued, ref}, else: :ok),
         maybe_start(%{state | queue: state.queue ++ [entry]})}

      class == :telemetry ->
        {:reply, {:shed, :telemetry}, shed(state, :telemetry, "queue full; telemetry shed first")}

      class == :checkpoint ->
        case Enum.find_index(state.queue, &(&1.class == :telemetry)) do
          nil ->
            {:reply, {:shed, :checkpoint},
             shed(state, :checkpoint, "queue full; no telemetry to shed")}

          idx ->
            dropped = Enum.at(state.queue, idx)
            notify_shed_waiter(dropped)
            state = shed(state, :telemetry, "queue full; queued telemetry shed for checkpoint")
            ref = make_ref()
            entry = %{class: class, fun: fun, waiter: waiter, ref: ref}
            queue = List.delete_at(state.queue, idx) ++ [entry]

            {:reply, if(waiter, do: {:queued, ref}, else: :ok),
             maybe_start(%{state | queue: queue})}
        end
    end
  end

  def handle_call(:stats, _from, state), do: {:reply, state.stats, state}

  def handle_call(:evidence_start, _from, state) do
    {:reply, :ok, %{state | evidence_in_flight: state.evidence_in_flight + 1}}
  end

  def handle_call({:evidence_done, latency, result}, _from, state) do
    state = %{state | evidence_in_flight: max(state.evidence_in_flight - 1, 0)}
    state = bump(state, :evidence, :submitted)
    state = bump(state, :evidence, if(result_ok?(result), do: :applied, else: :failed))

    stats = %{
      state.stats
      | evidence_latency_last_ms: latency,
        evidence_latency_max_ms: max(state.stats.evidence_latency_max_ms, latency)
    }

    # The pause lifts: queued writes may start again.
    {:reply, :ok, maybe_start(%{state | stats: stats})}
  end

  def handle_call(:drain, {pid, _tag}, state) do
    ref = make_ref()

    if state.queue == [] and state.current == nil do
      send(pid, {:write_gate_drained, ref})
      {:reply, ref, state}
    else
      {:reply, ref, %{state | drainers: state.drainers ++ [{ref, pid}]}}
    end
  end

  @impl true
  def handle_info({:write_done, ref, result}, state) do
    case state.current do
      %{ref: ^ref, class: class, waiter: waiter} ->
        state = bump(state, class, if(result_ok?(result), do: :applied, else: :failed))
        if waiter, do: send(waiter, {:write_gate_done, ref, result})
        state = %{state | current: nil}
        {:noreply, state |> maybe_start() |> maybe_notify_drainers()}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, _mref, :process, _pid, _reason}, state), do: {:noreply, state}

  # ------------------------------------------------------------------

  defp result_ok?(:ok), do: true
  defp result_ok?({:ok, _}), do: true
  defp result_ok?(_), do: false

  defp notify_shed_waiter(%{waiter: nil}), do: :ok

  defp notify_shed_waiter(%{waiter: pid, ref: ref}),
    do: send(pid, {:write_gate_done, ref, {:shed, :telemetry}})

  defp bump(state, class, field) do
    stats = Map.update!(state.stats, class, fn m -> Map.update!(m, field, &(&1 + 1)) end)
    %{state | stats: stats}
  end

  defp shed(state, class, why) do
    Logger.warning("write gate shed #{class}: #{why}")
    bump(state, class, :shed)
  end

  # Priority: a queued checkpoint always goes before queued telemetry.
  # Priority pause: no queued write starts while an evidence append
  # is in flight.
  defp maybe_start(%{evidence_in_flight: n} = state) when n > 0, do: state

  defp maybe_start(%{current: nil, queue: [_ | _]} = state) do
    idx =
      Enum.find_index(state.queue, &(&1.class == :checkpoint)) ||
        0

    entry = Enum.at(state.queue, idx)
    queue = List.delete_at(state.queue, idx)
    gate = self()

    {:ok, _pid} =
      Task.start(fn ->
        result =
          try do
            entry.fun.()
          rescue
            error -> {:error, {:exception, Exception.message(error)}}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        send(gate, {:write_done, entry.ref, result})
      end)

    %{state | queue: queue, current: entry}
  end

  defp maybe_start(state), do: state

  defp maybe_notify_drainers(%{queue: [], current: nil, drainers: [_ | _]} = state) do
    Enum.each(state.drainers, fn {ref, pid} -> send(pid, {:write_gate_drained, ref}) end)
    %{state | drainers: []}
  end

  defp maybe_notify_drainers(state), do: state
end
