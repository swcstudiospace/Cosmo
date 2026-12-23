defmodule OmegaHost.Learning.MomentsTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Learning.Moments
  alias OmegaHost.Learning.Moments.RealmPull

  @lesson %{
    "trigger" => "when a forged candidate trial reports missing keys in its output",
    "action" => "check the trial runner predicate before blaming the candidate code",
    "outcome" => "the runner had inverted its reject predicate and the candidate was sound",
    "applicability" => %{"task_classes" => ["forge"], "capability_tags" => ["forge.trial"]}
  }

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "slug" => "teachable:forge-trial-runner-check",
        "source_surface" => "omega-host",
        "source_episode_id" => "lc-test-episode",
        "target" => %{"kind" => "surface", "surface" => "kanbanos"},
        "lesson" => @lesson,
        "evidence_refs" => ["ledger://receipts/rcpt-some-real-receipt"]
      },
      overrides
    )
  end

  test "validate accepts a well-formed moment and applies defaults" do
    assert {:ok, valid} = Moments.validate(attrs())
    assert valid["trust"] == "standard"
    assert valid["provenance"] == %{"writer" => "omega-host"}
  end

  test "validate refuses a slug outside the teachable: shape" do
    assert {:error, reasons} = Moments.validate(attrs(%{"slug" => "forge-trial-runner-check"}))
    assert Enum.any?(reasons, &String.contains?(&1, "teachable:"))
  end

  test "validate refuses placeholder lesson content (the content policy)" do
    bad = Map.put(@lesson, "action", "todo: fix this later somehow")
    assert {:error, reasons} = Moments.validate(attrs(%{"lesson" => bad}))
    assert Enum.any?(reasons, &String.contains?(&1, "placeholder"))
  end

  test "validate refuses a title-without-a-clause lesson field" do
    bad = Map.put(@lesson, "trigger", "RunnerCheck")
    assert {:error, reasons} = Moments.validate(attrs(%{"lesson" => bad}))
    assert Enum.any?(reasons, &String.contains?(&1, "trigger"))
  end

  test "validate refuses an applicability outside the closed task-class list" do
    bad =
      Map.put(@lesson, "applicability", %{"task_classes" => ["astrology"], "capability_tags" => []})

    assert {:error, reasons} = Moments.validate(attrs(%{"lesson" => bad}))
    assert Enum.any?(reasons, &String.contains?(&1, "task_classes"))
  end

  test "validate refuses empty evidence" do
    assert {:error, reasons} = Moments.validate(attrs(%{"evidence_refs" => []}))
    assert Enum.any?(reasons, &String.contains?(&1, "evidence_refs"))
  end

  test "entitlement: broadcast is pullable by anyone; targeted only by target or source" do
    broadcast = %{"target" => %{"kind" => "broadcast"}, "source_surface" => "omega-host"}
    targeted = %{"target" => %{"kind" => "surface", "surface" => "kanbanos"}, "source_surface" => "omega-host"}

    assert Moments.entitled?(broadcast, "anyone")
    assert Moments.entitled?(targeted, "kanbanos")
    assert Moments.entitled?(targeted, "omega-host")
    refute Moments.entitled?(targeted, "some-other-surface")
  end

  test "announce subjects are refs-shaped and sanitized" do
    assert Moments.subject(%{"target" => %{"kind" => "surface", "surface" => "kanbanos"}}) ==
             "continuum.teachable.kanbanos"

    assert Moments.subject(%{"target" => %{"kind" => "broadcast"}}) ==
             "continuum.teachable.broadcast"
  end

  test "mint and pull refuse honestly with the ledger disabled (no fake delivery)" do
    assert {:error, :ledger_disabled} = Moments.mint(attrs())
    assert {:error, :ledger_disabled} = Moments.pull("tm-1-abcdef", "kanbanos")
  end

  test "verify_and_file and file_drop refuse with the ledger disabled (F-21/F-22)" do
    {:ok, moment} = Moments.validate(attrs())
    assert {:error, :ledger_disabled} = Moments.verify_and_file(moment, "kanbanos")
    assert {:error, :ledger_disabled} = Moments.file_drop("tm-1-abcdef", "/tmp/ws", "kanbanos")
  end

  test "RealmPull refuses until admitted, naming the boundary and the steps (Q2)" do
    assert {:error, :not_admitted, detail} = RealmPull.search("teachable")
    assert detail["boundary"] =~ "realm-lessons-not-admitted"
    assert length(detail["admission_steps"]) == 5
    assert {:error, :not_admitted, _} = RealmPull.read("some-lesson")
    refute RealmPull.admitted?()
  end

  test "RealmPull maps a search hit carrying a moment id to a governed-pull ref" do
    hit = %{
      "name" => "teachable-moment-note",
      "excerpt" => "minted tm-1798022000000-abc123 for the forge trial lesson",
      "source" => "substrate"
    }

    assert {:ok, ref} = RealmPull.map_search_hit(hit)
    assert ref["moment_id"] == "tm-1798022000000-abc123"
    assert ref["via"] == "realm-lessons_search"

    assert :no_moment_ref = RealmPull.map_search_hit(%{"name" => "plain-note", "excerpt" => "nothing here"})
  end

  test "cites_moment? finds a moment cited in task_shape or evidence, and only there (F-58)" do
    cited = %{"task_shape" => %{"consulted" => ["moment:tm-123-abc"]}, "evidence_refs" => []}
    assert Moments.cites_moment?(cited, "tm-123-abc")

    by_ref = %{"task_shape" => %{}, "evidence_refs" => ["ledger://teachables/tm-123-abc"]}
    assert Moments.cites_moment?(by_ref, "tm-123-abc")

    uncited = %{"task_shape" => %{"consulted" => ["moment:tm-other"]}, "evidence_refs" => []}
    refute Moments.cites_moment?(uncited, "tm-123-abc")
    refute Moments.cites_moment?(%{}, "tm-123-abc")
  end
end
