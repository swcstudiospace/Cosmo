defmodule CosmoHost.Continuum.ReaperTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Driver, Machine, Node, Reaper}

  defp unique_id(tag), do: "test-reaper/#{tag}-#{System.unique_integer([:positive])}"

  defp recording_mirror do
    %{
      insert: fn _node, _graph, _seq, _record, _ref -> :ok end,
      publish: fn _node, seq, _record -> {:ok, seq} end,
      snapshot: fn _node, _graph, _machine -> :ok end
    }
  end

  defp machine_at(state, at) do
    history = [%{"from" => "proposed", "to" => state, "event" => "ACTIVATE", "at" => at}]

    %{
      "state" => state,
      "context" => %{
        "nodeId" => "g/n",
        "title" => "t",
        "owner" => "o",
        "history" => history
      }
    }
  end

  test "TTL is seven days; staleness is judged on the last activity, terminal phases exempt" do
    assert Reaper.ttl_seconds() == 604_800
    now = DateTime.from_iso8601("2026-12-30T00:00:00.000Z") |> elem(1)

    stale = machine_at("active", "2026-12-22T00:00:00.000Z")
    fresh = machine_at("active", "2026-12-29T00:00:00.000Z")
    held = machine_at("held", "2026-12-01T00:00:00.000Z")
    landed = machine_at("landed", "2026-12-01T00:00:00.000Z")

    assert Reaper.stale?(stale, now)
    refute Reaper.stale?(fresh, now)
    refute Reaper.stale?(held, now)
    refute Reaper.stale?(landed, now)

    # No readable activity: never judged stale on absence of evidence.
    empty = %{"state" => "active", "context" => %{"history" => []}}
    refute Reaper.stale?(empty, now)
  end

  test "close_record closes cross-scope by STOP, with the authority in the reason" do
    id = unique_id("close")
    mirror = recording_mirror()
    opts = [mirror: mirror]

    assert {:ok, _} =
             Driver.transition(id, %{"type" => "ACTIVATE", "holder" => "seat-a"}, opts)

    # No holder is consulted: the reaper is the authority.
    assert {:ok, record} =
             Reaper.close_record(
               id,
               "abandoned runtime record",
               Keyword.put(opts, :evidence_ref, "census://f364")
             )

    assert record["event"] == "STOP"
    assert record["to"] == "held"
    assert record["note"] =~ "continuum-reaper"
    assert record["note"] =~ "abandoned runtime record"
    assert record["note"] =~ "census://f364"

    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "held"
    assert Machine.context(machine)["holdReason"] =~ "continuum-reaper"
    # The record still exists, with its history — a close, never a delete.
    assert length(Machine.history(machine)) == 2

    # A held record is terminal against the reaper too.
    assert {:refused, _} = Reaper.close_record(id, "again", opts)
  end

  test "sweep closes only the stale, and reports each close" do
    stale_id = unique_id("stale")
    fresh_id = unique_id("fresh")
    mirror = recording_mirror()
    opts = [mirror: mirror]

    old = DateTime.utc_now() |> DateTime.add(-8 * 86_400, :second) |> DateTime.to_iso8601()

    assert {:ok, _} =
             Driver.transition(stale_id, %{"type" => "ACTIVATE", "at" => old}, opts)

    assert {:ok, _} = Driver.transition(fresh_id, %{"type" => "ACTIVATE"}, opts)

    nodes = fn _prefix -> {:ok, [stale_id, fresh_id]} end

    assert {:ok, outcomes} = Reaper.sweep(Keyword.put(opts, :nodes, nodes))
    assert [{:closed, ^stale_id, %{"event" => "STOP"}}] = outcomes

    assert {:ok, machine} = Node.read(stale_id)
    assert Machine.state(machine) == "held"
    assert {:ok, machine} = Node.read(fresh_id)
    assert Machine.state(machine) == "active"
  end
end
