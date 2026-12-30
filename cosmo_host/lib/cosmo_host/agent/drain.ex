defmodule CosmoHost.Agent.Drain do
  @moduledoc """
  The end of the host, told to the sessions. While `:draining`, nothing new
  starts (no turn, plan, model request or tool call; inputs are still recorded)
  and the tool calls that run are waited for, at most `:agent_drain_ms` (45 s,
  under the service's stop timeout). Then `:stopped`: what the shutdown kills is
  not journalled, so it recovers as interrupted rather than failed. Child
  sessions go on until then, for the parent's call that waits for them.
  """

  alias CosmoHost.Agent.Journal.Audit

  @key {__MODULE__, :phase}
  @drain_ms 45_000
  @flush_ms 5_000
  @poll_ms 100

  @spec phase() :: :running | :draining | :stopped
  def phase, do: :persistent_term.get(@key, :running)

  @doc "Back to `:running`, for a new start."
  @spec reset() :: :ok
  def reset do
    :persistent_term.erase(@key)
    :ok
  end

  @doc "Drain, then stop; returns when the journals are copied or their time is up."
  @spec run() :: :ok
  def run do
    :persistent_term.put(@key, :draining)
    limit = Application.get_env(:cosmo_host, :agent_drain_ms, @drain_ms)
    wait(System.monotonic_time(:millisecond) + limit)
    :persistent_term.put(@key, :stopped)
    flush()
  end

  defp wait(deadline) do
    if Enum.any?(sessions(), &busy?/1) and System.monotonic_time(:millisecond) < deadline do
      receive do
      after
        @poll_ms -> wait(deadline)
      end
    end
  end

  defp sessions do
    if Process.whereis(CosmoHost.Agent.Registry),
      do: Registry.select(CosmoHost.Agent.Registry, [{{:_, :"$1", :_}, [], [:"$1"]}]),
      else: []
  end

  # One too busy to answer may be running a call; one that is gone is not.
  defp busy?(pid) do
    GenServer.call(pid, :busy_tools, 1_000)
  catch
    :exit, {:timeout, _} -> true
    :exit, _ -> false
  end

  defp flush do
    if Process.whereis(Audit) do
      task = Task.async(&flush_audit/0)
      _ = Task.yield(task, @flush_ms) || Task.shutdown(task, :brutal_kill)
    end

    :ok
  end

  # What does not get through is sent at the next start.
  defp flush_audit do
    Audit.flush()
  catch
    :exit, _ -> :ok
  end
end
