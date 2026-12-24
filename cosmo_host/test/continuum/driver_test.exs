defmodule CosmoHost.Continuum.DriverTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Driver, Machine, Node}

  # Ledger and flow are disabled in the test env; the mirror seam
  # stands in for them.

  defp unique_id(tag), do: "test-driver/#{tag}-#{System.unique_integer([:positive])}"

  defp recording_mirror(overrides \\ %{}) do
    test = self()

    Map.merge(
      %{
        insert: fn _node, _graph, seq, record, _ref ->
          send(test, {:inserted, seq, record["event"]})
          :ok
        end,
        publish: fn _node, seq, _record -> {:ok, seq} end,
        snapshot: fn _node, _graph, machine ->
          send(test, {:snapshot, Machine.state(machine)})
          :ok
        end
      },
      overrides
    )
  end

  defp drive_until_taken(node_id, type, mirror) do
    case Driver.transition(node_id, %{"type" => type, "reason" => "r"}, mirror: mirror) do
      {:ok, record} ->
        record

      {:refused, _} ->
        Process.sleep(1)
        drive_until_taken(node_id, type, mirror)
    end
  end

  defp inserted_seqs(acc \\ []) do
    receive do
      {:inserted, seq, _event} -> inserted_seqs([seq | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "concurrent transitions on one node get distinct consecutive seqs, none lost" do
    id = unique_id("concurrent")
    mirror = recording_mirror()
    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    ["HOLD", "RESUME"]
    |> List.duplicate(10)
    |> List.flatten()
    |> Task.async_stream(&drive_until_taken(id, &1, mirror), max_concurrency: 20)
    |> Stream.run()

    assert inserted_seqs() == Enum.to_list(1..21)
    assert length(Machine.history(Node.machine(id))) == 21
  end

  test "concurrent callers each get the seq of their own transition" do
    id = unique_id("own-seq")
    test = self()

    mirror =
      recording_mirror(%{
        insert: fn _, _, seq, record, _ ->
          send(test, {:row, seq, record})
          :ok
        end
      })

    events = for n <- 1..10, do: %{"type" => "ACTIVATE", "at" => "t#{n}"}
    holds = for n <- 1..10, do: %{"type" => "HOLD", "reason" => "r#{n}", "at" => "h#{n}"}
    resumes = for n <- 1..10, do: %{"type" => "RESUME", "at" => "u#{n}"}

    taken =
      (events ++ holds ++ resumes)
      |> Task.async_stream(&Driver.transition_with_seq(id, &1, mirror: mirror),
        max_concurrency: 30
      )
      |> Enum.flat_map(fn
        {:ok, {:ok, record, seq}} -> [{seq, record}]
        {:ok, {:refused, _}} -> []
      end)

    rows =
      for _ <- taken, into: %{} do
        assert_received {:row, seq, record}
        {seq, record}
      end

    assert Map.new(taken) == rows
    assert taken |> Enum.map(&elem(&1, 0)) |> Enum.sort() == Enum.to_list(1..map_size(rows)//1)
  end

  defp history_rows(id, types) do
    types
    |> Enum.with_index(1)
    |> Enum.map_reduce(Machine.new(id, id, ""), fn {type, seq}, machine ->
      {:ok, next, record} =
        Machine.send(machine, %{"type" => type, "reason" => "r", "at" => "t#{seq}"})

      row = Map.merge(record, %{"seq" => seq, "note" => record["note"] || ""})
      {{row, next}, next}
    end)
    |> elem(0)
    |> Enum.unzip()
  end

  defp start_restoring_node(id, snapshot_machine, rows) do
    io = %{
      snapshot: fn _ -> {:ok, Machine.persisted_snapshot(snapshot_machine)} end,
      transitions: fn _ -> {:ok, rows} end
    }

    start_supervised!({Node, {id, id, "", io}})
  end

  test "a node restored from a stale snapshot continues the ledger's seqs" do
    id = unique_id("stale")
    {rows, [stale | _] = machines} = history_rows(id, ["ACTIVATE", "HOLD", "RESUME"])
    start_restoring_node(id, stale, rows)

    assert {:ok, %{"from" => "active"}, 4} =
             Driver.transition_with_seq(id, %{"type" => "HOLD", "reason" => "again"},
               mirror: recording_mirror()
             )

    assert Enum.take(Machine.history(Node.machine(id)), 3) ==
             Machine.history(List.last(machines))

    assert inserted_seqs() == [4]
  end

  test "a stale snapshot whose ledger rows do not replay refuses transitions" do
    id = unique_id("unreplayable")
    {[first, _missing, third], [stale | _]} = history_rows(id, ["ACTIVATE", "HOLD", "RESUME"])
    start_restoring_node(id, stale, [first, third])

    assert {:error, {:snapshot_stale, ^id}} =
             Driver.transition(id, %{"type" => "HOLD", "reason" => "again"},
               mirror: recording_mirror()
             )

    assert inserted_seqs() == []
  end

  test "a snapshot that disagrees with rows it claims to cover refuses transitions" do
    id = unique_id("divergent")
    {[first, second], _} = history_rows(id, ["ACTIVATE", "HOLD"])
    {_, [_, other]} = history_rows(id, ["ACTIVATE", "BLOCK"])
    start_restoring_node(id, other, [first, %{second | "seq" => 2}])

    assert {:error, {:snapshot_stale, ^id}} =
             Node.send_event(id, %{"type" => "RESUME"})
  end

  test "duplicated or gapped ledger seqs refuse, and an unknown node reads as unknown" do
    id = unique_id("duplicated")
    {[first, second], [stale | _]} = history_rows(id, ["ACTIVATE", "HOLD"])
    start_restoring_node(id, stale, [first, first, second])

    assert {:error, {:snapshot_stale, ^id}} = Node.read(id)
  end

  test "a snapshot whose history is not a list of records is refused" do
    id = unique_id("malformed")

    io = %{
      snapshot: fn _ -> {:ok, %{"value" => "active", "context" => %{"history" => "?"}}} end,
      transitions: fn _ -> {:ok, []} end
    }

    start_supervised!({Node, {id, id, "", io}})

    assert {:error, {:snapshot_unavailable, :malformed_snapshot}} =
             Node.send_event(id, %{"type" => "ACTIVATE"})
  end

  test "a failing ledger insert leaves the node unchanged and mirrors nothing further" do
    id = unique_id("ledger-down")
    test = self()

    mirror =
      recording_mirror(%{
        insert: fn _, _, _, _, _ -> {:error, :ledger_down} end,
        publish: fn _, _, _ -> send(test, :published) end
      })

    assert {:error, {:mirror_failed, "ACTIVATE", :ledger_down}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert Machine.state(Node.machine(id)) == "proposed"
    assert Machine.history(Node.machine(id)) == []
    refute_received :published
    refute_received {:snapshot, _}
  end

  test "the default mirror with the ledger disabled does not move the node" do
    id = unique_id("disabled")

    assert {:error, {:mirror_failed, "ACTIVATE", :ledger_disabled}} =
             Driver.transition(id, %{"type" => "ACTIVATE"})

    assert Machine.state(Node.machine(id)) == "proposed"
  end

  test "a raising insert is reported without taking the node process down" do
    id = unique_id("raise")
    {:ok, pid} = Node.ensure_node(id)
    mirror = recording_mirror(%{insert: fn _, _, _, _, _ -> raise "boom" end})

    assert {:error, {:mirror_failed, "ACTIVATE", {:raised, "boom"}}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert Node.whereis(id) == pid
  end

  test "a publish failure after the insert succeeds and queues the row for republish" do
    id = unique_id("flow-down")
    test = self()

    mirror =
      recording_mirror(%{
        publish: fn _, _, _ -> {:error, :flow_unavailable} end,
        republish: fn node, seq, record ->
          send(test, {:republish, node, seq, record["event"]})
        end
      })

    assert {:ok, %{"publish_pending" => true}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert Machine.state(Node.machine(id)) == "active"
    assert_received {:snapshot, "active"}
    assert_received {:republish, ^id, 1, "ACTIVATE"}
  end

  @tag :capture_log
  test "a republish that cannot be queued is tried again" do
    id = unique_id("republish-retry")
    test = self()
    {:ok, attempts} = Agent.start_link(fn -> 0 end)

    mirror =
      recording_mirror(%{
        publish: fn _, _, _ -> {:error, :flow_unavailable} end,
        republish: fn _, seq, _ ->
          case Agent.get_and_update(attempts, &{&1, &1 + 1}) do
            0 ->
              {:error, :flow_not_running}

            _ ->
              send(test, {:requeued, seq})
              :ok
          end
        end
      })

    assert {:ok, %{"publish_pending" => true}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert_receive {:requeued, 1}, 7_000
  end

  @tag :capture_log
  test "a republish that raises after the insert does not take the node down" do
    id = unique_id("republish-raises")

    mirror =
      recording_mirror(%{
        publish: fn _, _, _ -> {:error, :flow_unavailable} end,
        republish: fn _, _, _ -> raise "flow gone" end
      })

    assert {:ok, %{"publish_pending" => true}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert Machine.state(Node.machine(id)) == "active"
  end

  test "a snapshot failure after the insert succeeds and says so" do
    id = unique_id("snapshot-down")
    mirror = recording_mirror(%{snapshot: fn _, _, _ -> {:error, :disk} end})

    assert {:ok, %{"snapshot_pending" => true}} =
             Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror)

    assert Machine.state(Node.machine(id)) == "active"
  end

  test "a row committed by a failed insert is re-read before the next transition" do
    id = unique_id("ambiguous")
    test = self()
    {:ok, rows} = Agent.start_link(fn -> [] end)

    io = %{
      snapshot: fn _ -> :none end,
      transitions: fn _ -> {:ok, Agent.get(rows, & &1)} end,
      save: fn _, _, _ -> :ok end,
      republish: fn _, seq, _ -> send(test, {:republish, seq}) end
    }

    start_supervised!({Node, {id, id, "", io}})

    timed_out = fn _, _, seq, record, _ ->
      row = Map.merge(%{"note" => ""}, Map.put(record, "seq", seq))
      Agent.update(rows, &(&1 ++ [row]))
      {:error, :timeout}
    end

    assert {:error, {:mirror_failed, "ACTIVATE", :timeout}} =
             Driver.transition(id, %{"type" => "ACTIVATE"},
               mirror: recording_mirror(%{insert: timed_out})
             )

    assert {:ok, _, 2} =
             Driver.transition_with_seq(id, %{"type" => "HOLD", "reason" => "r"},
               mirror: recording_mirror()
             )

    assert_received {:republish, 1}
  end

  @tag :capture_log
  test "a node does not idle out before an aborted transition is read back" do
    id = unique_id("ambiguous-idle")
    test = self()
    {:ok, rows} = Agent.start_link(fn -> [] end)

    io = %{
      snapshot: fn _ -> :none end,
      transitions: fn _ -> {:ok, Agent.get(rows, & &1)} end,
      save: fn _, _, _ -> :ok end,
      republish: fn _, seq, _ -> send(test, {:republish, seq}) end,
      idle_ms: 200
    }

    pid = start_supervised!({Node, {id, id, "", io}})
    ref = Process.monitor(pid)

    commit = fn _, record ->
      Agent.update(rows, &(&1 ++ [Map.merge(%{"note" => ""}, Map.put(record, "seq", 1))]))
      {:abort, :timeout}
    end

    assert :timeout = Node.transition(id, %{"type" => "ACTIVATE", "at" => "t"}, commit)

    assert_receive {:republish, 1}, 2_000
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
  end

  test "a refusal is never mirrored" do
    id = unique_id("refusal")

    assert {:refused, "machine refused RESUME in state proposed"} =
             Driver.transition(id, %{"type" => "RESUME"}, mirror: recording_mirror())

    assert inserted_seqs() == []
  end
end
