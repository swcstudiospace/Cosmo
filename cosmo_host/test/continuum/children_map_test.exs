defmodule CosmoHost.Continuum.ChildrenMapTest do
  # async: false — these tests enable the ledger against the
  # Databend stand-in, which rewrites the Ledger app env.
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Closure, Lease, Machine}
  alias CosmoHost.TestDatabend

  @moduletag :tmp_dir

  # The closure leg's production read path (review F-16 on
  # PR #423): Lease.children_map/2 over real ledger snapshots, and
  # a Closure sweep that consumes the map — no :children seam —
  # exactly as the sweeper drives it.

  @graph "test-cmap/g"

  defp machine(node_id, events) do
    Enum.reduce(events, Machine.new(node_id, "t", "owner"), fn event, machine ->
      {:ok, machine, _} = Machine.send(machine, event)
      machine
    end)
  end

  defp serve(tmp) do
    parent = "#{@graph}/parent"
    other_parent = "#{@graph}/other-parent"

    machines = %{
      parent => machine(parent, [%{"type" => "ACTIVATE"}]),
      "#{@graph}/a" =>
        machine("#{@graph}/a", [
          %{"type" => "ACTIVATE", "parent" => parent},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/kid-evidence"}
        ]),
      "#{@graph}/b" =>
        machine("#{@graph}/b", [
          %{"type" => "ACTIVATE", "parent" => parent},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/kid-evidence"}
        ]),
      "#{@graph}/stray" =>
        machine("#{@graph}/stray", [
          %{"type" => "ACTIVATE", "parent" => other_parent},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/kid-evidence"}
        ])
    }

    rows =
      Map.new(machines, fn {id, machine} ->
        snapshot = machine |> Machine.persisted_snapshot() |> Jason.encode!()
        {id, [[machine["state"], snapshot]]}
      end)

    transition_rows =
      Map.new(machines, fn {id, machine} ->
        rows =
          machine
          |> Machine.history()
          |> Enum.with_index(1)
          |> Enum.map(fn {record, seq} ->
            # The row's evidence column carries the event's
            # evidenceRef, which the machine records as a LAND
            # record's note.
            evidence = if record["event"] == "LAND", do: record["note"] || "", else: ""
            [seq, record["from"], record["to"], record["event"], "", evidence, record["at"], ""]
          end)

        {id, rows}
      end)

    TestDatabend.start!(tmp, fn
      "SELECT seq, from_state, to_state, event" <> sql ->
        case Regex.run(~r/node_id = '([^']+)'/, sql) do
          [_, id] -> Map.get(transition_rows, id, [])
          _ -> []
        end

      "SELECT node_id FROM continuum_snapshots" <> _ ->
        Enum.map(Map.keys(machines), &[&1])

      "SELECT state, snapshot FROM continuum_snapshots" <> sql ->
        case Regex.run(~r/node_id = '([^']+)'/, sql) do
          [_, id] -> Map.get(rows, id, [])
          _ -> []
        end

      "SELECT receipt_id FROM continuum_receipts WHERE receipt_id = 'kid-evidence'" <> _ ->
        [["kid-evidence"]]

      _sql ->
        []
    end)

    parent
  end

  test "children_map groups every recorded child by parent in one pass", %{tmp_dir: tmp} do
    parent = serve(tmp)

    assert {:ok, grouped} = Lease.children_map(@graph <> "/")
    kids = grouped[parent]

    assert MapSet.new(Enum.map(kids, & &1["node_id"])) ==
             MapSet.new(["#{@graph}/a", "#{@graph}/b"])

    assert Enum.all?(kids, &(&1["state"] == "landed"))
    assert Enum.all?(kids, &(&1["evidence_ref"] == "ledger://receipts/kid-evidence"))
    assert [%{"node_id" => "#{@graph}/stray"}] = grouped["#{@graph}/other-parent"]
  end

  test "a closure sweep on the production read path lands the parent", %{tmp_dir: tmp} do
    parent = serve(tmp)
    test = self()
    {:ok, parent_machine} = CosmoHost.Continuum.Ledger.fetch_snapshot(parent)
    parent_machine = Machine.from_persisted_snapshot(parent_machine)

    opts = [
      prefix: @graph <> "/",
      nodes: fn _prefix -> {:ok, [parent]} end,
      read: fn _node_id -> {:ok, parent_machine} end,
      seed: fn _id, _tool, _outcome, _detail, _correlation -> :ok end,
      transition: fn node_id, event, _opts ->
        send(test, {:transition, node_id, event})
        {:ok, %{"event" => event["type"], "to" => "landed"}}
      end
    ]

    # No :children seam: the sweep builds Lease.children_map/2
    # from the ledger and closes from it.
    assert {:ok, [{:landed, ^parent, _record}]} = Closure.sweep(opts)
    assert_received {:transition, ^parent, %{"type" => "LAND", "evidenceRef" => ref}}
    assert ref =~ "ledger://receipts/closure-"
  end
end
