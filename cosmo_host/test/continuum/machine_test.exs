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

  test "vocabulary is exactly the kernel's: six states, fifteen events, machine 1.2.0" do
    assert Machine.states() == ["proposed", "active", "gated", "held", "landed", "orphaned"]
    assert length(Machine.events()) == 15
    assert Machine.version() == "1.2.0"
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
