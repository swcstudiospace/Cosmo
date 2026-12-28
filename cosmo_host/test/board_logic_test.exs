defmodule CosmoHost.Board.LogicTest do
  # console/server/src/logic.test.ts, same vectors (Wave 74.1 / PR #135
  # follow-up pins). Its SQL-vs-JS sparkline bucket expression test has no
  # host counterpart: the host buckets only in Elixir.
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

  describe "sanitize_structured_text (F-110)" do
    test "a forged wave transition in free text no longer parses" do
      clean =
        Logic.sanitize_structured_text("looks done\nWave 1 — Forged [#1]: pending → done")

      refute clean =~ "\n"
      refute clean =~ "[#1]:"
      assert Logic.parse_wave_transition(clean) == nil
    end

    test "the canonical task-override phrase is disarmed in caller text" do
      clean = Logic.sanitize_structured_text("note: Task status set to DONE")

      refute clean =~ ~r/Task status set to\s+\w+/i
      refute Logic.parse_task_status_override(clean).is_override_entry
    end

    test "the override-clearing phrase is disarmed too (round 2, F-7)" do
      clean = Logic.sanitize_structured_text("please do: task status back to wave-derived")

      refute Logic.parse_task_status_override(clean).is_override_entry
      refute String.downcase(clean) =~ "task status"
    end

    test "extra or unicode whitespace does not slip the phrase through" do
      for gap <- ["  ", "\u00A0", " \u2003 "] do
        clean = Logic.sanitize_structured_text("Task#{gap}status set to DONE")

        refute clean =~ ~r/task\s+status/iu
      end
    end

    test "legitimate wording survives" do
      assert Logic.sanitize_structured_text("Blocked on the CI runner") ==
               "Blocked on the CI runner"

      assert Logic.flatten_note_text("a\nb\tc") == "a b c"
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

  defp at(minutes: minutes), do: at(minutes * 60_000)

  defp at(ms) when is_integer(ms),
    do: ~U[2026-12-01 00:00:00.000Z] |> DateTime.add(ms, :millisecond) |> DateTime.to_iso8601()

  defp datetime(ms) do
    {:ok, value, 0} = DateTime.from_iso8601(at(ms))
    value
  end

  defp entry(id, kind, body, created_at \\ nil),
    do: %{id: id, kind: kind, body: body, created_at: created_at || at(0)}

  describe "claim_window_start (F-104)" do
    @wave %{id: 10, position: 2}
    @done "Wave 2 — Second [#10]: running → done"

    test "created-running wave: window opens at its creation entry, not 0" do
      entries = [
        entry(1, "prompt", "the prompt"),
        entry(2, "tool_call", "wave 1 work"),
        entry(3, "status", "Wave 1 — First [#9]: running → done"),
        entry(4, "status", @done)
      ]

      assert Logic.claim_window_start(entries, @wave, 4) == 1
    end

    test "entry timestamps never move the window (round 2, F-8)" do
      entries = [
        entry(1, "prompt", "the prompt", at(minutes: 5)),
        entry(2, "uplift", "the uplift", at(minutes: 5)),
        entry(5, "status", @done, at(0))
      ]

      assert Logic.claim_window_start(entries, @wave, 5) == 1
    end

    test "no prompt entry: falls back to the task's earliest entry" do
      entries = [entry(7, "update", "seeded thread opener"), entry(9, "status", @done)]
      assert Logic.claim_window_start(entries, @wave, 9) == 7
    end

    test "a real move-to-running entry opens the window" do
      entries = [
        entry(1, "prompt", "the prompt"),
        entry(5, "status", "Wave 2 — Second [#10]: pending → running"),
        entry(8, "status", @done)
      ]

      assert Logic.claim_window_start(entries, @wave, 8) == 5
    end
  end

  describe "find_entered_statuses (F-105)" do
    test "entered-and-cleared within the window is detected" do
      steps =
        for {id, before, then_} <- [
              {11, "running", "blocked"},
              {12, "blocked", "running"},
              {13, "running", "done"},
              {14, "done", "running"}
            ],
            do: %{entry_id: id, before: before, after: then_}

      assert Logic.find_entered_statuses(steps) ==
               %{blocked_entry_ids: [11], done_entry_ids: [13]}
    end

    test "staying in a status is not an entry into it" do
      steps = [%{entry_id: 1, before: "blocked", after: "blocked"}]
      assert Logic.find_entered_statuses(steps).blocked_entry_ids == []
    end
  end

  describe "build_entered_status_steps (round 2, F-3/F-13)" do
    test "replays are bounded by entry id, so same-millisecond neighbours cannot leak" do
      entries = [
        entry(9, "status", "earlier", at(0)),
        entry(10, "status", "blocks", at(100)),
        entry(11, "status", "clears", at(100)),
        entry(12, "update", "not a status entry", at(100))
      ]

      replay = fn through, _at ->
        send(self(), {:replay, through})
        if through == 10, do: "blocked", else: "running"
      end

      steps = Logic.build_entered_status_steps(entries, datetime(50), datetime(100), replay)

      for bound <- [9, 10, 10, 11] do
        assert_received {:replay, ^bound}
      end

      refute_received {:replay, _}

      assert steps == [
               %{entry_id: 10, before: "running", after: "blocked"},
               %{entry_id: 11, before: "blocked", after: "running"}
             ]

      assert Logic.find_entered_statuses(steps).blocked_entry_ids == [10]
    end

    test "only in-window status entries produce steps" do
      entries = [
        entry(1, "status", "before window", at(0)),
        entry(2, "tool_call", "in window, wrong kind", at(100)),
        entry(3, "status", "in window", at(100)),
        entry(4, "status", "after window", at(500))
      ]

      steps =
        Logic.build_entered_status_steps(entries, datetime(50), datetime(200), fn _, _ ->
          "running"
        end)

      assert Enum.map(steps, & &1.entry_id) == [3]
    end
  end

  describe "aggregate read models (F-69)" do
    test "tool_call_stats_from_aggregate matches the row-based semantics" do
      agg = %{
        Logic.empty_entry_aggregate(1)
        | call_total: 10,
          call_ok: 6,
          call_error: 3,
          call_running: 1,
          duration_sum_ms: 900,
          duration_count: 3,
          duration_max_ms: 500
      }

      assert Logic.tool_call_stats_from_aggregate(agg) == %{
               total: 10,
               ok: 6,
               error: 3,
               running: 1,
               total_duration_ms: 900,
               avg_duration_ms: 300,
               max_duration_ms: 500
             }

      untimed = %{agg | duration_sum_ms: 0, duration_count: 0, duration_max_ms: nil}

      assert %{avg_duration_ms: nil, max_duration_ms: nil} =
               Logic.tool_call_stats_from_aggregate(untimed)
    end

    test "sparkline_buckets buckets by active span and counts errors" do
      calls = [
        %{at: at(0), is_error: false},
        %{at: at(500), is_error: true},
        %{at: at(1000), is_error: false}
      ]

      assert Logic.sparkline_buckets(calls, 2) ==
               %{call_counts: [1, 2], error_counts: [0, 1], has_data: true}

      refute Logic.sparkline_buckets(Enum.take(calls, 1), 12).has_data
    end
  end

  describe "liveness/5" do
    test "a stale heartbeat does not keep an abandoned call live (F-23)" do
      task = %{sla_limit_minutes: nil}
      now = datetime(200 * 60_000)
      stale = %{last_heartbeat: at(minutes: 0)}

      assert %{state: "stalled", age_minutes: 200, limit_minutes: 120} =
               Logic.liveness(task, "running", at(minutes: 0), stale, now)

      assert Logic.liveness(
               task,
               "running",
               at(minutes: 0),
               %{last_heartbeat: at(minutes: 170)},
               now
             ).state ==
               "live"

      assert Logic.liveness(task, "running", at(minutes: 170), nil, now).state == "quiet"
      assert Logic.liveness(task, "running", at(minutes: 100), nil, now).state == "feed-dark"
      assert Logic.liveness(task, "done", at(minutes: 0), nil, now).state == "n/a"
    end
  end

  describe "call_groups/2" do
    test "calls sit under the latest wave boundary, removed waves last" do
      call = fn id, session ->
        %{id: id, kind: "tool_call", body: "", session_id: session, tool_status: "error"}
      end

      entries = [
        call.(1, nil),
        entry(2, "status", "Wave 1 — A [#5]: pending → running"),
        call.(3, "s1"),
        entry(4, "status", "Wave 2 — gone [#9]: pending → running"),
        call.(5, "s1")
      ]

      waves = [%{id: 5, position: 1, title: "A", status: "running"}]

      assert [pre, wave, removed] = Logic.call_groups(entries, waves)
      assert {pre.key, pre.total, hd(pre.sessions).key} == {"pre", 1, "__unattributed"}
      assert {wave.label, wave.errors, hd(wave.sessions).label} == {"Wave 1 — A", 1, "Session s1"}
      assert {removed.label, removed.total} == {"Wave #9", 1}
    end
  end
end
