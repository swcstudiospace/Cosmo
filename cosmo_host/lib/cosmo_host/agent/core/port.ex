# Origin: wanda
defmodule CosmoHost.Agent.Core.Port do
  @moduledoc """
  The turn kernel as an OS process (`cosmo_turn_port`), started with an empty
  environment. Each frame either way is a 4-byte big-endian length and at most
  1 MiB (`packet: 4`).

  The core does not say how many frames answer an event, so an `echo`, which it
  writes back byte for byte after them, is sent behind each one.

  The port is owned by a process of its own: a write to a core that has just
  ended makes the port exit with `:epipe`, which would otherwise take the
  session with it. That process ends with the core or with whoever opened it.
  """

  use GenServer

  @behaviour CosmoHost.Agent.Core

  @max_frame 1_048_576
  @timeout_ms 30_000
  # `cosmo_turn_port` ends with these after an error frame it cannot go on from.
  @fatal_statuses [3, 4]

  @doc "The largest payload of a frame, either way."
  @spec max_frame() :: pos_integer()
  def max_frame, do: @max_frame

  @doc "The core binary: `:agent_core_binary`, else the one built into `priv/native`."
  @spec binary() :: String.t()
  def binary do
    Application.get_env(:cosmo_host, :agent_core_binary) ||
      Application.app_dir(:cosmo_host, "priv/native/cosmo_turn_port")
  end

  @impl CosmoHost.Agent.Core
  def open(run_id), do: GenServer.start(__MODULE__, {binary(), run_id, self()})

  @impl CosmoHost.Agent.Core
  def frame(_core, payload) when byte_size(payload) > @max_frame, do: {:fatal, []}

  def frame(core, payload) do
    GenServer.call(core, {:frame, payload}, @timeout_ms + 5_000)
  catch
    :exit, _ -> {:error, :lost}
  end

  @doc "Closes the pipe. The core then reads the end of its input and exits."
  @impl CosmoHost.Agent.Core
  def close(core) do
    GenServer.stop(core)
  catch
    :exit, _ -> :ok
  end

  @doc "The OS process id of the core."
  @spec os_pid(pid()) :: non_neg_integer() | nil
  def os_pid(core), do: GenServer.call(core, :os_pid)

  @impl GenServer
  def init({binary, run_id, owner}) do
    Process.flag(:trap_exit, true)
    unset = for {name, _value} <- System.get_env(), do: {String.to_charlist(name), false}
    options = [:binary, :exit_status, :use_stdio, packet: 4, env: unset]
    port = Port.open({:spawn_executable, binary}, options)
    # The session's run id: the core refuses an echo of another run.
    probe =
      Jason.encode!(%{v: 1, seq: 0, type: "echo", run_id: run_id, body: %{probe: "host"}})

    {:ok, %{port: port, probe: probe, owner: owner, watch: Process.monitor(owner)}}
  rescue
    error in ErlangError -> {:stop, error.original}
  end

  @impl GenServer
  def handle_call({:frame, payload}, _from, state) do
    answer =
      if send_frame(state.port, payload) do
        # A core that already ended says so in the messages that are collected.
        _ = send_frame(state.port, state.probe)
        deadline = System.monotonic_time(:millisecond) + @timeout_ms
        collect(state.port, state.probe, [], deadline)
      else
        {:error, :lost}
      end

    case answer do
      {:ok, _frames} -> {:reply, answer, state}
      _ended -> {:stop, :normal, answer, state}
    end
  end

  def handle_call(:os_pid, _from, state) do
    case Port.info(state.port, :os_pid) do
      {:os_pid, pid} -> {:reply, pid, state}
      nil -> {:reply, nil, state}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, watch, :process, _pid, _reason}, %{watch: watch} = state),
    do: {:stop, :normal, state}

  # The core ended while it was not being asked anything.
  def handle_info({port, {:exit_status, _status}}, %{port: port} = state), do: lost(state)
  def handle_info({:EXIT, port, _reason}, %{port: port} = state), do: lost(state)
  def handle_info(_other, state), do: {:noreply, state}

  defp lost(state) do
    send(state.owner, {:agent_core_down, self()})
    {:stop, :normal, state}
  end

  defp send_frame(port, frame) do
    Port.command(port, frame)
  rescue
    ArgumentError -> false
  end

  # One deadline for the whole answer: a core that keeps writing gets no longer for it.
  defp collect(port, probe, frames, deadline) do
    receive do
      {^port, {:data, ^probe}} ->
        {:ok, Enum.reverse(frames)}

      {^port, {:data, frame}} when byte_size(frame) <= @max_frame ->
        collect(port, probe, [frame | frames], deadline)

      {^port, {:data, _too_large}} ->
        {:error, :lost}

      {^port, {:exit_status, status}} when status in @fatal_statuses ->
        {:fatal, Enum.reverse(frames)}

      {^port, {:exit_status, _status}} ->
        {:error, :lost}

      # A write failed: the core is gone.
      {:EXIT, ^port, reason} when reason != :normal ->
        {:error, :lost}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> {:error, :lost}
    end
  end
end
