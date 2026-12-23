defmodule OmegaHost.Connections.ClientTest do
  @moduledoc """
  The client supervision contract (Wave 4): a probe runs the
  transport's live read and records it; a killed client is raised by
  its supervisor under a new pid and probes again — the restart
  re-establishes the connection without host intervention.
  """

  use ExUnit.Case, async: false

  alias OmegaHost.Connections
  alias OmegaHost.Connections.Client

  defp start_client(name, transport) do
    {:ok, _sup} =
      Supervisor.start_link([{Client, {name, transport}}], strategy: :one_for_one)

    name
  end

  test "probe returns the transport result and records it as last" do
    name = start_client(:stub_ok_probe, OmegaHost.TestTransport)

    assert {:ok, %{"tool" => "stub"}} = Client.probe(name)
    assert %{result: {:ok, %{"tool" => "stub"}}, at: at} = Client.last(name)
    assert is_binary(at)
  end

  test "a failing transport's error is the probe result, recorded as-is" do
    name = start_client(:stub_fail_probe, OmegaHost.TestFailTransport)

    assert {:error, "stub failure: nothing there"} = Client.probe(name)
    assert %{result: {:error, _}} = Client.last(name)
  end

  test "kill: the supervisor raises the client under a new pid and it probes again" do
    name = start_client(:stub_kill, OmegaHost.TestTransport)
    assert {:ok, _} = Client.probe(name)

    assert {:ok, %{"old_pid" => old_pid, "new_pid" => new_pid}} = Connections.kill(name)
    assert old_pid != new_pid

    assert {:ok, %{"tool" => "stub"}} = Client.probe(name)
  end

  test "kill of an unknown client is an error" do
    assert {:error, _} = Connections.kill(:no_such_client)
  end

  test "resolve admits only the five fixed names" do
    assert {:ok, :core} = Connections.resolve("core")
    assert {:ok, :realm} = Connections.resolve("realm")
    assert :error = Connections.resolve("not-a-connection")
    assert :error = Connections.resolve(42)
    assert Connections.names() == ["core", "ultrathink", "substrate", "swarm", "realm"]
  end
end
