defmodule CosmoHost.Continuum.FlowTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.Flow
  alias CosmoHost.TestNats

  @moduletag :capture_log
  @moduletag :tmp_dir

  defp start_flow(tmp_dir, port) do
    token = Path.join(tmp_dir, "token")
    File.write!(token, "not-a-real-token\n")
    name = :"flow-#{System.unique_integer([:positive])}"

    pid = start_supervised!({Flow, name: name, enabled: true, port: port, token_path: token})

    {name, pid}
  end

  test "a refused connection leaves the flow running", %{tmp_dir: tmp} do
    {:ok, listen} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(listen)
    :ok = :gen_tcp.close(listen)

    {name, pid} = start_flow(tmp, port)

    refute Flow.connected?(name)
    assert GenServer.whereis(name) == pid
  end

  test "losing the connection leaves the flow running", %{tmp_dir: tmp} do
    {name, pid} = start_flow(tmp, TestNats.start!(self()))
    assert Flow.connected?(name)
    assert_receive {:nats_socket, socket}, 2_000

    ref = Process.monitor(:sys.get_state(name).conn)
    :ok = :gen_tcp.shutdown(socket, :read_write)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000

    refute Flow.connected?(name)
    assert GenServer.whereis(name) == pid
  end

  test "a subject with whitespace is an error, not a crash", %{tmp_dir: tmp} do
    {name, pid} = start_flow(tmp, TestNats.start!(self()))

    assert {:error, :invalid_subject} =
             GenServer.call(name, {:publish_event, "continuum.teachable.a b", %{}})

    assert GenServer.whereis(name) == pid
  end

  test "a node with a dropped row publishes no later seq", %{tmp_dir: tmp} do
    token = Path.join(tmp, "token")
    File.write!(token, "not-a-real-token\n")
    name = :"flow-#{System.unique_integer([:positive])}"

    start_supervised!(
      {Flow,
       name: name, enabled: true, port: TestNats.start!(self()), token_path: token, max_backlog: 0}
    )

    assert Flow.connected?(name)
    Flow.republish_later("g/n", 3, %{"event" => "HOLD"}, name)

    assert {:error, :republish_pending} =
             GenServer.call(name, {:publish_transition, "g/n", 4, %{"event" => "RESUME"}})

    assert {:ok, _} =
             GenServer.call(name, {:publish_transition, "g/other", 1, %{"event" => "HOLD"}})

    assert_receive {:nats_publish, "continuum.machine.g/other", _, _}
    refute_received {:nats_publish, "continuum.machine.g/n", _, _}
  end

  test "a queued transition is published with its dedupe id", %{tmp_dir: tmp} do
    {name, _pid} = start_flow(tmp, TestNats.start!(self()))

    Flow.republish_later("g/n", 3, %{"event" => "HOLD"}, name)

    # Long enough for one reconnect: a connect lost under load retries after 5 s.
    assert_receive {:nats_publish, "continuum.machine.g/n", headers, body}, 10_000
    assert headers =~ "nats-msg-id: g/n:3"
    assert %{"seq" => 3, "node_id" => "g/n", "event" => "HOLD"} = Jason.decode!(body)
  end
end
