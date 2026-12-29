defmodule CosmoHost.Continuum.StatesTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.States

  # The kernel correspondence cases are the contract: the host twin
  # answers them exactly as the proved kernel does.
  @cases Path.expand("../../../kernel/conformance/cases/states.jsonl", __DIR__)

  defp hex(bin), do: Base.encode16(bin, case: :lower)
  defp unhex(hex), do: Base.decode16!(hex, case: :mixed)

  test "kernel correspondence: states.jsonl replays green against the host twin" do
    cases =
      @cases
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert cases != []

    for %{"function" => function, "inputs" => inputs, "expected" => expected} = case <- cases do
      actual =
        case function do
          "resolve" ->
            [a, b, position_a, position_b] = inputs
            States.resolve(unhex(a), unhex(b), position_a, position_b)

          "supersedes" ->
            [position_a, position_b] = inputs
            States.supersedes(position_a, position_b)
        end

      assert actual == expected,
             "case #{case["id"]}: expected #{inspect(expected)}, got #{inspect(actual)}"
    end
  end

  test "commitments_equal is exact 32-byte equality, never a prefix or a coercion" do
    a = :crypto.hash(:sha256, "a")
    assert States.commitments_equal(a, a)
    refute States.commitments_equal(a, :crypto.hash(:sha256, "b"))
    refute States.commitments_equal(a, binary_part(a, 0, 31))
    refute States.commitments_equal("not-a-hash", "not-a-hash")
  end

  test "commitment is the sha256 of the canonical content bytes" do
    content = %{"status" => "idle", "value" => "proposed"}
    bytes = States.content_bytes(content)
    assert States.commitment(bytes) == :crypto.hash(:sha256, bytes)
    assert States.commitment_hex(bytes) == hex(States.commitment(bytes))
  end

  # -- take/2 and read_back/2 over an injected record view ---------

  @node "states-test/node"

  defp content(value \\ "gated") do
    %{
      "status" => "idle",
      "value" => value,
      "historyValue" => ["proposed", "active", value],
      "context" => %{},
      "children" => %{}
    }
  end

  defp transitions(last_to \\ "gated") do
    [
      %{
        "seq" => 1,
        "event" => "ACTIVATE",
        "from" => "proposed",
        "to" => "active",
        "origin" => "test",
        "evidence_ref" => "ledger://receipts/r-act",
        "at" => "t1",
        "note" => ""
      },
      %{
        "seq" => 2,
        "event" => "GATE",
        "from" => "active",
        "to" => last_to,
        "origin" => "test",
        "evidence_ref" => "ledger://receipts/r-gate",
        "at" => "t2",
        "note" => "q?"
      }
    ]
  end

  defp ledger(overrides \\ %{}) do
    Map.merge(
      %{
        snapshot_bytes: fn _node -> {:ok, Jason.encode!(content())} end,
        transitions: fn _node -> {:ok, transitions()} end,
        lookup_evidence: fn
          "ledger://receipts/" <> id -> {:ok, id}
          _other -> :unresolvable
        end
      },
      overrides
    )
  end

  test "take assembles the artefact from snapshot + transitions and derives provenance" do
    assert {:ok, artefact} = States.take(@node, ledger: ledger())
    assert artefact["subject"] == @node
    assert artefact["position"] == %{"graph" => "states-test", "seq" => 2}
    assert artefact["phase"] == "gated"
    assert artefact["commitment"] == States.commitment_hex(States.content_bytes(content()))
    assert artefact["provenance"]["transition_refs"] == ["#{@node}@1", "#{@node}@2"]

    assert artefact["provenance"]["receipt_refs"] == [
             "ledger://receipts/r-act",
             "ledger://receipts/r-gate"
           ]

    assert artefact["provenance"]["taken_by"] == "cosmo-host"
  end

  test "take refuses with no snapshot, no transitions, and undecodable bytes" do
    assert {:error, {:refused, :no_snapshot}} =
             States.take(@node, ledger: ledger(%{snapshot_bytes: fn _ -> :none end}))

    # A NULL snapshot column reads as {:ok, nil}: the same
    # refusal, never a decode raise on nil.
    assert {:error, {:refused, :no_snapshot}} =
             States.take(@node, ledger: ledger(%{snapshot_bytes: fn _ -> {:ok, nil} end}))

    assert {:error, {:refused, :no_transitions}} =
             States.take(@node, ledger: ledger(%{transitions: fn _ -> {:ok, []} end}))

    assert {:error, {:refused, :undecodable_snapshot}} =
             States.take(@node, ledger: ledger(%{snapshot_bytes: fn _ -> {:ok, "not json"} end}))
  end

  test "take refuses snapshot bytes the content cannot reproduce (commitment not recomputable)" do
    spaced =
      "{ \"children\": {}, \"context\": {}, \"historyValue\": [\"proposed\", \"active\", \"gated\"], \"status\": \"idle\", \"value\": \"gated\" }"

    assert {:error, {:refused, :snapshot_bytes_not_reproducible}} =
             States.take(@node, ledger: ledger(%{snapshot_bytes: fn _ -> {:ok, spaced} end}))
  end

  test "take surfaces a phase disagreement as a provenance defect, never a silent pick" do
    assert {:error, {:provenance_defect, detail}} =
             States.take(@node,
               ledger: ledger(%{transitions: fn _ -> {:ok, transitions("active")} end})
             )

    assert detail["seq"] == 2
    assert detail["record_phase"] == "active"
    assert detail["snapshot_phase"] == "gated"
  end

  test "read_back passes all three legs on a faithful artefact" do
    {:ok, artefact} = States.take(@node, ledger: ledger())
    assert {:ok, report} = States.read_back(artefact, ledger: ledger())
    assert report["position_resolves"]
    assert report["receipts_resolve"]
    assert report["commitment_matches"]
  end

  test "read_back names the failing leg: unresolvable receipt, moved position, wrong commitment" do
    {:ok, artefact} = States.take(@node, ledger: ledger())

    unresolvable = ledger(%{lookup_evidence: fn _ -> :unresolvable end})
    assert {:error, {:refused, report}} = States.read_back(artefact, ledger: unresolvable)
    refute report["receipts_resolve"]

    moved = ledger(%{transitions: fn _ -> {:ok, transitions("active")} end})
    assert {:error, {:refused, report}} = States.read_back(artefact, ledger: moved)
    refute report["position_resolves"]

    tampered = Map.put(artefact, "commitment", :crypto.hash(:sha256, "other"))
    assert {:error, {:refused, report}} = States.read_back(tampered, ledger: ledger())
    refute report["commitment_matches"]
  end

  test "read_back refuses a position naming another graph (position leg binds the graph)" do
    {:ok, artefact} = States.take(@node, ledger: ledger())

    forged =
      Map.update!(artefact, "position", fn position ->
        Map.put(position, "graph", "someone-else")
      end)

    assert {:error, {:refused, report}} = States.read_back(forged, ledger: ledger())
    refute report["position_resolves"]
  end

  test "read_back refuses forged content carrying a self-consistent forged commitment at the latest position" do
    {:ok, artefact} = States.take(@node, ledger: ledger())

    forged_content = Map.put(content(), "value", "landed")

    forged = %{
      artefact
      | "content" => forged_content,
        "commitment" => States.commitment_hex(States.content_bytes(forged_content))
    }

    assert {:error, {:refused, report}} = States.read_back(forged, ledger: ledger())
    assert report["commitment_matches"]
    assert report["snapshot_matches"] == false
  end

  test "read_back at an older position leaves the snapshot leg inapplicable (nil) and can still accept" do
    early_content = %{
      "status" => "idle",
      "value" => "active",
      "historyValue" => ["proposed", "active"],
      "children" => %{},
      "context" => %{}
    }

    early_ledger =
      ledger(%{
        snapshot_bytes: fn _ -> {:ok, Jason.encode!(early_content)} end,
        transitions: fn _ -> {:ok, Enum.take(transitions(), 1)} end
      })

    {:ok, early} = States.take(@node, ledger: early_ledger)
    assert {:ok, report} = States.read_back(early, ledger: ledger())
    assert report["snapshot_matches"] == nil
    assert report["accepted"]
  end

  test "read_back refuses content that cannot be canonically encoded, never raises" do
    {:ok, artefact} = States.take(@node, ledger: ledger())
    unencodable = Map.put(artefact, "content", %{"value" => {:not, :json}})

    assert {:error, {:refused, report}} = States.read_back(unencodable, ledger: ledger())
    refute report["commitment_matches"]
  end

  test "read_back refuses a malformed state as such, never raises" do
    assert {:error, {:refused, :malformed_state}} = States.read_back(%{"subject" => @node})
    assert {:error, {:refused, :malformed_state}} = States.read_back(%{})
    assert {:error, {:refused, :malformed_state}} = States.read_back("not a state")

    # Receipt refs that are not binaries are malformed too — the
    # lookup leg must never be handed a value it cannot carry.
    {:ok, artefact} = States.take(@node, ledger: ledger())

    bad_refs =
      Map.update!(artefact, "provenance", fn provenance ->
        Map.put(provenance, "receipt_refs", [123])
      end)

    assert {:error, {:refused, :malformed_state}} = States.read_back(bad_refs, ledger: ledger())
  end

  test "relation: equal, supersedes either way, provenance defect, unrelated" do
    {:ok, a} = States.take(@node, ledger: ledger())
    assert States.relation(a, a) == :equal

    later =
      Map.merge(a, %{
        "position" => %{"graph" => "states-test", "seq" => 5},
        "commitment" => :crypto.hash(:sha256, "later")
      })

    assert States.relation(later, a) == {:supersedes, :a}
    assert States.relation(a, later) == {:supersedes, :b}

    rival = Map.put(a, "commitment", :crypto.hash(:sha256, "rival"))
    assert {:error, {:provenance_defect, _}} = States.relation(a, rival)

    other = Map.put(a, "subject", "states-test/other")
    assert States.relation(a, other) == :unrelated
  end
end
