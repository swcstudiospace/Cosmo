defmodule OmegaHost.Learning.SuggestTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Learning.{Efficacy, Suggest}

  @now "2026-12-23T12:00:00.000Z"

  defp snapshot(entries) do
    tags = entries |> Enum.flat_map(& &1["tags"]) |> Enum.uniq() |> Enum.sort()

    %{
      "entries" => entries,
      "tags" => tags,
      "sources" => %{},
      "hash" => OmegaHost.Learning.Inventory.hash(entries, tags)
    }
  end

  defp entry(kind, id, tags, state \\ "kept") do
    %{"ref" => kind <> ":" <> id, "kind" => kind, "id" => id, "state" => state, "tags" => tags}
  end

  defp episode(tags, overrides \\ %{}) do
    Map.merge(
      %{
        "episode_id" => "lc-test-episode",
        "task_class" => "trading-read",
        "task_shape" => %{"capability_tags" => tags},
        "invocations" => []
      },
      overrides
    )
  end

  # ------------------------------------------------------------------
  # Risk classification (§6.3)

  test "classify_tag: the Plume tags are R0 (read-shaped, no execution)" do
    assert Suggest.classify_tag("market-data.read") == "R0"
    assert Suggest.classify_tag("trading.scan") == "R0"
  end

  test "classify_tag: trading execution and credentials are R2" do
    assert Suggest.classify_tag("trading.execute") == "R2"
    assert Suggest.classify_tag("wallet.withdraw") == "R2"
    assert Suggest.classify_tag("credential.read") == "R2"
  end

  test "classify_tag: write-shaped is R1 and an unknown shape defaults to R1" do
    assert Suggest.classify_tag("tracker.write") == "R1"
    assert Suggest.classify_tag("some.unclassified.shape") == "R1"
  end

  test "tool_name_for derives a forgeable snake name" do
    assert Suggest.tool_name_for("market-data.read") == "market_data_read"
    assert Suggest.tool_name_for("Plume Scan!") == "plume_scan"
  end

  # ------------------------------------------------------------------
  # Missing capability (the Plume shape)

  test "detect: tags with no inventory match raise missing-capability drafts with an R0 sketch" do
    snap = snapshot([entry("tool", "qua_secret_scan", ["qua_secret_scan"])])
    drafts = Suggest.detect(episode(["market-data.read", "trading.scan"]), snap, [], [], @now)

    assert length(drafts) == 2

    plume = Enum.find(drafts, &(&1["capability_tag"] == "market-data.read"))
    assert plume["gap_kind"] == "missing-capability"
    assert plume["risk_class"] == "R0"
    assert plume["proposed_action"] == "forge"
    assert plume["proposed_forge_job"]["name"] == "market_data_read"
    assert plume["proposed_forge_job"]["kind"] == "tool"
  end

  test "detect: an R2 gap is recorded with no sketch and a record-only action" do
    snap = snapshot([])
    [draft] = Suggest.detect(episode(["trading.execute"]), snap, [], [], @now)

    assert draft["risk_class"] == "R2"
    assert draft["proposed_forge_job"] == nil
    assert draft["proposed_action"] == "record-only"
  end

  test "detect: a tag a registered word covers proposes invoking the word, not forging" do
    snap =
      snapshot([
        %{
          "ref" => "word:trackplan",
          "kind" => "word",
          "id" => "trackplan",
          "state" => "registered",
          "tags" => ["tracking.materialise"]
        }
      ])

    [draft] = Suggest.detect(episode(["tracking.materialise"]), snap, [], [], @now)
    assert draft["proposed_action"] == "invoke-word:trackplan"
    assert draft["proposed_forge_job"] == nil
  end

  test "detect: an archived forged artefact is not a present capability" do
    snap = snapshot([entry("tool", "old_tool", ["old_tool"], "archived")])
    [draft] = Suggest.detect(episode(["old_tool"]), snap, [], [], @now)
    assert draft["gap_kind"] == "missing-capability"
    assert OmegaHost.Learning.Inventory.match_tag(snap, "old_tool") == :none
  end

  test "detect: a matched tag with no efficacy history raises nothing" do
    snap = snapshot([entry("tool", "qua_secret_scan", ["qua_secret_scan"])])
    assert Suggest.detect(episode(["qua_secret_scan"]), snap, [], [], @now) == []
  end

  # ------------------------------------------------------------------
  # Weak capability

  test "detect: a per-class mean under 0.5 with n >= 5 raises a weak-capability draft" do
    snap = snapshot([entry("skill", "omega-python", ["omega-python"], "carried")])

    record =
      Efficacy.new("skill", "omega-python", "1.0.0", @now)
      |> Map.merge(%{
        "alpha" => 2.0,
        "beta" => 5.0,
        "n" => 7,
        "per_class" => %{"trading-read" => %{"alpha" => 2.0, "beta" => 5.0, "n" => 6}}
      })

    [draft] = Suggest.detect(episode(["omega-python"]), snap, [record], [], @now)
    assert draft["gap_kind"] == "weak-capability"
    assert draft["incumbent"]["artefact_ref"] == "skill:omega-python"
    assert draft["proposed_forge_job"]["kind"] == "skill"
    assert draft["proposed_action"] == "forge"
  end

  test "detect: weak evidence below the n >= 5 line raises nothing" do
    snap = snapshot([entry("skill", "omega-python", ["omega-python"], "carried")])

    record =
      Efficacy.new("skill", "omega-python", "1.0.0", @now)
      |> Map.merge(%{
        "alpha" => 1.0,
        "beta" => 4.0,
        "n" => 3,
        "per_class" => %{"trading-read" => %{"alpha" => 1.0, "beta" => 4.0, "n" => 3}}
      })

    assert Suggest.detect(episode(["omega-python"]), snap, [record], [], @now) == []
  end

  test "detect: a weak KEPT tool proposes a host-change, never a forge job over a reserved name" do
    snap = snapshot([entry("tool", "qua_gates_run", ["qua_gates_run"], "kept")])

    record =
      Efficacy.new("tool", "qua_gates_run", "1.0.0", @now)
      |> Map.merge(%{
        "alpha" => 2.0,
        "beta" => 6.0,
        "n" => 8,
        "per_class" => %{"trading-read" => %{"alpha" => 2.0, "beta" => 6.0, "n" => 7}}
      })

    [draft] = Suggest.detect(episode(["qua_gates_run"]), snap, [record], [], @now)
    assert draft["proposed_action"] == "host-change"
    assert draft["proposed_forge_job"] == nil
  end

  # ------------------------------------------------------------------
  # Stale lesson + refusal sources

  test "detect: a consulted moment past its reverify_after raises a stale-lesson review draft" do
    moment = %{
      "moment_id" => "tm-old",
      "slug" => "teachable:old-lesson",
      "reverify_after" => "2026-12-01T00:00:00.000Z",
      "lesson" => %{"applicability" => %{"capability_tags" => ["ledger.readback"]}}
    }

    ep = episode([], %{"task_shape" => %{"capability_tags" => [], "consulted" => ["moment:tm-old"]}})
    [draft] = Suggest.detect(ep, snapshot([]), [], [moment], @now)

    assert draft["gap_kind"] == "stale-lesson"
    assert draft["proposed_action"] == "review"
    assert draft["proposed_forge_job"] == nil
  end

  test "detect: a consulted moment still inside its reverify window raises nothing" do
    moment = %{
      "moment_id" => "tm-fresh",
      "slug" => "teachable:fresh-lesson",
      "reverify_after" => "2027-06-01T00:00:00.000Z",
      "lesson" => %{"applicability" => %{"capability_tags" => ["ledger.readback"]}}
    }

    ep = episode([], %{"task_shape" => %{"capability_tags" => [], "consulted" => ["moment:tm-fresh"]}})
    assert Suggest.detect(ep, snapshot([]), [], [moment], @now) == []
  end

  test "detect: a refused invocation of a name the inventory lacks is a missing-capability draft" do
    ep =
      episode([], %{
        "invocations" => [
          %{"tool" => "plume_scan", "count" => 1, "outcomes" => %{"refused" => 1}}
        ]
      })

    [draft] = Suggest.detect(ep, snapshot([]), [], [], @now)
    assert draft["gap_kind"] == "missing-capability"
    assert draft["capability_tag"] == "plume_scan"
  end

  test "hooks refuse cleanly when the ledger is disabled" do
    assert {:error, :ledger_disabled} = Suggest.on_episode_open(episode(["market-data.read"]))
    assert {:error, :ledger_disabled} = Suggest.on_episode_close(episode(["market-data.read"]))
  end
end
