defmodule OmegaHost.Cognitiveos.TestVectorTest do
  @moduledoc """
  The normative §10 test vector: the twin must reproduce the SPEC's
  printed weights, canonical bytes and hashes number-for-number and
  byte-for-byte — snapshot weights after each batch
  (510204082/244897959/244897959 then
  454545455/109090909/436363636), the §10.5 measures
  (C=454545455, H_micro=875610, Neff_micro=2445432), the §10.6 gate
  emergence at seq 4, and the §10.7 readout (beta).
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Cognitiveos.{Canonical, Kernel, Store}

  @cut1 [["g/n", 1]]
  @cut2 [["g/n", 2]]
  @cut3 [["g/n", 3]]

  @snap0 ~S([{"branch_id":"g/n#s1/gate-review","weight":500000000},{"branch_id":"g/n#s1/hold-rework","weight":300000000},{"branch_id":"g/n#s1/land-direct","weight":200000000}])
  @snap0_hash "sha256:ffefd3ce7d362dfc78f2c89d963e7adad86cd58e65e2f3889c156a1c22ea33cf"
  @snap1 ~S([{"branch_id":"g/n#s1/gate-review","weight":510204082},{"branch_id":"g/n#s1/hold-rework","weight":244897959},{"branch_id":"g/n#s1/land-direct","weight":244897959}])
  @snap1_hash "sha256:5bea920dfec1c68089e17dbf4e66705768316d6e82d2e920f018f949760904eb"
  @snap2 ~S([{"branch_id":"g/n#s1/gate-review","weight":454545455},{"branch_id":"g/n#s1/hold-rework","weight":109090909},{"branch_id":"g/n#s1/land-direct","weight":436363636}])
  @snap2_hash "sha256:6826516b8ada77edaeadf518aa933a88d686e07712689ad735a43d6f23baf5cc"
  @batch1 ~S([{"evidence_id":"ev/receipt-beta","factor":{"den":4,"num":5},"kind":"receipt","note":null,"provenance":{"hash":"sha256:a089c15c60279d89ddcb60267363f0ecfa6b5ad17a078e128ffb820c30080807","id":"receipt-beta","kind":"receipt"},"target_branch_id":"g/n#s1/gate-review"},{"evidence_id":"ev/receipt-alpha","factor":{"den":2,"num":3},"kind":"receipt","note":null,"provenance":{"hash":"sha256:c695d1a2aa79c7201fe6490502a0ad8b1a054677f44695f43cf4fa12e2b4ffab","id":"receipt-alpha","kind":"receipt"},"target_branch_id":"g/n#s1/land-direct"}])
  @batch1_hash "sha256:d39959a886eb2043dfdd993626890676c664552bb5bd1dc37044e98b59b6f465"
  @batch2 ~S([{"evidence_id":"ev/artefact-gamma","factor":{"den":2,"num":1},"kind":"artefact","note":null,"provenance":{"hash":"sha256:953ace602976e40826e9999e7774e8e962e520f6b5bd27275380ea9398bddccc","id":"artefact-gamma","kind":"artefact"},"target_branch_id":"g/n#s1/hold-rework"},{"evidence_id":"ev/receipt-delta","factor":{"den":1,"num":2},"kind":"receipt","note":null,"provenance":{"hash":"sha256:f30156956ba5750d71c3db16029dda0acd65e475c3970ebb61699ac430434216","id":"receipt-delta","kind":"receipt"},"target_branch_id":"g/n#s1/land-direct"}])
  @batch2_hash "sha256:21ac1eaa581d75a763c393ba4e9ae7f68929314e73c06387e502bd0654d32989"
  @emergence ~S({"decision_trace":[{"branch_id":"g/n#s1/gate-review","entry_kind":"emerged","reason":"argmax","weight_at_emergence":454545455},{"branch_id":"g/n#s1/hold-rework","entry_kind":"not_emerged","reason":"argmax was branch g/n#s1/gate-review","weight_at_emergence":109090909},{"branch_id":"g/n#s1/land-direct","entry_kind":"not_emerged","reason":"argmax was branch g/n#s1/gate-review","weight_at_emergence":436363636}],"emerged_branch_id":"g/n#s1/gate-review","emerged_state":"gated","emergence_id":"g/n@4:emerge:gate","emergence_receipt_id":"cog-emergence-receipt-0001","evidence_ref":null,"graph_id":"g","kind":"gate","node_id":"g/n","question":"Proceed to landing?","spacetime_assembly_id":null,"spacetime_collapse_id":null,"superposition_id":"g/n#s1","transition_seq":4,"weights_at_emergence":[{"branch_id":"g/n#s1/gate-review","weight":454545455},{"branch_id":"g/n#s1/hold-rework","weight":109090909},{"branch_id":"g/n#s1/land-direct","weight":436363636}]})
  @emergence_hash "sha256:69ab90fca76ad5faf028c9989832c4ce789cd015d30b4cfdd104ae3aaf830524"

  defp specs do
    [
      %{
        "slug" => "gate-review",
        "candidate_state" => "gated",
        "label" => "Gate review path",
        "seed_weight" => 5
      },
      %{
        "slug" => "hold-rework",
        "candidate_state" => "held",
        "label" => "Hold for rework",
        "seed_weight" => 3
      },
      %{
        "slug" => "land-direct",
        "candidate_state" => "landed",
        "label" => "Direct landing path",
        "seed_weight" => 2
      }
    ]
  end

  defp prov(id, kind), do: %{"hash" => Canonical.hash_raw(id), "id" => id, "kind" => kind}

  defp batch1 do
    [
      %{
        "evidence_id" => "ev/receipt-beta",
        "target_branch_id" => "g/n#s1/gate-review",
        "factor" => %{"num" => 5, "den" => 4},
        "provenance" => prov("receipt-beta", "receipt"),
        "kind" => "receipt",
        "note" => nil
      },
      %{
        "evidence_id" => "ev/receipt-alpha",
        "target_branch_id" => "g/n#s1/land-direct",
        "factor" => %{"num" => 3, "den" => 2},
        "provenance" => prov("receipt-alpha", "receipt"),
        "kind" => "receipt",
        "note" => nil
      }
    ]
  end

  defp batch2 do
    [
      %{
        "evidence_id" => "ev/artefact-gamma",
        "target_branch_id" => "g/n#s1/hold-rework",
        "factor" => %{"num" => 1, "den" => 2},
        "provenance" => prov("artefact-gamma", "artefact"),
        "kind" => "artefact",
        "note" => nil
      },
      %{
        "evidence_id" => "ev/receipt-delta",
        "target_branch_id" => "g/n#s1/land-direct",
        "factor" => %{"num" => 2, "den" => 1},
        "provenance" => prov("receipt-delta", "receipt"),
        "kind" => "receipt",
        "note" => nil
      }
    ]
  end

  defp opened_store do
    {:ok, store, sup} = Store.open_superposition(Store.new(), %{}, "g/n", "g", @cut1, 1, specs())
    {store, sup}
  end

  defp accrued_store do
    {store, sup} = opened_store()
    {:ok, store, _} = Store.accrue_evidence(store, %{}, sup["superposition_id"], @cut2, batch1())
    {:ok, store, _} = Store.accrue_evidence(store, %{}, sup["superposition_id"], @cut3, batch2())
    {store, sup}
  end

  test "cut hash matches the Spacetime §4.2 cut (§10.1)" do
    assert Canonical.encode(@cut1) == ~S([["g/n",1]])

    assert Canonical.hash(@cut1) ==
             "sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57"
  end

  test "snapshot 0: normalised seeds, canonical bytes and hash (§10.2)" do
    {store, sup} = opened_store()
    assert sup["superposition_id"] == "g/n#s1"
    assert sup["generation"] == 1
    assert sup["supersedes"] == nil
    {:ok, snap} = Store.fetch_snapshot(store, "g/n#s1", 0)
    assert Canonical.encode(snap["weights"]) == @snap0
    assert Canonical.hash(snap["weights"]) == @snap0_hash
  end

  test "snapshot 1: batch 1 weights, batch canonical bytes and hashes (§10.3)" do
    {store, sup} = opened_store()
    assert Canonical.encode(batch1()) == @batch1
    assert Canonical.hash(batch1()) == @batch1_hash

    {:ok, store, snap} =
      Store.accrue_evidence(store, %{}, sup["superposition_id"], @cut2, batch1())

    assert Canonical.encode(snap["weights"]) == @snap1
    assert Canonical.hash(snap["weights"]) == @snap1_hash
    weights = Kernel.weights_from_vector(snap["weights"])

    assert weights == [
             {"g/n#s1/gate-review", 510_204_082},
             {"g/n#s1/hold-rework", 244_897_959},
             {"g/n#s1/land-direct", 244_897_959}
           ]

    _ = store
  end

  test "snapshot 2: batch 2 weights, batch canonical bytes and hashes (§10.4)" do
    assert Canonical.encode(batch2()) == @batch2
    assert Canonical.hash(batch2()) == @batch2_hash
    {store, _sup} = accrued_store()
    {:ok, snap} = Store.fetch_snapshot(store, "g/n#s1", 2)
    assert Canonical.encode(snap["weights"]) == @snap2
    assert Canonical.hash(snap["weights"]) == @snap2_hash
  end

  test "measures for snapshot 2 are the §10.5 numbers exactly" do
    {store, _sup} = accrued_store()
    {:ok, snap} = Store.fetch_snapshot(store, "g/n#s1", 2)
    report = Kernel.coherence_report(Kernel.weights_from_vector(snap["weights"]))
    assert report["concentration"] == 454_545_455
    assert report["h_micro"] == 875_610
    assert report["neff_micro"] == 2_445_432
    assert report["branch_count"] == 3
    # The pinned intermediates of §10.5.
    assert Kernel.ln_two() == 693_147_180_559_945_290
    assert Kernel.ln_ratio(3, 1) == 1_098_612_288_668_109_660
  end

  test "gate emergence at seq 4 reproduces §10.6 byte-for-byte" do
    {store, sup} = accrued_store()

    view = %{
      transitions: %{
        {"g/n", 4} => %{
          "event" => "GATE",
          "question" => "Proceed to landing?",
          "evidence_ref" => nil
        }
      }
    }

    {:ok, store, record} =
      Store.emerge_at_gate(
        store,
        view,
        sup["superposition_id"],
        %{"seq" => 4},
        nil,
        nil,
        "cog-emergence-receipt-0001"
      )

    assert Canonical.encode(record) == @emergence
    assert Canonical.hash(record) == @emergence_hash
    assert record["emerged_branch_id"] == "g/n#s1/gate-review"
    assert Store.status(store, sup) == "gate_emerged"
    {:ok, receipt} = Store.fetch_receipt(store, "cog-emergence-receipt-0001")
    assert receipt["tool"] == "cognitiveos.emergence"
    assert receipt["outcome"] == "gate"
  end

  test "level readout over the fixture is beta (§10.7)" do
    {store, _sup} = accrued_store()

    snapshots =
      Enum.map(Store.snapshots_for(store, "g/n#s1"), fn snap ->
        %{
          "snapshot_seq" => snap["snapshot_seq"],
          "weights" => Kernel.weights_from_vector(snap["weights"]),
          "cut" => snap["cut"]
        }
      end)

    readout = Kernel.level_readout(snapshots, "g/n")
    assert readout["level"] == "beta"
    assert readout["band"] == "beta"
    assert readout["concentration"] == 454_545_455
    assert readout["h_micro"] == 875_610
    assert readout["neff_micro"] == 2_445_432
    assert readout["sustain_mult"] == false
    assert readout["sustain_conv"] == false
    assert readout["window_snapshot_seqs"] == [0, 1, 2]
  end
end
