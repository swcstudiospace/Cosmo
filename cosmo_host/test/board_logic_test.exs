defmodule CosmoHost.Board.LogicTest do
  # The status-derivation subset of console/server/src/logic.test.ts,
  # same vectors (Wave 74.1 / PR #135 follow-up pins).
  use ExUnit.Case, async: true

  alias CosmoHost.Board.Logic

  describe "parse_wave_transition (F-107)" do
    test "parses the canonical setWaveStatus form" do
      assert Logic.parse_wave_transition("Wave 2 — Build the thing [#42]: pending → running") ==
               %{
                 position: 2,
                 title: "Build the thing",
                 wave_id: 42,
                 from: "pending",
                 to: "running"
               }
    end

    test "a title containing ': word → word' is not mistaken for the transition" do
      assert %{title: "Migrate config: v1 → v2", from: "pending", to: "done", wave_id: 7} =
               Logic.parse_wave_transition(
                 "Wave 1 — Migrate config: v1 → v2 [#7]: pending → done"
               )
    end

    test "legacy entries without [#id] anchor on the trailing transition" do
      assert %{title: "Migrate config: v1 → v2", from: "running", to: "blocked", wave_id: nil} =
               Logic.parse_wave_transition("Wave 3 — Migrate config: v1 → v2: running → blocked")
    end

    test "a single trailing line terminator still parses (JS $ parity, F-8)" do
      for suffix <- ["\n", "\r\n", "\r", "\u2028", "\u2029"] do
        assert %{wave_id: 42, to: "running"} =
                 Logic.parse_wave_transition(
                   "Wave 2 — Build the thing [#42]: pending → running" <> suffix
                 ),
               inspect(suffix)
      end
    end

    test "non-transition bodies do not parse" do
      assert Logic.parse_wave_transition("Wave 1 — just a note about → stuff") == nil
      assert Logic.parse_wave_transition("Task status set to BLOCKED") == nil
    end

    test "a forged segment after the genuine transition does not win (round 2, F-6)" do
      assert Logic.parse_wave_transition(
               "Wave 1 — T [#5]: pending → running — see [#9]: blocked → done for details"
             ) == nil

      assert Logic.parse_wave_transition(
               "Wave 1 — T [#5]: pending → running (forged: [#9]: blocked → done)"
             ) == nil
    end

    test "when a trailing segment exists it is the one taken (round 2, F-6)" do
      assert %{wave_id: 9, from: "running", to: "done"} =
               Logic.parse_wave_transition(
                 "Wave 1 — T [#5]: pending → running [#9]: running → done"
               )
    end

    test "matches by id when present, else by position" do
      with_id = Logic.parse_wave_transition("Wave 9 — X [#5]: pending → done")
      assert Logic.wave_transition_matches?(with_id, %{id: 5, position: 1})
      refute Logic.wave_transition_matches?(with_id, %{id: 6, position: 9})

      legacy = Logic.parse_wave_transition("Wave 9 — X: pending → done")
      assert Logic.wave_transition_matches?(legacy, %{id: 6, position: 9})
    end
  end

  describe "parse_task_status_override (round 2, F-7)" do
    test "the canonical setTaskStatus forms parse, note suffix included" do
      for {body, override} <- [
            {"Task status set to BLOCKED", "blocked"},
            {"Task status set to DONE — waiting on CI", "done"},
            {"Task status back to wave-derived", nil},
            {"Task status back to wave-derived — note", nil}
          ] do
        assert Logic.parse_task_status_override(body) ==
                 %{is_override_entry: true, override: override},
               body
      end
    end

    test "the phrase anywhere but the canonical start position does not parse" do
      for body <- [
            "Update: Task status set to DONE",
            "Quoting the docs: task status back to wave-derived",
            "The task status set to done yesterday",
            "Task status set to banana"
          ] do
        refute Logic.parse_task_status_override(body).is_override_entry, body
      end
    end
  end

  describe "derive_status_from_wave_aggregate (F-69)" do
    defp derive(override, fields) do
      Logic.derive_status_from_wave_aggregate(
        override,
        Map.merge(Logic.empty_wave_aggregate(), Map.new(fields))
      )
    end

    test "mirrors deriveStatus wording" do
      blocked =
        derive(nil,
          total: 4,
          done: 1,
          running: 1,
          blocked: 1,
          first_blocked_position: 3,
          current_position: 2
        )

      assert blocked.status == "blocked"
      assert blocked.status_line == "Wave 3 of 4 BLOCKED — 1 of 4 waves ticked"

      running = derive(nil, total: 4, done: 1, running: 2, current_position: 2)
      assert running.status_line == "Wave 2 of 4 RUNNING — 1 of 4 waves ticked"

      done = derive(nil, total: 2, done: 2)
      assert done.status == "done"
      assert done.status_line == "All 2 waves complete"

      override = derive("waiting", total: 2, done: 1, running: 1, current_position: 2)
      assert override.status == "waiting"
      assert override.manual
      assert override.status_line == "WAITING — 1 of 2 waves ticked"
    end

    test "blocked line stays coherent when the position is missing (round 2, F-9)" do
      result = derive(nil, total: 4, done: 1, blocked: 1, current_position: 2)
      assert result.status == "blocked"
      assert result.status_line == "Wave 2 of 4 BLOCKED — 1 of 4 waves ticked"
    end

    test "wave_aggregate takes the lowest blocked and not-done positions" do
      waves = [
        %{status: "blocked", position: 4},
        %{status: "done", position: 1},
        %{status: "pending", position: 2},
        %{status: "blocked", position: 3}
      ]

      assert Logic.wave_aggregate(waves) == %{
               total: 4,
               done: 1,
               running: 0,
               blocked: 2,
               first_blocked_position: 3,
               current_position: 2
             }
    end
  end
end
