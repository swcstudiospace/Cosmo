defmodule CosmoHost.HarnessTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Harness

  # The ledger is disabled in the test env (config/test.exs): these
  # tests pin the harness's refusal logic that must hold before any
  # ledger write is attempted — the two-layer LAND guard's layer 1,
  # and the operator-principal gate on steer operations.

  test "land with an empty evidence ref is refused (layer 1 of the guard)" do
    assert {:refused, why} = Harness.land("graph/node", "")
    assert why =~ "empty evidence ref"
    assert {:refused, _} = Harness.land("graph/node", nil)
  end

  test "steer operations refuse a consumer principal" do
    assert {:refused, why} = Harness.activate("graph/node", principal: "consumer")
    assert why =~ "operator only"
    assert {:refused, _} = Harness.hold("graph/node", "reason", principal: "consumer")

    assert {:refused, _} =
             Harness.land("graph/node", "ledger://receipts/x", principal: "consumer")

    assert {:refused, _} = Harness.gate("graph/node", "q?", principal: "consumer")
    assert {:refused, _} = Harness.steer_intent("graph/node", "intent", principal: "consumer")
  end

  test "missing or malformed ids and decisions are errors, not crashes" do
    assert {:error, _} = Harness.activate(nil)
    assert {:error, _} = Harness.gate("", "q?")
    assert {:error, _} = Harness.propose(nil, "node", "t", "o")
    assert {:error, _} = Harness.propose("graph", "a node", "t", "o")
    assert {:error, _} = Harness.propose("graph\n", "node", "t", "o")
    assert {:error, _} = Harness.propose("a/b", "node", "t", "o")
    assert {:error, _} = Harness.propose("graph", "a/b", "t", "o")
    assert {:error, _} = Harness.propose("graph", "a.b", "t", "o")
    assert {:error, _} = Harness.answer_gate("graph/node", "maybe")

    for id <- ["/node", "graph/", "graph//node"] do
      refute CosmoHost.Continuum.valid_id?(id)
    end

    assert {:error, :invalid_node_id} =
             CosmoHost.Continuum.Driver.transition(nil, %{"type" => "ACTIVATE"})

    assert {:error, _} = CosmoHost.Continuum.Driver.drive(%{"nodes" => []})
  end

  test "the seam version and vocabulary are the kernel's" do
    assert Harness.seam_version() == "omega-host-harness/1.0.0"
    health = Harness.health()
    assert health["binding"] == "kernel-ledger"
    assert health["kernel"] == "1.0.0"
    assert health["phase_machine"] == "1.1.0"
  end
end
