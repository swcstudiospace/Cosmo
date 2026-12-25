defmodule CosmoHost.Continuum.NodeTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Machine, Node}

  # The ledger/flow/reconciler are disabled in the test env (config/test.exs):
  # these tests prove the OTP process layer — one process per node,
  # supervision, restore — not the plane bindings (proven live instead).

  defp unique_id(tag), do: "test-nodes/#{tag}-#{System.unique_integer([:positive])}"

  test "ensure_node starts one process per node; a second ensure returns the same pid" do
    id = unique_id("ensure")
    assert {:ok, pid} = Node.ensure_node(id, "Ensure test", "w3-tests")
    assert {:ok, ^pid} = Node.ensure_node(id)
    assert Node.whereis(id) == pid
  end

  test "events move the node's machine; refusals change nothing" do
    id = unique_id("events")
    {:ok, _pid} = Node.ensure_node(id, "Events test", "w3-tests")

    assert {:ok, record} =
             Node.send_event(id, %{"type" => "ACTIVATE", "at" => "2026-12-23T00:00:00.000Z"})

    assert record["to"] == "active"

    assert {:refused, "active"} = Node.send_event(id, %{"type" => "ACTIVATE"})
    assert {:refused, "active"} = Node.send_event(id, %{"type" => "LAND", "evidenceRef" => ""})

    machine = Node.machine(id)
    assert Machine.state(machine) == "active"
    assert length(Machine.history(machine)) == 1
  end

  test "the supervisor raises a killed node process under the same registration" do
    id = unique_id("supervision")
    {:ok, pid} = Node.ensure_node(id, "Supervision test", "w3-tests")
    {:ok, _} = Node.send_event(id, %{"type" => "ACTIVATE", "at" => "2026-12-23T00:00:00.000Z"})

    Process.exit(pid, :kill)

    new_pid =
      Enum.reduce_while(1..50, nil, fn _, _ ->
        case Node.whereis(id) do
          nil ->
            Process.sleep(100)
            {:cont, nil}

          ^pid ->
            Process.sleep(100)
            {:cont, nil}

          other ->
            {:halt, other}
        end
      end)

    assert is_pid(new_pid)
    assert new_pid != pid
    # The restarted process re-registers and answers. Its in-memory
    # machine restarts from its start argument; the ledger snapshot is
    # the restore truth in the live host (disabled in this env, so the
    # fresh start state is what proves the supervision leg here).
    assert Node.machine(id)["context"]["nodeId"] == id
  end

  test "an idle node stops and is not restarted" do
    id = unique_id("idle")
    pid = start_supervised!({Node, {id, id, "", %{idle_ms: 10}}})
    ref = Process.monitor(pid)

    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
    assert Node.whereis(id) == nil
  end

  test "a node restored from a persisted snapshot carries state and history" do
    id = unique_id("restore")
    {:ok, _pid} = Node.ensure_node(id, "Restore test", "w3-tests")
    {:ok, _} = Node.send_event(id, %{"type" => "ACTIVATE", "at" => "2026-12-23T00:00:00.000Z"})

    {:ok, _} =
      Node.send_event(id, %{
        "type" => "GATE",
        "question" => "q?",
        "at" => "2026-12-23T00:00:01.000Z"
      })

    snapshot = Node.persisted_snapshot(id)
    assert snapshot["value"] == "gated"
    assert length(snapshot["context"]["history"]) == 2

    restored = Machine.from_persisted_snapshot(snapshot)
    assert Machine.state(restored) == "gated"
    assert restored["context"]["gateQuestion"] == "q?"
  end
end
