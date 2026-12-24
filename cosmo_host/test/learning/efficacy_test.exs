defmodule CosmoHost.Learning.EfficacyTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Learning.Efficacy

  @now "2026-12-23T10:00:00.000Z"

  test "prior is uniform; primary credit takes the full reward" do
    rec = Efficacy.new("tool", "qua_secret_scan", "v1", @now)
    assert rec["alpha"] == 1.0 and rec["beta"] == 1.0 and rec["n"] == 0

    rec = Efficacy.apply_outcome(rec, 1.0, :primary, "ops", @now)
    assert rec["alpha"] == 2.0 and rec["beta"] == 1.0 and rec["n"] == 1
    assert rec["per_class"]["ops"] == %{"alpha" => 2.0, "beta" => 1.0, "n" => 1}
  end

  test "support credit takes the 0.25 fractional share" do
    rec =
      Efficacy.new("tool", "helper", "v1", @now)
      |> Efficacy.apply_outcome(1.0, :support, "ops", @now)

    assert rec["alpha"] == 1.25 and rec["beta"] == 1.0
  end

  test "partial credit splits by the score" do
    rec =
      Efficacy.new("skill", "s", "v1", @now)
      |> Efficacy.apply_outcome(0.5, :primary, "research", @now)

    assert rec["alpha"] == 1.5 and rec["beta"] == 1.5
  end

  test "a new version inherits the parent mean at capped strength 10" do
    parent =
      Efficacy.new("tool", "t", "v1", @now)
      |> Efficacy.apply_outcome(1.0, :primary, "ops", @now)
      |> Efficacy.apply_outcome(1.0, :primary, "ops", @now)
      |> Efficacy.apply_outcome(0.0, :primary, "ops", @now)

    # parent: alpha 3, beta 2, mean 0.6
    child = Efficacy.inherit(parent, "v2", @now)
    assert_in_delta child["alpha"], 1 + 9 * 0.6, 1.0e-9
    assert_in_delta child["beta"], 1 + 9 * 0.4, 1.0e-9
    assert child["n"] == 0 and child["state"] == "provisional"
    assert child["version"] == "v2"
  end

  test "lifecycle: established at n>=5, retire-candidate on a low mean at n>=10" do
    rec =
      Enum.reduce(1..5, Efficacy.new("tool", "t", "v1", @now), fn _, r ->
        Efficacy.apply_outcome(r, 1.0, :primary, "ops", @now)
      end)

    assert rec["state"] == "established"

    bad =
      Enum.reduce(1..10, Efficacy.new("tool", "bad", "v1", @now), fn _, r ->
        Efficacy.apply_outcome(r, 0.0, :primary, "ops", @now)
      end)

    assert bad["state"] == "retire-candidate"
  end

  test "decay is lazy at read: a 30-day half-life pulls parameters toward the prior" do
    rec =
      Efficacy.new("tool", "t", "v1", "2026-11-23T10:00:00.000Z")
      |> Efficacy.apply_outcome(1.0, :primary, "ops", "2026-11-23T10:00:00.000Z")
      |> Efficacy.apply_outcome(1.0, :primary, "ops", "2026-11-23T10:00:00.000Z")

    # stored: alpha 3, beta 1 (mean 0.75); 30 days later the evidence halves
    decayed = Efficacy.decayed(rec, @now)
    assert_in_delta decayed["alpha"], 1 + 2 * 0.5, 1.0e-6
    assert_in_delta decayed["beta"], 1.0, 1.0e-6
    assert_in_delta decayed["decayed_mean"], 2 / 3, 1.0e-6
    # and the stored record is untouched
    assert rec["alpha"] == 3.0
  end

  test "thompson shadow selection picks the stronger posterior (seeded)" do
    :rand.seed(:exsss, {42, 42, 42})

    strong =
      Enum.reduce(1..20, Efficacy.new("tool", "strong", "v1", @now), fn _, r ->
        Efficacy.apply_outcome(r, 1.0, :primary, "ops", @now)
      end)

    weak =
      Enum.reduce(1..20, Efficacy.new("tool", "weak", "v1", @now), fn _, r ->
        Efficacy.apply_outcome(r, 0.0, :primary, "ops", @now)
      end)

    result = Efficacy.shadow_select([strong, weak], "ops", @now)
    assert result["mode"] == "shadow"
    assert result["selected"] == "strong"
    assert length(result["samples"]) == 2
  end

  test "beta samples stay inside [0, 1]" do
    :rand.seed(:exsss, {7, 7, 7})

    for _ <- 1..100 do
      s = Efficacy.beta_sample(2.0, 5.0)
      assert s >= 0.0 and s <= 1.0
    end
  end
end
