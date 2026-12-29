defmodule CosmoHost.Learning.ContinuumWritesTest do
  @moduledoc "What the learning and forge transitions write, against a stand-in ledger."
  use ExUnit.Case, async: false

  alias CosmoHost.{Forge, Learning, TestDatabend}
  alias CosmoHost.Learning.{Lessons, SessionReview, Suggest}

  @moduletag :capture_log
  @moduletag :tmp_dir

  # Every statement is reported to the test; `answers` picks rows by substring.
  defp ledger(tmp, answers \\ []) do
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      send(test, {:sql, sql})

      Enum.find_value(answers, [], fn {part, rows} ->
        if String.contains?(sql, part), do: rows
      end)
    end)
  end

  # Every evidence ref resolves to a receipt.
  @receipts [
    {"SELECT receipt_id FROM", [["r"]]},
    {"SELECT receipt_id, ts", [["r", "t", "", "omega-host", "t", "pass", ""]]}
  ]

  defp statements(acc \\ []) do
    receive do
      {:sql, sql} -> statements([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp written(sql, table), do: Enum.filter(sql, &(&1 =~ "INTO " <> table))

  defp receipt?(sql, tool),
    do: Enum.any?(written(sql, "continuum_receipts"), &(&1 =~ "'#{tool}'"))

  test "a scored outcome is receipted, stored and credited", %{tmp_dir: tmp} do
    ledger(tmp, @receipts)

    assert {:ok, %{"verdict" => "pass"}} =
             Learning.record_outcome(%{
               "episode_id" => "lc-proof",
               "scorer_kind" => "verifier",
               "scorer_id" => "kit",
               "verdict" => "pass",
               "evidence_refs" => ["ledger://receipts/r"],
               "artefact_ref" => "proof_tool",
               "task_class" => "ops"
             })

    sql = statements()
    assert receipt?(sql, "learning.outcome")
    assert [outcome] = written(sql, "continuum_outcomes")
    assert outcome =~ "'lc-proof'"
    assert [efficacy] = written(sql, "continuum_efficacy")
    assert efficacy =~ "'proof_tool'"
  end

  test "opening and closing an episode are receipted", %{tmp_dir: tmp} do
    ledger(tmp)
    id = "lc-proof-episode-#{System.unique_integer([:positive])}"

    assert {:ok, _} = Learning.open_episode(%{"episode_id" => id, "task_class" => "ops"})
    assert {:ok, _} = Learning.close_episode(id)

    sql = statements()
    assert receipt?(sql, "learning.episode.open")
    assert receipt?(sql, "learning.episode.close")
  end

  test "a memory note is the latest receipt of its store", %{tmp_dir: tmp} do
    ledger(tmp)
    reset = fn -> :sys.replace_state(CosmoHost.Agent.Memory, fn _ -> %{} end) end
    reset.()
    on_exit(reset)

    assert {:ok, _} = CosmoHost.Agent.Memory.add("user", "prefers short answers")

    assert [receipt] = written(statements(), "continuum_receipts")
    assert receipt =~ "'rcpt-memory-user'"
    assert receipt =~ "prefers short answers"
  end

  test "a session review is receipted on its episode", %{tmp_dir: tmp} do
    row = ["lc-proof", "[]", "t", "t", "closed", "s", "p", "ops", "{}", "[]", 0, "[]", "[]"]
    ledger(tmp, [{"FROM continuum_episodes", [row]}])

    assert {:ok, %{"verdict" => nil}} = SessionReview.review_episode("lc-proof")

    assert [receipt] =
             Enum.filter(statements(), &(&1 =~ "'learning.session_review'"))

    assert receipt =~ "'lc-proof'"
  end

  test "a minted lesson writes its row, links and both receipts", %{tmp_dir: tmp} do
    ledger(tmp)

    assert {:ok, lesson} =
             Lessons.mint(%{
               "slug" => "lesson:continuum-proof",
               "trigger_kind" => "episode-fail",
               "source_episode_id" => "lc-proof",
               "body" => %{
                 "trigger" => "when an independent ledger read-back runs from the Muse VM",
                 "action" => "verify through the on-Texas Databend HTTP API instead of bendsql",
                 "outcome" => "the bendsql read refused because the tunnel port was down"
               },
               "task_classes" => ["ops"]
             })

    sql = statements()
    assert [row] = written(sql, "continuum_lessons ")
    assert row =~ lesson["lesson_id"]
    assert written(sql, "continuum_lesson_links") != []
    assert receipt?(sql, "learning.lesson.minted")
    assert receipt?(sql, "learning.lesson.forwarding")
  end

  test "a gap is raised as a landed suggestion, and its forge proposal is driven and noted",
       %{tmp_dir: tmp} do
    ledger(tmp, @receipts)
    n = System.unique_integer([:positive])
    tag = "proof#{n}.read"

    episode = %{
      "episode_id" => "lc-proof-#{n}",
      "task_class" => "ops",
      "task_shape" => %{"capability_tags" => [tag]},
      "invocations" => []
    }

    assert {:ok, [suggestion]} = Suggest.raise_for_episode(episode)
    assert suggestion["state"] == "landed"

    sql = statements()

    for tool <- ~w(learning.inventory_snapshot learning.suggestion learning.outcome),
        do: assert(receipt?(sql, tool), tool)

    assert written(sql, "continuum_transitions") != []

    assert {:ok, %{"state" => "landed", "graph_id" => graph}} =
             Suggest.to_forge_proposal(suggestion)

    sql = statements()

    for tool <-
          ~w(learning.forge.spec learning.forge.validate learning.outcome) ++
            ["learning.suggestion.forge_proposal"],
        do: assert(receipt?(sql, tool), tool)

    assert Enum.any?(written(sql, "continuum_transitions"), &(&1 =~ graph <> "/propose"))
  end

  test "a malformed forge job is refused on the ledger", %{tmp_dir: tmp} do
    ledger(tmp)

    assert {:error, [_ | _]} = Forge.propose_job(%{"kind" => "tool", "name" => "x"})

    assert [receipt] = written(statements(), "continuum_receipts")
    assert receipt =~ "'learning.forge.propose'"
    assert receipt =~ "'refused'"
  end
end
