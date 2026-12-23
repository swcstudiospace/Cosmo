defmodule OmegaHost.Learning.LessonsTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Learning.Lessons

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "slug" => "lesson:bendsql-tunnel-readback",
        "trigger_kind" => "episode-fail",
        "source_episode_id" => "lc-test-episode",
        "body" => %{
          "trigger" => "when an independent ledger read-back runs from the Muse VM",
          "action" => "verify through the on-Texas Databend HTTP API instead of bendsql",
          "outcome" => "the bendsql read refused because the tunnel port was down"
        },
        "task_classes" => ["ops"],
        "capability_tags" => ["ledger.readback"]
      },
      overrides
    )
  end

  test "validate accepts a well-formed lesson" do
    assert {:ok, _} = Lessons.validate(attrs())
  end

  test "validate refuses a slug outside the lesson: shape" do
    assert {:error, reasons} = Lessons.validate(attrs(%{"slug" => "bendsql"}))
    assert Enum.any?(reasons, &String.contains?(&1, "lesson:"))
  end

  test "validate refuses a trigger outside §4.3's closed set" do
    assert {:error, reasons} = Lessons.validate(attrs(%{"trigger_kind" => "episode-pass"}))
    assert Enum.any?(reasons, &String.contains?(&1, "trigger_kind"))
  end

  test "validate refuses a lesson with no applies-to target" do
    assert {:error, reasons} =
             Lessons.validate(attrs(%{"task_classes" => [], "capability_tags" => []}))

    assert Enum.any?(reasons, &String.contains?(&1, "applies-to"))
  end

  test "validate refuses placeholder body content" do
    body = %{
      "trigger" => "when something happens somewhere in the estate at some point",
      "action" => "tbd",
      "outcome" => "the outcome was recorded in the ledger for later review"
    }

    assert {:error, reasons} = Lessons.validate(attrs(%{"body" => body}))
    assert Enum.any?(reasons, &String.contains?(&1, "action"))
  end

  test "trust rule: owner ruling is high; scored provenance is standard; unscored is low" do
    assert Lessons.trust_for("owner-ruling", false) == "high"
    assert Lessons.trust_for("episode-fail", true) == "standard"
    assert Lessons.trust_for("episode-fail", false) == "low"
    assert Lessons.trust_for("gate-reject", false) == "low"
  end

  test "validate refuses caller-supplied high trust outside an owner ruling" do
    assert {:error, reasons} = Lessons.validate(attrs(%{"trust" => "high"}))
    assert Enum.any?(reasons, &String.contains?(&1, "trust"))
    assert {:ok, _} = Lessons.validate(attrs(%{"trust" => "high", "trigger_kind" => "owner-ruling"}))
  end

  test "link document_ids carry the relations-bank shapes (§4.1)" do
    assert Lessons.document_id("les-1", "learned-from", "ep-9") == "lessonrel:les-1:from:ep-9"
    assert Lessons.document_id("les-1", "applies-to", "ops") == "lessonrel:les-1:applies:ops"
    assert Lessons.document_id("les-2", "supersedes", "les-1") == "lessonrel:les-2:supersedes:les-1"
    assert Lessons.document_id("les-1", "about", "tool:x@1") == "lessonrel:les-1:about:tool:x@1"
  end

  test "chain_over follows supersedes newest-first and survives cycles" do
    lessons = [
      %{"lesson_id" => "les-1", "supersedes" => nil},
      %{"lesson_id" => "les-2", "supersedes" => "les-1"},
      %{"lesson_id" => "les-3", "supersedes" => "les-2"}
    ]

    assert Enum.map(Lessons.chain_over(lessons, "les-3"), & &1["lesson_id"]) ==
             ["les-3", "les-2", "les-1"]

    cyclic = [
      %{"lesson_id" => "les-a", "supersedes" => "les-b"},
      %{"lesson_id" => "les-b", "supersedes" => "les-a"}
    ]

    assert Enum.map(Lessons.chain_over(cyclic, "les-a"), & &1["lesson_id"]) == ["les-a", "les-b"]
    assert Lessons.chain_over(lessons, "les-missing") == []
  end

  test "mint and review refuse honestly with the ledger disabled" do
    assert {:error, :ledger_disabled} = Lessons.mint(attrs())
    assert {:error, :ledger_disabled} = Lessons.review_episode("lc-test-episode", attrs())
  end
end
