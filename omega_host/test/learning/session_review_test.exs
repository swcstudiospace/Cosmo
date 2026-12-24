defmodule CosmoHost.Learning.SessionReviewTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Learning.{ContentPolicy, SessionReview}

  defp episode(overrides \\ %{}) do
    Map.merge(
      %{
        "episode_id" => "lc-test-episode",
        "task_class" => "forge",
        "task_shape" => %{"capability_tags" => ["forge.trial"]},
        "invocations" => []
      },
      overrides
    )
  end

  defp inv(tool, outcomes \\ %{"ok" => 1}) do
    %{"tool" => tool, "count" => 1, "outcomes" => outcomes}
  end

  defp outcome(verdict), do: %{"verdict" => verdict, "scorer_kind" => "verifier"}

  # ------------------------------------------------------------------
  # The skill leg (Hermes preference order, outcome-triggered)

  test "decide: a failed episode that loaded a skill patches the loaded skill first" do
    ep =
      episode(%{
        "invocations" => [inv("skill:omega-python"), inv("qua_gates_run", %{"fail" => 1})]
      })

    decision = SessionReview.decide(ep, outcome("fail"), [])

    assert decision["lesson"] == :mint
    assert decision["skill_candidate"]["action"] == "patch"
    assert decision["skill_candidate"]["skill"] == "omega-python"

    job = decision["skill_candidate"]["job"]
    assert job["kind"] == "skill"
    assert job["name"] == "omega-python"
    assert job["answers_gap"] == "session-review:lc-test-episode"
    assert {:ok, _} = CosmoHost.Forge.Spec.validate_job(job)
  end

  test "decide: a failed episode with no skill loaded proposes no skill — the failure is tool-side" do
    ep = episode(%{"invocations" => [inv("forge.candidate_tests", %{"fail" => 1})]})
    decision = SessionReview.decide(ep, outcome("fail"), [])

    assert decision["lesson"] == :mint
    assert decision["skill_candidate"] == nil
    assert decision["skill_reason"] =~ "tool-side"
  end

  test "decide: a passing multi-tool episode with no skill creates one from its own sequence" do
    ep =
      episode(%{
        "invocations" => [
          inv("learning.consult"),
          inv("runner.sanity_check"),
          inv("forge.trial")
        ]
      })

    decision = SessionReview.decide(ep, outcome("pass"), [])

    assert decision["lesson"] == :none
    assert decision["skill_candidate"]["action"] == "create"

    job = decision["skill_candidate"]["job"]
    assert job["name"] == "forge-trial-procedure"
    outline = job["contract"]["body_outline"]
    assert Enum.any?(outline, &String.contains?(&1, "runner.sanity_check"))
    assert {:ok, _} = CosmoHost.Forge.Spec.validate_job(job)
  end

  test "decide: a passing episode that loaded a skill proposes nothing — efficacy data only" do
    ep = episode(%{"invocations" => [inv("skill:omega-python"), inv("qua_secret_scan")]})
    decision = SessionReview.decide(ep, outcome("pass"), [])

    assert decision["skill_candidate"] == nil
    assert decision["lesson"] == :none
  end

  test "decide: an unscored episode is not reviewed against anything" do
    decision = SessionReview.decide(episode(), nil, [])
    assert decision["skill_candidate"] == nil
    assert decision["lesson"] == :none
  end

  test "decide: patch picks the weakest measured skill, and an unmeasured one ranks weakest" do
    ep =
      episode(%{
        "invocations" => [
          inv("skill:strong-skill"),
          inv("skill:weak-skill"),
          inv("skill:unmeasured-skill")
        ]
      })

    records = [
      %{
        "artefact_kind" => "skill",
        "artefact_id" => "strong-skill",
        "version" => "1.0.0",
        "alpha" => 9.0,
        "beta" => 1.0,
        "n" => 8,
        "n_shadow" => 0,
        "last_used_at" => nil,
        "last_scored_at" => nil,
        "state" => "established",
        "per_class" => %{}
      },
      %{
        "artefact_kind" => "skill",
        "artefact_id" => "weak-skill",
        "version" => "1.0.0",
        "alpha" => 2.0,
        "beta" => 5.0,
        "n" => 6,
        "n_shadow" => 0,
        "last_used_at" => nil,
        "last_scored_at" => nil,
        "state" => "provisional",
        "per_class" => %{}
      }
    ]

    decision = SessionReview.decide(ep, outcome("partial"), records)
    assert decision["skill_candidate"]["skill"] == "unmeasured-skill"
  end

  # ------------------------------------------------------------------
  # The lesson draft

  test "draft_lesson produces a content-policy-clean draft naming the episode's shape" do
    ep = episode(%{"invocations" => [inv("forge.candidate_tests", %{"fail" => 1})]})
    draft = SessionReview.draft_lesson(ep, outcome("fail"))

    assert draft["slug"] == "lesson:session-review-forge-candidate-tests"
    assert ContentPolicy.check_body(draft["body"]) == :ok
    assert draft["task_classes"] == ["forge"]
    assert draft["capability_tags"] == ["forge.trial"]
  end

  test "draft_lesson maps an out-of-contract episode class to other instead of refusing" do
    ep =
      episode(%{
        "task_class" => "forge-trial",
        "invocations" => [inv("some_tool", %{"fail" => 1})]
      })

    draft = SessionReview.draft_lesson(ep, outcome("fail"))
    assert draft["task_classes"] == ["other"]
  end

  test "the review refuses cleanly when the ledger is disabled" do
    assert {:error, :ledger_disabled} = SessionReview.review_episode("lc-nope")
    assert {:error, :ledger_disabled} = SessionReview.review_closed_episodes()
  end
end
