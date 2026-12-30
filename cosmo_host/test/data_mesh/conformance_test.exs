defmodule CosmoHost.DataMesh.ConformanceTest do
  @moduledoc """
  Kernel conformance K1–K8 + K10, scoped to the `data-mesh/` graph
  prefix (design §6; census §7.2 — production-wide parity is not
  W3's to claim while the production reconciler reports divergence,
  and K9 flow parity is provable only at landing: the test env runs
  the plane disabled, census §7.3).

  Every claim is exercised on mesh machines / mesh node ids through
  the kernel machine the host already ships — the mesh adds no
  state, no event, and no kernel change, which is itself K1's claim.
  K11 (outcome-typed LAND) is covered in `certifier_test.exs` and
  the Learning suite's `k11_test.exs`.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.Machine
  alias CosmoHost.DataMesh
  alias CosmoHost.DataMesh.Certifier

  @node "data-mesh/orders/release-events-v1"
  @at "2026-12-24T00:00:00.000Z"

  defp fresh(node \\ @node),
    do: Machine.new(node, "release: release-events-v1", "mesh-conformance")

  defp send!(machine, event) do
    {:ok, machine, record} = Machine.send(machine, Map.put_new(event, "at", @at))
    {machine, record}
  end

  defp active(node \\ @node) do
    {m, _} = send!(fresh(node), %{"type" => "ACTIVATE"})
    m
  end

  defp landed(node \\ @node) do
    {m, _} =
      send!(active(node), %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-k"})

    m
  end

  # A lifecycle that touches as much of the vocabulary as one node
  # legally can, for the closure + replay claims.
  defp rich_lifecycle do
    events = [
      %{"type" => "ACTIVATE"},
      %{"type" => "GATE", "question" => "accept?"},
      %{"type" => "HOLD", "reason" => "waiting on upstream"},
      %{"type" => "RESUME"},
      %{"type" => "GATE_APPROVE", "note" => "yes"},
      %{"type" => "BLOCK", "reason" => "source unavailable"},
      %{"type" => "RESUME"},
      %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-k"}
    ]

    {:ok, machine, records} =
      DataMesh.drive_machine(@node, "release: release-events-v1", "mesh-conformance", events)

    {machine, records}
  end

  # ----------------------------------------------------------------
  # K1 — vocabulary closure

  test "K1: the mesh lifecycle uses only the kernel's seven states and eighteen events" do
    assert Machine.states() ==
             ["proposed", "active", "gated", "held", "landed", "orphaned", "dormant"]

    assert length(Machine.events()) == 18

    {machine, records} = rich_lifecycle()
    states_used = Enum.uniq(Enum.flat_map(records, &[&1["from"], &1["to"]]))
    events_used = Enum.uniq(Enum.map(records, & &1["event"]))

    assert states_used -- Machine.states() == []
    assert events_used -- Machine.events() == []
    assert Machine.state(machine) == "landed"
    # The mesh's own vocabulary is node types, not states or events.
    assert DataMesh.node_types() == ~w(product dataset schema contract release)
  end

  # ----------------------------------------------------------------
  # K2 — append-only

  test "K2: history only ever grows by appending exactly one record; refusals append nothing" do
    {m1, _} = send!(fresh(), %{"type" => "ACTIVATE"})
    h1 = Machine.history(m1)

    {m2, record} = send!(m1, %{"type" => "GATE", "question" => "q?"})
    h2 = Machine.history(m2)
    assert length(h2) == length(h1) + 1
    assert Enum.take(h2, length(h1)) == h1
    assert List.last(h2) == record

    assert :refused = Machine.send(m2, %{"type" => "ACTIVATE"})
    assert Machine.history(m2) == h2
  end

  # ----------------------------------------------------------------
  # K3 — LAND evidence guard (existence layers; K11 layer in the
  # certifier tests)

  test "K3: no-ref refused, fabricated-ref refused, real-ref lands" do
    m = active()
    resolving = [resolve_fun: fn _ref -> {:ok, "mesh-cert-k"} end, policy_fun: fn _ -> nil end]

    assert {:refused, "empty evidence ref", ^m} = Certifier.land(m, "", resolving)
    assert {:refused, "empty evidence ref", ^m} = Certifier.land(m, nil, resolving)

    assert {:refused, "evidence ref does not resolve", ^m} =
             Certifier.land(m, "ledger://receipts/fabricated",
               resolve_fun: fn _ -> :unresolvable end
             )

    # F-1: a bare resolving receipt with no bound outcome refuses on
    # a mesh release even when the graph policy is nil.
    assert {:refused, _, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-k", resolving)
    assert Machine.state(m) == "active"
  end

  # ----------------------------------------------------------------
  # K4 — hold origin + resume

  test "K4: RESUME returns to the recorded origin only — active, or back to the open gate" do
    {m, _} = send!(active(), %{"type" => "HOLD", "reason" => "upstream"})
    assert m["context"]["holdOrigin"] == "active"
    {m, _} = send!(m, %{"type" => "RESUME"})
    assert Machine.state(m) == "active"
    refute Map.has_key?(m["context"], "holdOrigin")

    {g, _} = send!(active(), %{"type" => "GATE", "question" => "ship?"})
    {g, hold} = send!(g, %{"type" => "HOLD", "reason" => "waiting"})
    assert hold["origin"] == "gated"
    {g, _} = send!(g, %{"type" => "RESUME"})
    assert Machine.state(g) == "gated"
    assert g["context"]["gateQuestion"] == "ship?"
  end

  # ----------------------------------------------------------------
  # K5 — blocked is never terminal

  test "K5: BLOCK holds (never terminates) from active and gated; the node lives on" do
    {m, block} = send!(active(), %{"type" => "BLOCK", "reason" => "quality checks cannot run"})
    assert Machine.state(m) == "held"
    assert block["origin"] == "active"
    {m, _} = send!(m, %{"type" => "RESUME"})
    {m, _} = send!(m, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-k"})
    assert Machine.state(m) == "landed"

    {g, _} = send!(active(), %{"type" => "GATE", "question" => "ship?"})
    {g, block} = send!(g, %{"type" => "BLOCK", "reason" => "upstream product held"})
    assert block["origin"] == "gated"
    {g, _} = send!(g, %{"type" => "RESUME"})
    assert Machine.state(g) == "gated"
  end

  # ----------------------------------------------------------------
  # K6 — gate-reject + repropose

  test "K6: GATE_REJECT holds with origin gated; REPROPOSE is the only backward edge" do
    {g, _} = send!(active(), %{"type" => "GATE", "question" => "breaking change?"})
    {g, reject} = send!(g, %{"type" => "GATE_REJECT", "reason" => "refused"})
    assert Machine.state(g) == "held"
    assert reject["origin"] == "gated"
    refute Map.has_key?(g["context"], "gateQuestion")

    # From the gate-reject hold, RESUME returns to the (answered)
    # gate's state per the kernel; REPROPOSE re-scopes instead.
    {g, _} = send!(g, %{"type" => "REPROPOSE", "note" => "split the dataset"})
    assert Machine.state(g) == "proposed"
    {g, _} = send!(g, %{"type" => "ACTIVATE"})
    assert Machine.state(g) == "active"

    # REPROPOSE is refused from every non-held state.
    assert :refused = Machine.send(active(), %{"type" => "REPROPOSE"})
    assert :refused = Machine.send(fresh(), %{"type" => "REPROPOSE"})
    assert :refused = Machine.send(landed(), %{"type" => "REPROPOSE"})
  end

  # ----------------------------------------------------------------
  # K7 — landed is final

  test "K7: landed is the only terminal state — every event refused, history frozen" do
    m = landed()
    history = Machine.history(m)

    for event <- Machine.events() do
      payload =
        %{"type" => event, "at" => @at}
        |> Map.merge(%{
          "evidenceRef" => "ledger://receipts/other",
          "reason" => "x",
          "question" => "x"
        })

      assert :refused = Machine.send(m, payload),
             "expected #{event} to be refused on a landed node"
    end

    assert Machine.history(m) == history
    assert Machine.state(m) == "landed"
  end

  # ----------------------------------------------------------------
  # K8 — snapshot restore

  test "K8: a persisted snapshot restores state, context and history, and the node continues" do
    {g, _} = send!(active(), %{"type" => "GATE", "question" => "ship?"})
    snapshot = Machine.persisted_snapshot(g)

    assert snapshot["status"] == "active"
    assert snapshot["value"] == "gated"

    assert Enum.sort(Map.keys(snapshot)) == [
             "children",
             "context",
             "historyValue",
             "status",
             "value"
           ]

    restored = Machine.from_persisted_snapshot(snapshot)
    assert restored == g

    {restored, _} = send!(restored, %{"type" => "GATE_APPROVE", "note" => "yes"})
    assert Machine.state(restored) == "active"
    assert length(Machine.history(restored)) == 3
  end

  test "K8: a landed node's snapshot reports the done status and restores as landed" do
    snapshot = Machine.persisted_snapshot(landed())
    assert snapshot["status"] == "done"
    assert snapshot["value"] == "landed"
    assert Machine.state(Machine.from_persisted_snapshot(snapshot)) == "landed"
  end

  # ----------------------------------------------------------------
  # K10 — replay equivalence (K9 flow parity is a landing-time
  # proof: the test env runs the plane disabled)

  test "K10: replaying the recorded events onto a fresh machine reproduces state and history" do
    {machine, records} = rich_lifecycle()

    events =
      Enum.map(records, fn record ->
        base = %{"type" => record["event"], "at" => record["at"]}

        cond do
          record["event"] == "LAND" ->
            Map.put(base, "evidenceRef", record["note"])

          record["event"] == "GATE" ->
            Map.put(base, "question", record["note"])

          record["event"] in ["HOLD", "BLOCK", "GATE_REJECT"] ->
            Map.put(base, "reason", record["note"])

          record["event"] in ["GATE_APPROVE", "REPROPOSE"] ->
            Map.put(base, "note", record["note"])

          true ->
            base
        end
      end)

    assert {:ok, replayed, replayed_records} =
             DataMesh.drive_machine(
               @node,
               "release: release-events-v1",
               "mesh-conformance",
               events
             )

    assert Machine.state(replayed) == Machine.state(machine)
    assert replayed_records == records
    assert Machine.history(replayed) == Machine.history(machine)
  end
end
