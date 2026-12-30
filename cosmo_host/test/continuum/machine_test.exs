defmodule CosmoHost.Continuum.MachineTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.Machine

  @node "test-graph/node-1"
  @ref "ledger://receipts/rcpt-test-1"

  defp fresh, do: Machine.new(@node, "Test node", "omega-host-w3-tests")

  defp send!(machine, event) do
    {:ok, machine, record} =
      Machine.send(machine, Map.put_new(event, "at", "2026-12-23T00:00:00.000Z"))

    {machine, record}
  end

  defp triples(machine) do
    Enum.map(Machine.history(machine), &[&1["from"], &1["to"], &1["event"]])
  end

  test "vocabulary is exactly the kernel's: seven states, eighteen events, machine 1.3.0" do
    assert Machine.states() == [
             "proposed",
             "active",
             "gated",
             "held",
             "landed",
             "orphaned",
             "dormant"
           ]

    assert length(Machine.events()) == 18
    assert Machine.version() == "1.3.0"
  end

  test "GATE records the whole gate (1.3.0): owner, expiry and subject ride the record" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})

    {m, record} =
      send!(m, %{
        "type" => "GATE",
        "question" => "ship it?",
        "gateOwner" => "ove",
        "gateExpiresAt" => "2026-12-31T00:00:00.000Z",
        "gateSubject" => "test-graph/subject-1"
      })

    context = Machine.context(m)
    assert context["gateQuestion"] == "ship it?"
    assert context["gateOwner"] == "ove"
    assert context["gateExpiresAt"] == "2026-12-31T00:00:00.000Z"
    assert context["gateSubject"] == "test-graph/subject-1"

    # The death conditions ride the row's note as JSON, so replay
    # reconstructs the whole gate from the row alone.
    payload = Jason.decode!(record["note"])
    assert payload["question"] == "ship it?"
    assert payload["gateOwner"] == "ove"
    assert payload["gateExpiresAt"] == "2026-12-31T00:00:00.000Z"
    assert payload["gateSubject"] == "test-graph/subject-1"

    # Answering the gate clears the whole record.
    {m, _} = send!(m, %{"type" => "GATE_APPROVE"})
    context = Machine.context(m)
    refute Map.has_key?(context, "gateQuestion")
    refute Map.has_key?(context, "gateOwner")
    refute Map.has_key?(context, "gateExpiresAt")
    refute Map.has_key?(context, "gateSubject")
  end

  test "a bare GATE keeps the pre-1.3.0 shape: plain question note, owner defaults to the node's" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, record} = send!(m, %{"type" => "GATE", "question" => "proceed?"})
    assert record["note"] == "proceed?"
    assert Machine.context(m)["gateOwner"] == "omega-host-w3-tests"
    refute Map.has_key?(Machine.context(m), "gateExpiresAt")
    refute Map.has_key?(Machine.context(m), "gateSubject")
  end

  test "DORMANT requires its claim: no wake condition or an unusable cadence is refused in the machine" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    assert :refused = Machine.send(m, %{"type" => "DORMANT"})
    assert :refused = Machine.send(m, %{"type" => "DORMANT", "wakeCondition" => ""})

    assert :refused =
             Machine.send(m, %{
               "type" => "DORMANT",
               "wakeCondition" => "the window opens",
               "checkinSeconds" => 0
             })

    assert :refused =
             Machine.send(m, %{
               "type" => "DORMANT",
               "wakeCondition" => "the window opens",
               "checkinSeconds" => "daily"
             })

    assert Machine.state(m) == "active"
    assert length(Machine.history(m)) == 1
  end

  test "dormancy from active: the claim is recorded, check-in renews it, WAKE returns to work" do
    {m, _} =
      send!(fresh(), %{
        "type" => "ACTIVATE",
        "holder" => "seat-a",
        "leaseSlaSeconds" => 600,
        "at" => "2026-12-23T00:00:00.000Z"
      })

    {m, record} =
      send!(m, %{
        "type" => "DORMANT",
        "wakeCondition" => "load window opens",
        "checkinSeconds" => 3600,
        "checkinMonitor" => "bw3-waiter-hook",
        "at" => "2026-12-23T01:00:00.000Z"
      })

    assert Machine.state(m) == "dormant"
    context = Machine.context(m)
    assert context["wakeCondition"] == "load window opens"
    assert context["checkinSeconds"] == 3600
    assert context["checkinMonitor"] == "bw3-waiter-hook"
    assert context["dormantOrigin"] == "active"
    assert context["dormantSince"] == "2026-12-23T01:00:00.000Z"
    assert context["nextCheckinAt"] == "2026-12-23T02:00:00.000Z"
    # The lease is suspended while dormant; the holder stays recorded.
    assert context["holder"] == "seat-a"
    refute Map.has_key?(context, "leaseExpiresAt")

    payload = Jason.decode!(record["note"])
    assert payload["wakeCondition"] == "load window opens"
    assert payload["checkinSeconds"] == 3600
    assert payload["checkinMonitor"] == "bw3-waiter-hook"

    {m, _} = send!(m, %{"type" => "CHECKIN", "at" => "2026-12-23T01:30:00.000Z"})
    assert Machine.state(m) == "dormant"
    assert Machine.context(m)["lastCheckinAt"] == "2026-12-23T01:30:00.000Z"
    assert Machine.context(m)["nextCheckinAt"] == "2026-12-23T02:30:00.000Z"
    # The dormancy origin survives check-ins: WAKE still knows its target.
    assert Machine.context(m)["dormantOrigin"] == "active"

    {m, _} = send!(m, %{"type" => "WAKE", "at" => "2026-12-23T01:45:00.000Z"})
    assert Machine.state(m) == "active"
    context = Machine.context(m)
    assert context["holder"] == "seat-a"
    assert context["leaseExpiresAt"] == "2026-12-23T01:55:00.000Z"
    refute Map.has_key?(context, "wakeCondition")
    refute Map.has_key?(context, "dormantOrigin")
  end

  test "dormancy from proposed wakes to proposed; a lapsed cadence orphans and drops the claim" do
    {m, _} =
      send!(fresh(), %{
        "type" => "DORMANT",
        "wakeCondition" => "the daily window",
        "at" => "2026-12-23T00:00:00.000Z"
      })

    assert Machine.state(m) == "dormant"
    assert Machine.context(m)["dormantOrigin"] == "proposed"
    # The default cadence is a day.
    assert Machine.context(m)["checkinSeconds"] == 86_400
    assert Machine.context(m)["nextCheckinAt"] == "2026-12-24T00:00:00.000Z"

    {m, _} = send!(m, %{"type" => "WAKE"})
    assert Machine.state(m) == "proposed"

    {m, _} =
      send!(m, %{
        "type" => "DORMANT",
        "wakeCondition" => "the daily window",
        "checkinSeconds" => 60,
        "at" => "2026-12-23T00:00:00.000Z"
      })

    {m, record} =
      send!(m, %{
        "type" => "EXPIRE",
        "reason" => "cadence lapsed",
        "at" => "2026-12-23T00:01:00.000Z"
      })

    assert Machine.state(m) == "orphaned"
    assert record["note"] == "cadence lapsed"
    refute Map.has_key?(Machine.context(m), "wakeCondition")
    refute Map.has_key?(Machine.context(m), "dormantOrigin")
  end

  test "a hold out of dormancy resumes to dormancy with the claim intact" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})

    {m, _} =
      send!(m, %{
        "type" => "DORMANT",
        "wakeCondition" => "paper-run window",
        "checkinSeconds" => 7200,
        "at" => "2026-12-23T00:00:00.000Z"
      })

    {m, hold} = send!(m, %{"type" => "HOLD", "reason" => "operator pause"})
    assert hold["origin"] == "dormant"
    assert Machine.context(m)["holdOrigin"] == "dormant"

    {m, _} = send!(m, %{"type" => "RESUME"})
    assert Machine.state(m) == "dormant"
    assert Machine.context(m)["wakeCondition"] == "paper-run window"
    assert Machine.context(m)["checkinSeconds"] == 7200

    # And the wake after the hold still returns to the phase it slept from.
    {m, _} = send!(m, %{"type" => "WAKE"})
    assert Machine.state(m) == "active"
  end

  test "gate, approve, land — with the kernel record shapes" do
    {m, r1} = send!(fresh(), %{"type" => "ACTIVATE"})

    assert r1 == %{
             "from" => "proposed",
             "to" => "active",
             "event" => "ACTIVATE",
             "at" => "2026-12-23T00:00:00.000Z"
           }

    {m, r2} = send!(m, %{"type" => "GATE", "question" => "proceed?"})
    assert r2["note"] == "proceed?"
    assert m["context"]["gateQuestion"] == "proceed?"

    {m, r3} = send!(m, %{"type" => "GATE_APPROVE", "note" => "yes"})
    assert r3["note"] == "yes"
    refute Map.has_key?(m["context"], "gateQuestion")

    {m, r4} = send!(m, %{"type" => "LAND", "evidenceRef" => @ref})
    assert r4["note"] == @ref
    assert Machine.state(m) == "landed"
    assert m["context"]["evidenceRef"] == @ref
    assert length(Machine.history(m)) == 4
  end

  test "LAND is evidence-guarded in the machine: empty or missing ref is refused" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    assert :refused = Machine.send(m, %{"type" => "LAND", "evidenceRef" => ""})
    assert :refused = Machine.send(m, %{"type" => "LAND"})
    assert Machine.state(m) == "active"
    assert length(Machine.history(m)) == 1
  end

  test "landed is final: every event is refused and history does not grow" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "LAND", "evidenceRef" => @ref})

    for event <- [
          %{"type" => "ACTIVATE"},
          %{"type" => "RESUME"},
          %{"type" => "HOLD", "reason" => "x"},
          %{"type" => "REPROPOSE"},
          %{"type" => "LAND", "evidenceRef" => @ref}
        ] do
      assert :refused = Machine.send(m, event)
    end

    assert length(Machine.history(m)) == 2
  end

  test "hold from gated records origin gated, preserves the question, RESUME returns to the gate" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "GATE", "question" => "ship it?"})
    {m, hold} = send!(m, %{"type" => "HOLD", "reason" => "waiting on review"})

    assert hold["origin"] == "gated"
    assert hold["from"] == "gated"
    assert m["context"]["holdOrigin"] == "gated"
    assert m["context"]["gateQuestion"] == "ship it?"

    {m, resume} = send!(m, %{"type" => "RESUME"})
    assert resume["to"] == "gated"
    assert Machine.state(m) == "gated"
    assert m["context"]["gateQuestion"] == "ship it?"
    refute Map.has_key?(m["context"], "holdOrigin")
    refute Map.has_key?(m["context"], "holdReason")
  end

  test "hold from active resumes to active" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, hold} = send!(m, %{"type" => "BLOCK", "reason" => "dependency down"})
    assert hold["origin"] == "active"
    assert hold["event"] == "BLOCK"
    assert Machine.state(m) == "held"

    {m, resume} = send!(m, %{"type" => "RESUME"})
    assert resume["to"] == "active"
    assert Machine.state(m) == "active"
  end

  test "blocked is never terminal: a BLOCKed node resumes and can still LAND" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "BLOCK", "reason" => "kit block"})
    {m, _} = send!(m, %{"type" => "RESUME"})
    {m, _} = send!(m, %{"type" => "LAND", "evidenceRef" => @ref})
    assert Machine.state(m) == "landed"
  end

  test "gate-reject + repropose: held with origin gated, back to proposed, re-activate and land" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "GATE", "question" => "ok?"})
    {m, reject} = send!(m, %{"type" => "GATE_REJECT", "reason" => "not yet"})
    assert reject["origin"] == "gated"
    assert Machine.state(m) == "held"
    # The gate was answered by the reject: the question is cleared
    # (kernel machine recordGateReject), the reason is the hold reason.
    refute Map.has_key?(m["context"], "gateQuestion")
    assert m["context"]["holdReason"] == "not yet"

    {m, repropose} = send!(m, %{"type" => "REPROPOSE", "note" => "re-scope"})
    assert repropose["from"] == "held"
    assert repropose["to"] == "proposed"
    assert repropose["note"] == "re-scope"
    assert Machine.state(m) == "proposed"

    {m, _} = send!(m, %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "LAND", "evidenceRef" => @ref})
    assert Machine.state(m) == "landed"

    assert triples(m) == [
             ["proposed", "active", "ACTIVATE"],
             ["active", "gated", "GATE"],
             ["gated", "held", "GATE_REJECT"],
             ["held", "proposed", "REPROPOSE"],
             ["proposed", "active", "ACTIVATE"],
             ["active", "landed", "LAND"]
           ]
  end

  test "illegal transitions are refused with no history growth" do
    m = fresh()
    assert :refused = Machine.send(m, %{"type" => "RESUME"})
    assert :refused = Machine.send(m, %{"type" => "GATE", "question" => "q"})
    assert :refused = Machine.send(m, %{"type" => "LAND", "evidenceRef" => @ref})
    assert :refused = Machine.send(m, %{"type" => "HOLD", "reason" => "r"})
    assert Machine.history(m) == []
  end

  test "REPROPOSE is the only backward edge: active/gated cannot repropose" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    assert :refused = Machine.send(m, %{"type" => "REPROPOSE"})
    {m, _} = send!(m, %{"type" => "GATE", "question" => "q"})
    assert :refused = Machine.send(m, %{"type" => "REPROPOSE"})
  end

  test "persisted snapshot has exactly the XState shape and round-trips" do
    {m, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    {m, _} = send!(m, %{"type" => "GATE", "question" => "q?"})

    snap = Machine.persisted_snapshot(m)
    assert Enum.sort(Map.keys(snap)) == ["children", "context", "historyValue", "status", "value"]
    assert snap["status"] == "active"
    assert snap["value"] == "gated"
    assert snap["historyValue"] == %{}
    assert snap["children"] == %{}

    restored = Machine.from_persisted_snapshot(Jason.decode!(Jason.encode!(snap)))
    assert restored == m

    {landed, _} = send!(m, %{"type" => "GATE_APPROVE"})
    {landed, _} = send!(landed, %{"type" => "LAND", "evidenceRef" => @ref})
    assert Machine.persisted_snapshot(landed)["status"] == "done"
  end

  test "equivalence: the kernel-proof node-a history replays identically" do
    # The estate kernel's own proof graph (ledger, kernel-proof/node-a):
    # ACTIVATE, GATE, GATE_APPROVE, HOLD from active, RESUME, LAND.
    events = [
      %{"type" => "ACTIVATE"},
      %{"type" => "GATE", "question" => "Node A: proceed to landing?"},
      %{"type" => "GATE_APPROVE", "note" => "approved in the proof run"},
      %{"type" => "HOLD", "reason" => "waiting on a dependency that then cleared"},
      %{"type" => "RESUME"},
      %{"type" => "LAND", "evidenceRef" => "ledger://receipts/rcpt-kernel-proof-a"}
    ]

    m =
      Enum.reduce(events, Machine.new("kernel-proof/node-a", "Node A", "test"), fn event,
                                                                                   machine ->
        {:ok, machine, _record} = Machine.send(machine, event)
        machine
      end)

    assert triples(m) == [
             ["proposed", "active", "ACTIVATE"],
             ["active", "gated", "GATE"],
             ["gated", "active", "GATE_APPROVE"],
             ["active", "held", "HOLD"],
             ["held", "active", "RESUME"],
             ["active", "landed", "LAND"]
           ]

    hold = Enum.at(Machine.history(m), 3)
    assert hold["origin"] == "active"
    assert Machine.state(m) == "landed"
  end
end
