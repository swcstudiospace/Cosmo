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

  test "a row the full backlog dropped is read back from the ledger", %{tmp_dir: tmp} do
    token = Path.join(tmp, "token")
    File.write!(token, "not-a-real-token\n")
    name = :"flow-#{System.unique_integer([:positive])}"

    row = fn seq, event ->
      %{"seq" => seq, "from" => "a", "to" => "b", "event" => event, "at" => "t"}
      |> Map.merge(%{"origin" => nil, "note" => "", "evidence_ref" => nil})
    end

    start_supervised!(
      {Flow,
       name: name,
       enabled: true,
       port: TestNats.start!(self()),
       token_path: token,
       max_backlog: 1,
       transitions: fn "g/n" -> {:ok, [row.(1, "ACTIVATE"), row.(2, "HOLD")]} end}
    )

    assert Flow.connected?(name)

    # Both casts are handled before the first flush.
    :ok = :sys.suspend(name)
    Flow.republish_later("g/n", 1, %{"event" => "ACTIVATE"}, name)
    Flow.republish_later("g/n", 2, %{"event" => "HOLD"}, name)
    :ok = :sys.resume(name)

    assert_receive {:nats_publish, "continuum.machine.g/n", _, _}, 4_000
    assert_receive {:nats_publish, "continuum.machine.g/n", headers, body}, 4_000
    assert headers =~ "nats-msg-id: g/n:2"

    assert Jason.decode!(body) == %{
             "node_id" => "g/n",
             "seq" => 2,
             "from" => "a",
             "to" => "b",
             "event" => "HOLD",
             "at" => "t"
           }

    assert {:ok, _} =
             GenServer.call(name, {:publish_transition, "g/n", 3, %{"event" => "RESUME"}})
  end

  test "a queued transition is published with its dedupe id", %{tmp_dir: tmp} do
    {name, _pid} = start_flow(tmp, TestNats.start!(self()))

    assert Flow.connected?(name)
    Flow.republish_later("g/n", 3, %{"event" => "HOLD"}, name)

    # Under the 5 s retry delay: a queued row is flushed at once.
    assert_receive {:nats_publish, "continuum.machine.g/n", headers, body}, 4_000
    assert headers =~ "nats-msg-id: g/n:3"
    assert %{"seq" => 3, "node_id" => "g/n", "event" => "HOLD"} = Jason.decode!(body)
  end
end
