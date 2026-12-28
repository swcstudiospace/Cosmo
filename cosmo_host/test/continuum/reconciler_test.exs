defmodule CosmoHost.Continuum.ReconcilerTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Machine, Reconciler}

  @moduletag :capture_log
  @moduletag :tmp_dir

  # Every ledger/flow call is replaced through the :io seam.

  defp healthy_io(nodes) do
    %{
      nodes: fn _prefix -> {:ok, nodes} end,
      transitions: fn _node -> {:ok, []} end,
      snapshot: fn node ->
        machine = Machine.new(node, node, "tests")
        {:ok, {"proposed", Machine.persisted_snapshot(machine)}}
      end,
      flow_count: fn _subject -> {:ok, 0} end,
      receipt: fn _, _, _, _, _ -> :ok end,
      announce: fn _, _, _ -> :ok end
    }
  end

  defp start(context, io) do
    name = :"reconciler-#{System.unique_integer([:positive])}"
    dir = Map.get(context, :report_dir, context.tmp_dir)
    start_supervised!({Reconciler, name: name, enabled: false, report_dir: dir, io: io})
  end

  test "a ledger read failure marks the node unavailable, not divergent or held", context do
    io = %{
      healthy_io(["g/a", "h/b"])
      | transitions: fn
          "g/a" -> {:ok, []}
          "h/b" -> {:error, {:http_status, 503}}
        end
    }

    server = start(context, io)
    report = Reconciler.reconcile_now("", server)

    assert report["all_ok"] == false
    assert report["unavailable"] == ["h/b"]
    assert report["held_graphs"] == []
    assert [%{"ok" => true}, %{"ok" => false, "ledger_rows" => nil}] = report["nodes_detail"]
    assert Reconciler.last_report(server) == report
  end

  test "a snapshot read failure also marks the node unavailable", context do
    io = %{healthy_io(["g/a"]) | snapshot: fn _ -> {:error, {:transport, :timeout}} end}
    report = Reconciler.reconcile_now("", start(context, io))

    assert report["unavailable"] == ["g/a"]
    assert report["held_graphs"] == []
  end

  test "a failed node listing yields a not-ok report and the server survives", context do
    io = %{healthy_io([]) | nodes: fn _ -> {:error, :ledger_disabled} end}
    server = start(context, io)

    assert %{"all_ok" => false, "held_graphs" => [], "error" => error} =
             Reconciler.reconcile_now("", server)

    assert error =~ "ledger_disabled"
    assert Process.alive?(server)
  end

  test "a flow count failure reports null and is not divergence by itself", context do
    io = %{healthy_io(["g/a"]) | flow_count: fn _ -> {:error, :flow_unavailable} end}
    report = Reconciler.reconcile_now("", start(context, io))

    assert [%{"flow_events" => nil, "ok" => true}] = report["nodes_detail"]
    assert report["held_graphs"] == []
    assert report["all_ok"]
  end

  test "a real disagreement still holds the graph", context do
    row = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE"}
    io = %{healthy_io(["g/a"]) | transitions: fn _ -> {:ok, [row]} end}
    report = Reconciler.reconcile_now("", start(context, io))

    assert report["held_graphs"] == ["g"]
    refute report["all_ok"]
  end

  test "a crashed run replies with the error and the server keeps serving", context do
    io = %{
      healthy_io([])
      | nodes: fn
          "bad" -> raise "boom"
          _ -> {:ok, []}
        end
    }

    server = start(context, io)

    assert {:error, _reason} = Reconciler.reconcile_now("bad", server)
    assert %{"all_ok" => true} = Reconciler.reconcile_now("", server)
  end

  test "the server answers during a run and same-prefix callers share it", context do
    test = self()

    io = %{
      healthy_io([])
      | nodes: fn _ ->
          send(test, {:running, self()})

          receive do
            :release -> {:ok, []}
          end
        end
    }

    server = start(context, io)
    first = :gen_server.send_request(server, {:reconcile, ""})
    second = :gen_server.send_request(server, {:reconcile, ""})

    assert_receive {:running, runner}
    assert Reconciler.last_report(server) == nil
    send(runner, :release)

    assert {:reply, report} = :gen_server.receive_response(first, 1_000)
    assert {:reply, ^report} = :gen_server.receive_response(second, 1_000)
    refute_received {:running, _}
  end

  test "only the newest 100 report files are kept", context do
    for stamp <- 1_000_000_000_000..1_000_000_000_104 do
      File.write!(Path.join(context.tmp_dir, "reconciliation-#{stamp}.json"), "{}")
    end

    Reconciler.reconcile_now("", start(context, healthy_io([])))

    names = File.ls!(context.tmp_dir)
    assert length(names) == 100
    refute "reconciliation-1000000000005.json" in names
    assert "reconciliation-1000000000006.json" in names
  end

  test "an unwritable report directory does not fail the run", context do
    file = Path.join(context.tmp_dir, "not-a-dir")
    File.write!(file, "")
    server = start(Map.put(context, :report_dir, file), healthy_io([]))

    assert %{"all_ok" => true} = Reconciler.reconcile_now("", server)
  end

  test "a retired divergent graph is reported retired, not held", context do
    row = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE"}

    io =
      Map.merge(healthy_io(["g/a", "h/b"]), %{
        transitions: fn _ -> {:ok, [row]} end,
        retired: fn -> {:ok, ["g"]} end
      })

    report = Reconciler.reconcile_now("", start(context, io))

    assert report["retired_graphs"] == ["g"]
    assert report["held_graphs"] == ["h"]
    refute report["all_ok"]
  end

  test "when every divergent graph is retired the run is all_ok, evidence intact", context do
    row = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE"}

    io =
      Map.merge(healthy_io(["g/a"]), %{
        transitions: fn _ -> {:ok, [row]} end,
        retired: fn -> {:ok, ["g"]} end
      })

    report = Reconciler.reconcile_now("", start(context, io))

    assert report["all_ok"]
    assert report["held_graphs"] == []
    assert report["retired_graphs"] == ["g"]
    # The node's divergence is still on the record — retirement is a
    # disposition, not an edit of the evidence.
    assert [%{"ok" => false}] = report["nodes_detail"]
  end

  test "a failed retirement read fails closed: the graph stays held", context do
    row = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE"}

    io =
      Map.merge(healthy_io(["g/a"]), %{
        transitions: fn _ -> {:ok, [row]} end,
        retired: fn -> {:error, :ledger_unavailable} end
      })

    report = Reconciler.reconcile_now("", start(context, io))

    assert report["held_graphs"] == ["g"]
    assert report["retired_graphs"] == []
    refute report["all_ok"]
  end

  test "a retired graph with healthy nodes is reported retired, not held", context do
    io =
      Map.merge(healthy_io(["g/a"]), %{
        retired: fn -> {:ok, ["g"]} end
      })

    report = Reconciler.reconcile_now("", start(context, io))

    assert report["retired_graphs"] == ["g"]
    assert report["held_graphs"] == []
    assert report["all_ok"]
  end

  test "a retirement seam that raises fails closed: the graph stays held", context do
    row = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE"}

    io =
      Map.merge(healthy_io(["g/a"]), %{
        transitions: fn _ -> {:ok, [row]} end,
        retired: fn -> raise "seam boom" end
      })

    report = Reconciler.reconcile_now("", start(context, io))

    assert report["held_graphs"] == ["g"]
    assert report["retired_graphs"] == []
    refute report["all_ok"]
  end
end
