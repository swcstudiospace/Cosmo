defmodule CosmoHost.Continuum.LeaseTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Driver, Lease, Machine, Node}

  @at "2026-12-30T00:00:00.000Z"

  defp unique_id(tag), do: "test-lease/#{tag}-#{System.unique_integer([:positive])}"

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

  defp send!(machine, event) do
    {:ok, machine, record} = Machine.send(machine, Map.put_new(event, "at", @at))
    {machine, record}
  end

  # ----------------------------------------------------------------
  # Machine level: the lease in the context

  test "ACTIVATE issues a lease naming the holder, with the declared SLA" do
    {m, record} =
      send!(Machine.new("g/n", "t", "owner-1"), %{
        "type" => "ACTIVATE",
        "holder" => "seat-a",
        "leaseSlaSeconds" => 600
      })

    context = Machine.context(m)
    assert context["holder"] == "seat-a"
    assert context["leaseSlaSeconds"] == 600
    assert context["leaseIssuedAt"] == @at
    assert context["lastHeartbeatAt"] == @at
    assert context["leaseExpiresAt"] == "2026-12-30T00:10:00.000Z"
    # The non-default lease rides the record note for replay.
    assert Jason.decode!(record["note"]) == %{
             "holder" => "seat-a",
             "leaseSlaSeconds" => 600
           }
  end

  test "ACTIVATE with defaults carries no note and leases to the owner for 2 h" do
    {m, record} = send!(Machine.new("g/n", "t", "owner-1"), %{"type" => "ACTIVATE"})
    context = Machine.context(m)
    assert context["holder"] == "owner-1"
    assert context["leaseSlaSeconds"] == 7_200
    assert context["leaseExpiresAt"] == "2026-12-30T02:00:00.000Z"
    refute Map.has_key?(record, "note")
  end

  test "HEARTBEAT renews the window; EXPIRE orphans and names the last holder" do
    {m, _} =
      send!(Machine.new("g/n", "t", "owner-1"), %{
        "type" => "ACTIVATE",
        "holder" => "seat-a",
        "leaseSlaSeconds" => 600
      })

    {m, _} = send!(m, %{"type" => "HEARTBEAT", "at" => "2026-12-30T00:09:00.000Z"})
    assert Machine.context(m)["leaseExpiresAt"] == "2026-12-30T00:19:00.000Z"
    assert Machine.context(m)["lastHeartbeatAt"] == "2026-12-30T00:09:00.000Z"

    {m, record} = send!(m, %{"type" => "EXPIRE", "at" => "2026-12-30T00:19:00.000Z"})
    assert Machine.state(m) == "orphaned"
    assert record["note"] == "lease expired"
    context = Machine.context(m)
    assert context["lastHolder"] == "seat-a"
    assert context["orphanedAt"] == "2026-12-30T00:19:00.000Z"
    refute Map.has_key?(context, "holder")
    refute Map.has_key?(context, "leaseExpiresAt")

    # An orphaned node does not heartbeat, land, gate or re-activate.
    for event <- [
          %{"type" => "HEARTBEAT"},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"},
          %{"type" => "GATE", "question" => "q"},
          %{"type" => "ACTIVATE"}
        ] do
      assert :refused = Machine.send(m, event)
    end
  end

  test "ADOPT requires a holder and re-seats with a fresh lease; STOP holds from orphaned" do
    {m, _} = send!(Machine.new("g/n", "t", "owner-1"), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "EXPIRE"})

    assert :refused = Machine.send(m, %{"type" => "ADOPT"})
    assert :refused = Machine.send(m, %{"type" => "ADOPT", "holder" => ""})

    {m, _} = send!(m, %{"type" => "ADOPT", "holder" => "seat-b", "leaseSlaSeconds" => 60})
    assert Machine.state(m) == "active"
    assert Machine.context(m)["holder"] == "seat-b"
    assert Machine.context(m)["leaseExpiresAt"] == "2026-12-30T00:01:00.000Z"
    refute Map.has_key?(Machine.context(m), "lastHolder")

    {m, _} = send!(m, %{"type" => "EXPIRE"})
    {m, record} = send!(m, %{"type" => "STOP", "reason" => "no seat will take it"})
    assert Machine.state(m) == "held"
    assert record["origin"] == "orphaned"
    assert record["note"] == "no seat will take it"
    assert Machine.context(m)["holdOrigin"] == "orphaned"

    # RESUME from an orphaned-origin hold returns to orphaned, not active.
    {m, _} = send!(m, %{"type" => "RESUME"})
    assert Machine.state(m) == "orphaned"
  end

  test "TRANSFER is a recorded self-step that re-issues the lease to the new holder" do
    {m, _} =
      send!(Machine.new("g/n", "t", "owner-1"), %{"type" => "ACTIVATE", "holder" => "seat-a"})

    assert :refused = Machine.send(m, %{"type" => "TRANSFER", "reason" => "x"})
    assert :refused = Machine.send(m, %{"type" => "TRANSFER", "newHolder" => ""})

    {m, record} =
      send!(m, %{
        "type" => "TRANSFER",
        "newHolder" => "seat-b",
        "reason" => "continuation",
        "at" => "2026-12-30T01:00:00.000Z"
      })

    assert Machine.state(m) == "active"
    assert Machine.context(m)["holder"] == "seat-b"
    assert Machine.context(m)["transferredFrom"] == "seat-a"
    assert Machine.context(m)["transferReason"] == "continuation"
    assert Machine.context(m)["leaseExpiresAt"] == "2026-12-30T03:00:00.000Z"

    payload = Jason.decode!(record["note"])
    assert payload["holder"] == "seat-b"
    assert payload["oldHolder"] == "seat-a"
    assert payload["reason"] == "continuation"
  end

  test "REPARENT records the parent; STOP closes any live phase" do
    {m, _} =
      send!(Machine.new("g/n", "t", "owner-1"), %{"type" => "ACTIVATE", "parent" => "g/p"})

    assert Machine.context(m)["parent"] == "g/p"

    {m, _} = send!(m, %{"type" => "REPARENT", "newParent" => "g/q"})
    assert Machine.context(m)["parent"] == "g/q"
    assert Machine.state(m) == "active"

    {m, record} = send!(m, %{"type" => "STOP", "reason" => "reaped"})
    assert Machine.state(m) == "held"
    assert record["origin"] == "active"

    fresh = Machine.new("g/n2", "t", "owner-1")
    {fresh, record} = send!(fresh, %{"type" => "STOP", "reason" => "stale proposal"})
    assert Machine.state(fresh) == "held"
    assert record["origin"] == "proposed"

    # And a stopped proposal resumes to proposed — never to active
    # without an ACTIVATE (review F-4 on PR #418).
    {fresh, _} = send!(fresh, %{"type" => "RESUME"})
    assert Machine.state(fresh) == "proposed"
  end

  # ----------------------------------------------------------------
  # Lease surface over the Driver (mirror seam: no ledger in tests)

  test "heartbeat is holder-only, claim refuses duplication, transfer and expiry flow" do
    id = unique_id("verbs")
    mirror = recording_mirror()
    opts = [mirror: mirror]

    # `at` is the host's now, computed dynamically: the Driver
    # refuses lease-issuing events stamped in the future (review
    # F-42 on PR #418), so a hard-coded date would rot.
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    assert {:ok, _} =
             Driver.transition(
               id,
               %{
                 "type" => "ACTIVATE",
                 "holder" => "seat-a",
                 "leaseSlaSeconds" => 300,
                 "at" => now
               },
               opts
             )

    assert {:ok, _record} = Lease.heartbeat(id, "seat-a", opts)
    assert {:refused, why} = Lease.heartbeat(id, "seat-b", opts)
    assert why =~ "seat-a"

    assert {:ok, :held_by_claimant} = Lease.claim(id, "seat-a", opts)
    assert {:refused, {:duplicate_claim, status}} = Lease.claim(id, "seat-b", opts)
    assert status["holder"] == "seat-a"

    assert {:ok, _} = Lease.transfer(id, "seat-b", "continuation seat", opts)
    assert {:ok, machine} = Node.read(id)
    assert Lease.holder(machine) == "seat-b"
    assert {:refused, _} = Lease.transfer(id, "seat-b", "again", opts)

    # A second node whose lease genuinely lapsed (activated two
    # hours ago with a 60 s SLA, judged at the host's real now —
    # the Driver EXPIRE precheck takes no caller's word for the
    # time): EXPIRE orphans it, and ADOPT reseats it.
    id2 = unique_id("verbs-expired")
    two_hours_ago = DateTime.utc_now() |> DateTime.add(-7_200, :second) |> DateTime.to_iso8601()

    assert {:ok, _} =
             Driver.transition(
               id2,
               %{
                 "type" => "ACTIVATE",
                 "holder" => "seat-b",
                 "leaseSlaSeconds" => 60,
                 "at" => two_hours_ago
               },
               opts
             )

    assert {:ok, record} = Lease.expire(id2, opts)
    assert record["to"] == "orphaned"
    assert {:ok, machine} = Node.read(id2)
    assert Machine.state(machine) == "orphaned"

    assert {:adopt, status} = Lease.claim(id2, "seat-c", opts)
    assert status["last_holder"] == "seat-b"
    assert {:ok, _} = Lease.adopt(id2, "seat-c", opts)
    assert {:ok, machine} = Node.read(id2)
    assert Machine.state(machine) == "active"
    assert Lease.holder(machine) == "seat-c"

    # And a live lease cannot be expired by a forged future `at`:
    # the precheck judges the host's now (review F-27 on PR #418).
    assert {:refused, why} =
             Driver.transition(
               id,
               %{"type" => "EXPIRE", "at" => "2999-01-01T00:00:00.000Z"},
               opts
             )

    assert why =~ "has not lapsed"
  end

  test "expire leaves a live lease alone" do
    id = unique_id("live")
    mirror = recording_mirror()

    assert {:ok, _} =
             Driver.transition(
               id,
               %{"type" => "ACTIVATE", "holder" => "seat-a"},
               mirror: mirror
             )

    assert {:not_expired, status} = Lease.expire(id, mirror: mirror)
    assert status["expired"] == false
    assert status["holder"] == "seat-a"
  end

  # ----------------------------------------------------------------
  # Parent-close rule at the Driver

  test "a close over live children is refused until they are reparented" do
    parent = unique_id("parent")
    child = unique_id("child")
    mirror = recording_mirror()
    children = fn _parent -> {:ok, [child]} end
    opts = [mirror: mirror, children: children]

    assert {:ok, _} = Driver.transition(parent, %{"type" => "ACTIVATE"}, opts)

    assert {:ok, _} =
             Driver.transition(
               child,
               %{"type" => "ACTIVATE", "parent" => parent},
               mirror: mirror
             )

    # STOP (the reaper's close verb) is bound by the same rule.
    assert {:refused, why} = Driver.transition(parent, %{"type" => "STOP", "reason" => "x"}, opts)
    assert why =~ "live children"
    assert why =~ child

    # A LAND refused on evidence grounds reparents nothing: the
    # evidence check runs before the parent-close precheck (F-2).
    assert {:refused, evidence_why} =
             Driver.transition(
               parent,
               %{
                 "type" => "LAND",
                 "evidenceRef" => "ledger://receipts/x",
                 "reparentTo" => ""
               },
               opts
             )

    assert evidence_why =~ "evidence"
    assert {:ok, child_machine} = Node.read(child)
    assert Lease.parent(child_machine) == parent

    # With reparentTo named, the STOP reparents first, then closes.
    assert {:ok, record} =
             Driver.transition(
               parent,
               %{"type" => "STOP", "reason" => "done", "reparentTo" => ""},
               opts
             )

    assert record["to"] == "held"
    assert {:ok, child_machine} = Node.read(child)
    assert Lease.parent(child_machine) == nil
  end
end
