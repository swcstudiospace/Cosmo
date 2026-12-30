defmodule CosmoHost.Continuum.DormancyTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Dormancy, Driver, Lease, Machine, Node}

  defp unique_id(tag), do: "test-dormancy/#{tag}-#{System.unique_integer([:positive])}"

  defp recording_mirror do
    test = self()

    %{
      insert: fn _node, _graph, seq, record, _ref ->
        send(test, {:inserted, seq, record})
        :ok
      end,
      publish: fn _node, seq, _record -> {:ok, seq} end,
      snapshot: fn _node, _graph, _machine -> :ok end
    }
  end

  defp now_iso(offset_seconds \\ 0) do
    DateTime.utc_now()
    |> DateTime.add(offset_seconds, :second)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  # ----------------------------------------------------------------
  # Pure decisions over a machine value

  defp dormant_machine(cadence \\ 60) do
    {:ok, m, _} =
      Machine.new("g/n", "t", "owner-1")
      |> Machine.send(%{"type" => "ACTIVATE", "at" => "2026-12-23T00:00:00.000Z"})

    {:ok, m, _} =
      Machine.send(m, %{
        "type" => "DORMANT",
        "wakeCondition" => "the window opens",
        "checkinSeconds" => cadence,
        "at" => "2026-12-23T00:00:00.000Z"
      })

    m
  end

  test "due? judges the cadence at the given instant, never on absence" do
    m = dormant_machine(60)
    {:ok, before, _} = DateTime.from_iso8601("2026-12-23T00:00:59.000Z")
    {:ok, at, _} = DateTime.from_iso8601("2026-12-23T00:01:00.000Z")
    refute Dormancy.due?(m, before)
    assert Dormancy.due?(m, at)

    status = Dormancy.status(m, at)
    assert status["state"] == "dormant"
    assert status["wake_condition"] == "the window opens"
    assert status["checkin_seconds"] == 60
    assert status["next_checkin_at"] == "2026-12-23T00:01:00.000Z"
    assert status["dormant_origin"] == "active"
    assert status["due"] == true
  end

  test "enter refuses an unnamed wake condition and an unusable cadence before driving" do
    assert {:refused, why} = Dormancy.enter("g/n", "")
    assert why =~ "wake condition"
    assert {:refused, why} = Dormancy.enter("g/n", "the window", checkin_seconds: 0)
    assert why =~ "cadence"
    assert {:refused, _} = Dormancy.enter("g/n", "the window", checkin_seconds: "daily")
  end

  # ----------------------------------------------------------------
  # The verbs over the Driver (mirror seam: no ledger in tests)

  test "enter, check in, wake — and a claim on a dormant node is refused as dormant" do
    id = unique_id("verbs")
    opts = [mirror: recording_mirror()]

    assert {:ok, _} =
             Driver.transition(
               id,
               %{"type" => "ACTIVATE", "holder" => "seat-a", "at" => now_iso()},
               opts
             )

    assert {:ok, record} =
             Dormancy.enter(id, "governor window opens",
               checkin_seconds: 3600,
               checkin_monitor: "bw3-waiter",
               transition: &Driver.transition/3,
               mirror: recording_mirror()
             )

    assert record["to"] == "dormant"
    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "dormant"
    assert Dormancy.wake_condition(machine) == "governor window opens"
    assert Dormancy.checkin_monitor(machine) == "bw3-waiter"

    # A claim does not take a dormant node (EC-7: armed, not available).
    assert {:refused, {:dormant, _status}} = Lease.claim(id, "seat-b", opts)

    assert {:ok, _} = Dormancy.checkin(id, mirror: recording_mirror())
    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "dormant"

    assert {:ok, record} = Dormancy.wake(id, "window opened", mirror: recording_mirror())
    assert record["to"] == "active"
    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "active"
    assert Lease.holder(machine) == "seat-a"
  end

  test "a direct Driver DORMANT without a wake condition is refused with the reason named" do
    id = unique_id("guard")
    opts = [mirror: recording_mirror()]

    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE", "at" => now_iso()}, opts)
    assert {:refused, why} = Driver.transition(id, %{"type" => "DORMANT"}, opts)
    assert why =~ "wake condition"
    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "active"
  end

  test "expire orphans a lapsed dormancy and leaves a live one alone" do
    id = unique_id("expire")
    opts = [mirror: recording_mirror()]

    # Activated and put to sleep two hours ago with a 60 s cadence:
    # judged at the host's real now, the cadence has long lapsed.
    assert {:ok, _} =
             Driver.transition(
               id,
               %{"type" => "ACTIVATE", "holder" => "seat-a", "at" => now_iso(-7_200)},
               opts
             )

    assert {:ok, _} =
             Driver.transition(
               id,
               %{
                 "type" => "DORMANT",
                 "wakeCondition" => "the paper-run window",
                 "checkinSeconds" => 60,
                 "at" => now_iso(-7_200)
               },
               opts
             )

    assert {:ok, record} = Dormancy.expire(id, opts)
    assert record["to"] == "orphaned"
    assert {:ok, machine} = Node.read(id)
    assert Machine.state(machine) == "orphaned"
    assert Machine.context(machine)["lastHolder"] == "seat-a"

    # A fresh dormancy inside its cadence is not due.
    id2 = unique_id("fresh")
    assert {:ok, _} = Driver.transition(id2, %{"type" => "ACTIVATE", "at" => now_iso()}, opts)

    assert {:ok, _} =
             Dormancy.enter(id2, "the window",
               checkin_seconds: 3600,
               transition: &Driver.transition/3,
               mirror: recording_mirror()
             )

    assert {:not_due, status} = Dormancy.expire(id2, opts)
    assert status["state"] == "dormant"
  end

  test "the sweep expires only the lapsed dormancies among its nodes" do
    lapsed = dormant_machine(60)
    fresh = dormant_machine(86_400)
    {:ok, now, _} = DateTime.from_iso8601("2026-12-23T00:02:00.000Z")

    machines = %{"g/lapsed" => lapsed, "g/fresh" => fresh}

    transition = fn node_id, event, _opts ->
      send(self(), {:drove, node_id, event["type"]})
      {:ok, %{"event" => event["type"], "to" => "orphaned"}}
    end

    assert {:ok, outcomes} =
             Dormancy.sweep(
               now: now,
               nodes: fn _prefix -> {:ok, ["g/lapsed", "g/fresh"]} end,
               read: fn node_id -> {:ok, machines[node_id]} end,
               transition: transition
             )

    assert [{:expired, "g/lapsed", _record}] = outcomes
    assert_received {:drove, "g/lapsed", "EXPIRE"}
    refute_received {:drove, "g/fresh", _}
  end
end
