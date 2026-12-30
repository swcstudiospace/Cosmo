defmodule CosmoHost.Cognitiveos.RuntimeServerTest do
  @moduledoc """
  L-19 readiness: the held runtime routes transitions and
  normalises to the Driver shape; the facade routes through it
  only when the seam's flag is on, and delegates to the Driver
  untouched when it is off (the default).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Cognitiveos
  alias CosmoHost.Cognitiveos.{Runtime, RuntimeServer}

  defp start_server(driver) do
    name = :"runtime_server_#{System.unique_integer([:positive])}"
    runtime = Runtime.new(driver: driver, live: false)
    {:ok, pid} = RuntimeServer.start_link(name: name, runtime: runtime)
    {name, pid}
  end

  defp ok_driver do
    fn _node_id, _event -> {:ok, %{"from" => "proposed", "to" => "active"}, 1} end
  end

  test "a driven transition replies in the Driver shape and the held state advances" do
    {server, _pid} = start_server(ok_driver())

    assert {:ok, result} =
             RuntimeServer.transition(server, "g/n1", %{"type" => "ACTIVATE"})

    assert result["to"] == "active"
    assert result["seq"] == 1
    assert result["emergence"] == nil
    # the seam threaded its state: the node's seq is now recorded
    assert RuntimeServer.runtime(server).seqs["g/n1"] == 1
  end

  test "a GATE with no open superposition attaches nothing and still replies ok" do
    {server, _pid} = start_server(ok_driver())

    assert {:ok, result} = RuntimeServer.transition(server, "g/n2", %{"type" => "GATE"})
    assert result["emergence"] == nil
    assert result["emergence_refusal"] == nil
  end

  test "driver refusals and errors pass through normalised" do
    {refusing, _} = start_server(fn _n, _e -> {:refused, "kernel_says_no"} end)

    assert {:refused, "kernel_says_no"} =
             RuntimeServer.transition(refusing, "g/n3", %{"type" => "LAND"})

    {erroring, _} = start_server(fn _n, _e -> {:error, :boom} end)
    assert {:error, :boom} = RuntimeServer.transition(erroring, "g/n4", %{"type" => "ACTIVATE"})
  end

  test "the seam flag defaults off" do
    refute Runtime.enabled?()
  end

  test "facade with the flag OFF delegates to the Driver and never touches the server" do
    {server, _pid} = start_server(ok_driver())

    # "" is refused by the Driver's own id check, before any node
    # work — the reply is the Driver's, and the held runtime saw
    # nothing.
    assert {:error, :invalid_node_id} =
             Cognitiveos.route_transition("", %{"type" => "ACTIVATE"}, runtime_server: server)

    assert RuntimeServer.runtime(server).seqs == %{}
  end

  test "facade with the flag ON routes through the held runtime" do
    {server, _pid} = start_server(ok_driver())

    Application.put_env(:cosmo_host, Runtime, enabled: true)
    on_exit(fn -> Application.delete_env(:cosmo_host, Runtime) end)

    assert {:ok, result} =
             Cognitiveos.route_transition("g/n5", %{"type" => "ACTIVATE"}, runtime_server: server)

    assert result["to"] == "active"
    assert RuntimeServer.runtime(server).seqs["g/n5"] == 1
  end
end
