defmodule CosmoHost.Continuum.ClosureTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Closure, Machine}

  # The closure invariant (EC-3): a parent whose children are all
  # landed lands on their evidence, or holds with a reason, within
  # one cycle. Seams stand in for the ledger reads and the Driver;
  # the transitions the sweep drives are captured verbatim.

  defp unique_id(tag), do: "test-closure/#{tag}-#{System.unique_integer([:positive])}"

  defp machine_in(state, node_id) do
    machine = Machine.new(node_id, "t", "owner")

    case state do
      "proposed" ->
        machine

      "active" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        machine

      "gated" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        {:ok, machine, _} = Machine.send(machine, %{"type" => "GATE", "question" => "ship?"})
        machine

      "held" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        {:ok, machine, _} = Machine.send(machine, %{"type" => "HOLD", "reason" => "r"})
        machine

      "landed" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})

        {:ok, machine, _} =
          Machine.send(machine, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"})

        machine

      "orphaned" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        {:ok, machine, _} = Machine.send(machine, %{"type" => "EXPIRE"})
        machine
    end
  end

  defp landed_child(id, ref \\ "ledger://receipts/child-evidence") do
    %{"node_id" => id, "state" => "landed", "evidence_ref" => ref}
  end

  # Sweep seams for one parent: `parent_machine` is what the read
  # returns, `kids` what the children read returns; transitions and
  # receipt seeds are captured to the test mailbox.
  defp sweep_opts(parent_id, parent_machine, kids, overrides \\ []) do
    test = self()

    base = [
      nodes: fn _prefix -> {:ok, [parent_id]} end,
      read: fn _node_id -> {:ok, parent_machine} end,
      children: fn _parent_id -> {:ok, kids} end,
      seed: fn id, tool, outcome, detail, _correlation ->
        send(test, {:seeded, id, tool, outcome, detail})
        :ok
      end,
      transition: fn node_id, event, _opts ->
        send(test, {:transition, node_id, event})
        {:ok, %{"event" => event["type"], "to" => "landed"}}
      end
    ]

    Keyword.merge(base, overrides)
  end

  test "an active parent with all children landed LANDs on the closure receipt" do
    parent = unique_id("parent")
    kids = [landed_child(parent <> "/a"), landed_child(parent <> "/b")]

    opts = sweep_opts(parent, machine_in("active", parent), kids)

    assert {:ok, [{:landed, ^parent, _record}]} = Closure.sweep(opts)

    assert_received {:seeded, receipt_id, "continuum.closure", "ok", detail}
    assert receipt_id =~ "closure-"
    assert detail =~ parent <> "/a"
    assert detail =~ "child-evidence"

    assert_received {:transition, ^parent, %{"type" => "LAND", "evidenceRef" => ref}}
    assert ref == "ledger://receipts/" <> receipt_id
  end

  test "a child whose evidence does not resolve blocks the close, loudly (F-19)" do
    parent = unique_id("bad-evidence")
    kids = [landed_child(parent <> "/a", "ledger://receipts/forged")]

    opts =
      sweep_opts(parent, machine_in("active", parent), kids,
        evidence_check: fn _child -> {:error, :unresolvable} end
      )

    assert {:ok, [{:error, ^parent, {:child_evidence_unresolvable, _, _, :unresolvable}}]} =
             Closure.sweep(opts)

    # Nothing was seeded and no LAND was attempted on forged
    # evidence.
    refute_received {:seeded, _, _, _, _}
    refute_received {:transition, _, _}
  end

  test "when the LAND is refused the parent is held with the refusal in the reason" do
    parent = unique_id("refused")
    kids = [landed_child(parent <> "/a")]
    test = self()

    transition = fn node_id, event, _opts ->
      send(test, {:transition, node_id, event})

      case event["type"] do
        "LAND" -> {:refused, "evidence policy says no"}
        _ -> {:ok, %{"event" => event["type"]}}
      end
    end

    opts = sweep_opts(parent, machine_in("active", parent), kids, transition: transition)

    assert {:ok, [{:held, ^parent, _record}]} = Closure.sweep(opts)
    assert_received {:transition, ^parent, %{"type" => "LAND"}}
    assert_received {:transition, ^parent, %{"type" => "HOLD", "reason" => reason}}
    assert reason =~ "closure invariant"
    assert reason =~ "evidence policy says no"
  end

  test "a proposed parent is closed by STOP and an orphaned one by HOLD, both with the closure reason" do
    for {state, verb} <- [{"proposed", "STOP"}, {"orphaned", "HOLD"}] do
      parent = unique_id(state)
      kids = [landed_child(parent <> "/a")]
      opts = sweep_opts(parent, machine_in(state, parent), kids)

      assert {:ok, [{:held, ^parent, _record}]} = Closure.sweep(opts)
      assert_received {:transition, ^parent, %{"type" => ^verb, "reason" => reason}}
      assert reason =~ "closure invariant"
      assert reason =~ parent <> "/a"
    end
  end

  test "gated, held and landed parents are left alone — gated already carries its reason" do
    for state <- ["gated", "held"] do
      parent = unique_id(state)
      kids = [landed_child(parent <> "/a")]
      opts = sweep_opts(parent, machine_in(state, parent), kids)

      assert {:ok, []} = Closure.sweep(opts)
      refute_received {:transition, _, _}
      refute_received {:seeded, _, _, _, _}
    end
  end

  test "a parent with a live child, or no children, is not closed" do
    parent = unique_id("live-child")

    kids = [
      landed_child(parent <> "/a"),
      %{"node_id" => parent <> "/b", "state" => "active", "evidence_ref" => nil}
    ]

    opts = sweep_opts(parent, machine_in("active", parent), kids)
    assert {:ok, []} = Closure.sweep(opts)
    refute_received {:transition, _, _}

    childless = unique_id("childless")
    opts = sweep_opts(childless, machine_in("active", childless), [])
    assert {:ok, []} = Closure.sweep(opts)
  end

  test "an unreadable children read is a loud error outcome, never a silent skip" do
    parent = unique_id("unreadable")

    opts =
      sweep_opts(parent, machine_in("active", parent), [],
        children: fn _parent_id -> {:error, {:child_snapshot_unreadable, "x", :boom}} end
      )

    assert {:ok, [{:error, ^parent, {:child_snapshot_unreadable, "x", :boom}}]} =
             Closure.sweep(opts)
  end

  test "a parent closed concurrently mid-cycle is skipped, not held over a stale read" do
    parent = unique_id("raced")
    kids = [landed_child(parent <> "/a")]
    {:ok, reads} = Agent.start_link(fn -> 0 end)
    test = self()

    # First read (the cycle's judgement): active. Every later read:
    # the parent has landed — a concurrent close won the race.
    read = fn _node_id ->
      n = Agent.get_and_update(reads, fn n -> {n, n + 1} end)

      if n == 0,
        do: {:ok, machine_in("active", parent)},
        else: {:ok, machine_in("landed", parent)}
    end

    transition = fn node_id, event, _opts ->
      send(test, {:transition, node_id, event})
      {:refused, "machine refused LAND in state landed"}
    end

    opts =
      sweep_opts(parent, machine_in("active", parent), kids,
        read: read,
        transition: transition
      )

    assert {:ok, []} = Closure.sweep(opts)
    # The LAND was attempted on the stale read; no HOLD followed it.
    assert_received {:transition, ^parent, %{"type" => "LAND"}}
    refute_received {:transition, _, %{"type" => "HOLD"}}
  end

  test "the closure receipt id is deterministic over the parent and the children's evidence" do
    kids = [
      landed_child("g/a", "ledger://receipts/1"),
      landed_child("g/b", "ledger://receipts/2")
    ]

    assert Closure.receipt_id("g/p", kids) == Closure.receipt_id("g/p", kids)
    assert Closure.receipt_id("g/p", kids) != Closure.receipt_id("g/other", kids)

    assert Closure.receipt_id("g/p", kids) !=
             Closure.receipt_id("g/p", [landed_child("g/a", "ledger://receipts/9"), hd(tl(kids))])
  end
end
