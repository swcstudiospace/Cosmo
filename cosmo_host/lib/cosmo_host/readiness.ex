defmodule CosmoHost.Readiness do
  @moduledoc """
  Whether the host can serve: one status word per dependency. A dependency
  disabled by configuration reports `"disabled"` and does not fail readiness.
  No check calls a model or probes an estate system, and each is bounded.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Client
  alias CosmoHost.Continuum.{Flow, Ledger}

  @timeout_ms 2_000
  @agent_processes [
    CosmoHost.Agent.Supervisor,
    CosmoHost.Agent.Registry,
    CosmoHost.Agent.TaskSupervisor,
    CosmoHost.Agent.SessionSupervisor
  ]

  @doc "`%{ready: boolean, checks: %{name => \"ok\" | \"down\" | \"disabled\"}}`."
  @spec report() :: %{ready: boolean(), checks: %{String.t() => String.t()}}
  def report do
    checks = %{
      "agent_supervisor" => check(&agent/0),
      "ledger" => check(&ledger/0),
      "nats_flow" => check(&flow/0),
      "connections" => check(&connections/0)
    }

    %{ready: Enum.all?(Map.values(checks), &(&1 != "down")), checks: checks}
  end

  @doc """
  Run `fun` in its own process for at most two seconds, giving `default` when
  it raises, exits or takes longer.
  """
  @spec bounded((-> result), result) :: result when result: var
  def bounded(fun, default) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          _ -> default
        catch
          _, _ -> default
        end
      end)

    case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> default
    end
  end

  defp check(fun), do: bounded(fun, "down")

  defp agent, do: word(Enum.all?(@agent_processes, &Process.whereis/1))

  defp ledger do
    if Ledger.enabled?(),
      do: word(match?({:ok, _}, Ledger.query("SELECT 1"))),
      else: "disabled"
  end

  defp flow do
    enabled? = :cosmo_host |> Application.get_env(Flow, []) |> Keyword.get(:enabled, true)
    if enabled?, do: word(Flow.connected?()), else: "disabled"
  end

  defp connections do
    if Connections.enabled?(),
      do: word(Enum.all?(Connections.clients(), fn {name, _} -> Client.whereis(name) end)),
      else: "disabled"
  end

  defp word(true), do: "ok"
  defp word(false), do: "down"
end
