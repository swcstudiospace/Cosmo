defmodule OmegaHost.ForgeTest do
  use ExUnit.Case, async: true

  alias OmegaHost.Forge
  alias OmegaHost.Forge.Registry

  @valid_job %{
    "kind" => "tool",
    "name" => "ledger_peek",
    "capability" => "Reads one receipt back from the continuum ledger by id.",
    "answers_gap" => "The kept set has no single-receipt readback tool.",
    "category" => "read",
    "risk_class" => "R0",
    "contract" => %{"inputs" => ["receipt_id"], "outputs" => ["receipt"]},
    "verification_plan" => ["unit_tests", "trial_invocation"]
  }

  defp scored(id, at) do
    %{"outcome_id" => id, "verdict" => "pass", "scored_at" => at}
  end

  test "stage order: the pipeline is linear, retire branches from register like promote" do
    states = %{
      "propose" => "landed",
      "write" => "active",
      "verify" => "proposed",
      "register" => "proposed",
      "promote" => "proposed",
      "retire" => "proposed"
    }

    assert Forge.stage_ready?(states, "propose")
    assert Forge.stage_ready?(states, "verify")
    refute Forge.stage_ready?(states, "register")
    refute Forge.stage_ready?(states, "promote")

    landed = %{states | "verify" => "landed", "register" => "landed"}
    assert Forge.stage_ready?(landed, "promote")
    assert Forge.stage_ready?(landed, "retire")
    refute Forge.stage_ready?(%{}, "write")
    assert Forge.stage_ready?(states, "write")
    refute Forge.stage_ready?(landed, "write")
  end

  test "promotion needs at least three scored shadow outcomes" do
    outcomes = [scored("o1", "2026-12-23T00:00:00Z"), scored("o2", "2026-12-23T00:01:00Z")]
    rec = %{"n" => 9, "state" => "established"}

    assert {:error, :insufficient_shadow_outcomes, evidence} =
             Forge.assess_promotion(outcomes, rec, nil, nil)

    assert evidence["shadow_count"] == 2
  end

  test "established efficacy promotes without a waiver; provisional needs an explicit one" do
    outcomes = for i <- 1..3, do: scored("o#{i}", "2026-12-23T00:0#{i}:00Z")

    assert {:ok, evidence} =
             Forge.assess_promotion(outcomes, %{"n" => 5, "state" => "established"}, nil, nil)

    assert evidence["established"] == true

    assert {:error, :waiver_required, _} =
             Forge.assess_promotion(outcomes, %{"n" => 3, "state" => "provisional"}, nil, nil)

    waiver = %{"by" => "the gate actor", "reason" => "three clean trials, named at the gate"}

    assert {:ok, waived} =
             Forge.assess_promotion(outcomes, %{"n" => 3, "state" => "provisional"}, waiver, nil)

    assert waived["waiver"]["by"] == "the gate actor"
  end

  test "a record with nil n is not established and does not satisfy the gate without a waiver (F-18)" do
    outcomes = for i <- 1..3, do: scored("o#{i}", "2026-12-23T00:0#{i}:00Z")

    assert {:error, :waiver_required, evidence} =
             Forge.assess_promotion(outcomes, %{"n" => nil, "state" => nil}, nil, nil)

    assert evidence["established"] == false

    assert {:error, :waiver_required, _} =
             Forge.assess_promotion(outcomes, %{}, nil, nil)
  end

  test "outcomes scored before shadow registration do not count as shadow evidence" do
    outcomes = [
      scored("old", "2026-01-01T00:00:00Z"),
      scored("n1", "2026-12-01T00:00:00Z"),
      scored("n2", "2026-12-02T00:00:00Z")
    ]

    assert {:error, :insufficient_shadow_outcomes, evidence} =
             Forge.assess_promotion(outcomes, %{"n" => 9, "state" => "established"}, nil, "2026-06-01T00:00:00Z")

    assert evidence["shadow_count"] == 2
  end

  test "unverifiable and refused outcomes never count toward promotion" do
    outcomes = [
      scored("o1", "2026-12-23T00:00:00Z"),
      %{"outcome_id" => "o2", "verdict" => "unverifiable", "scored_at" => "2026-12-23T00:01:00Z"},
      %{"outcome_id" => "o3", "verdict" => "refused", "scored_at" => "2026-12-23T00:02:00Z"}
    ]

    assert {:error, :insufficient_shadow_outcomes, _} =
             Forge.assess_promotion(outcomes, %{"n" => 9, "state" => "established"}, nil, nil)
  end

  test "run_contained returns an error tuple for a raising tool and the caller survives (F-16)" do
    defmodule RaisingTool do
      def run(_args), do: raise("boom")
    end

    assert {:error, reason} = Registry.run_contained(RaisingTool, %{}, 5_000)
    assert reason =~ "boom"
    assert Process.alive?(self())
  end

  test "a malformed job is refused by write-time validation" do
    assert {:error, errors} = Forge.propose_job(%{"kind" => "tool", "name" => "x"})
    assert errors != []
  end

  test "a valid job stops at the disabled ledger in the test env (nothing is forged silently)" do
    assert {:error, :ledger_disabled} = Forge.propose_job(@valid_job)
  end

  test "the production state of any name is :none while the ledger is disabled" do
    assert Registry.production_state("qua_gates_run") == :none
    assert Registry.production_state("learning_efficacy_report") == :none
  end

  test "trial invocation of an unregistered artefact refuses" do
    assert {:error, _} = Forge.trial_invoke("never_registered", %{})
  end
end
