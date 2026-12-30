defmodule CosmoHost.Agent.SupervisorIsolationTest do
  @moduledoc """
  A crash loop stays where it is: in the agent tree it leaves the application
  and the endpoint up, and between turns it leaves the live sessions running.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal}

  @moduletag :capture_log

  test "an agent tree crash loop does not take down the application" do
    app = Process.whereis(CosmoHost.Supervisor)
    endpoint = Process.whereis(CosmoHostWeb.Endpoint)
    tree = Process.whereis(CosmoHost.AgentTree)

    crash_until_down(Process.monitor(tree), CosmoHost.Agent.Jobs, 2_000)

    # Down until the backoff has passed, and readiness says so.
    assert %{ready: false, checks: %{"agent_supervisor" => "down"}} =
             CosmoHost.Readiness.report()

    assert Process.whereis(CosmoHost.Supervisor) == app
    assert Process.whereis(CosmoHostWeb.Endpoint) == endpoint

    await_tree(CosmoHost.AgentTree, tree)
    await_tree(CosmoHost.Agent.Supervisor, nil)
    await_tree(CosmoHost.Agent.BetweenTurns, nil)
  end

  test "a crash loop between turns leaves live sessions running" do
    {:ok, id} = Agent.open_session(tools: [], journal: Journal.Memory, graph: Graph.Memory)
    session = Agent.whereis(id)

    on_exit(fn ->
      DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, session)
    end)

    agents = Process.whereis(CosmoHost.Agent.Supervisor)
    tree = Process.whereis(CosmoHost.Agent.BetweenTurns)

    crash_until_down(Process.monitor(tree), CosmoHost.Agent.Goals, 500)

    assert Agent.whereis(id) == session
    assert Process.whereis(CosmoHost.Agent.Supervisor) == agents
    await_tree(CosmoHost.Agent.BetweenTurns, tree)
  end

  defp crash_until_down(_ref, _name, 0), do: flunk("the tree never gave up")

  defp crash_until_down(ref, name, attempts) do
    if pid = Process.whereis(name), do: Process.exit(pid, :kill)

    receive do
      {:DOWN, ^ref, :process, _, _} -> :ok
    after
      5 -> crash_until_down(ref, name, attempts - 1)
    end
  end

  # A new supervisor under the name, with all of its children started.
  defp await_tree(name, old, attempts \\ 500) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        Supervisor.which_children(pid)

      _ when attempts > 0 ->
        receive do
        after
          10 -> await_tree(name, old, attempts - 1)
        end

      _ ->
        flunk("#{inspect(name)} did not come back")
    end
  end
end
