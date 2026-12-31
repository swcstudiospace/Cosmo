defmodule CosmoHost.Agent.GatesSchedulerTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  setup do
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    put_env(:agent_gates, :__unset__)
    put_env(:agent_gate_runner, :__unset__)
    put_env(:agent_gate_budgets, :__unset__)
    put_env(:agent_workspace, :__unset__)
    :ok
  end

  # ------------------------------------------------------------------
  # Quality gates

  @tag :tmp_dir
  test "a passing gate runs once and an unchanged workspace suppresses re-runs",
       %{tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "a.txt"), "one")
    test = self()

    runner = fn command, ctx ->
      send(test, {:ran, command, ctx.attempt})
      {:ok, "ok"}
    end

    id = unique("gate-pass")

    result =
      Agent.run_gates(id,
        gates: ["mix test"],
        workspace: tmp_dir,
        runner: runner,
        max_attempts: 3
      )

    assert result["status"] == "passed"
    assert result["passed"] == true
    assert result["attempts"] == 1
    assert [%{"command" => "mix test", "passed" => true}] = result["gates"]
    assert_receive {:ran, "mix test", 1}

    again =
      Agent.run_gates(id,
        gates: ["mix test"],
        workspace: tmp_dir,
        runner: runner,
        max_attempts: 3
      )

    assert again["status"] == "suppressed"
    assert again["passed"] == true
    refute_receive {:ran, _, _}, 100
    assert {:ok, %{"status" => "passed", "passed" => true}} = Agent.gate_status(id)
    Agent.reset_gates(id)
  end

  @tag :tmp_dir
  test "a failing gate is suppressed until the workspace changes", %{tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "a.txt"), "one")
    test = self()

    runner = fn _command, _ctx ->
      send(test, :ran)
      {:error, "bad"}
    end

    id = unique("gate-fail")

    first =
      Agent.run_gates(id, gates: ["check"], workspace: tmp_dir, runner: runner, max_attempts: 3)

    assert first["status"] == "failed"
    assert first["passed"] == false
    assert first["attempts"] == 1
    assert_receive :ran

    second =
      Agent.run_gates(id, gates: ["check"], workspace: tmp_dir, runner: runner, max_attempts: 3)

    assert second["status"] == "suppressed"
    assert second["passed"] == false
    assert second["attempts"] == 1
    refute_receive :ran, 100

    File.write!(Path.join(tmp_dir, "change.txt"), "new")

    third =
      Agent.run_gates(id, gates: ["check"], workspace: tmp_dir, runner: runner, max_attempts: 3)

    assert third["status"] == "failed"
    assert third["attempts"] == 2
    assert_receive :ran
    Agent.reset_gates(id)
  end

  @tag :tmp_dir
  test "exhausted attempt, token and time budgets are blocked, never passed",
       %{tmp_dir: tmp_dir} do
    token_runner = fn _command, _ctx ->
      {:ok, %{"passed" => false, "output" => "bad", "tokens" => 10}}
    end

    id1 = unique("gate-attempts")

    attempts =
      Agent.run_gates(id1,
        gates: ["check"],
        workspace: tmp_dir,
        runner: token_runner,
        max_attempts: 1
      )

    assert attempts["status"] == "blocked"
    assert attempts["passed"] == false
    assert attempts["budget_exhausted"] == true

    id2 = unique("gate-tokens")

    tokens =
      Agent.run_gates(id2,
        gates: ["check"],
        workspace: tmp_dir,
        runner: token_runner,
        max_attempts: 5,
        max_tokens: 5
      )

    assert tokens["status"] == "blocked"
    assert tokens["passed"] == false
    assert tokens["budget_exhausted"] == true

    id3 = unique("gate-time")

    slow = fn _command, _ctx ->
      Process.sleep(20)
      {:ok, "ok"}
    end

    time =
      Agent.run_gates(id3,
        gates: ["check"],
        workspace: tmp_dir,
        runner: slow,
        max_attempts: 5,
        max_ms: 1
      )

    assert time["status"] == "blocked"
    assert time["passed"] == false
    assert time["budget_exhausted"] == true

    id4 = unique("gate-noworkspace")

    missing =
      Agent.run_gates(id4,
        gates: ["check"],
        workspace: Path.join(tmp_dir, "does-not-exist"),
        runner: token_runner
      )

    assert missing["status"] == "blocked"
    assert missing["passed"] == false
    Agent.reset_gates(id1)
    Agent.reset_gates(id2)
    Agent.reset_gates(id3)
    Agent.reset_gates(id4)
  end

  @tag :tmp_dir
  test "failing gates drive a bounded continuation after settled turns and stop blocked",
       %{tmp_dir: tmp_dir} do
    put_env(:agent_workspace, tmp_dir)
    put_env(:agent_gate_budgets, %{max_attempts: 2})
    test = self()

    put_env(:agent_gate_runner, fn _command, ctx ->
      send(test, {:gate, ctx.attempt})
      File.write!(Path.join(ctx.workspace, "change-#{ctx.attempt}.txt"), "x")
      {:error, "bad"}
    end)

    start_supervised!({Scripted, [reply("one"), reply("two"), reply("three")]})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory,
        gates: ["check"]
      )

    on_exit(fn -> Agent.reset_gates(id) end)
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")

    eventually(fn ->
      match?({:ok, %{"status" => "blocked"}}, Agent.gate_status(id))
    end)

    assert_receive {:gate, 1}, 3_000
    assert_receive {:gate, 2}, 3_000
    refute_receive {:gate, 3}, 100

    assert {:ok,
            %{
              "status" => "blocked",
              "passed" => false,
              "attempts" => 2,
              "budget_exhausted" => true
            }} = Agent.gate_status(id)

    assert length(Scripted.requests()) == 2

    assert {:ok, transcript} = Agent.transcript(id)

    assert Enum.any?(transcript, fn
             %{"kind" => "input", "source" => "runtime", "content" => content} ->
               content =~ "Quality gates failed"

             _entry ->
               false
           end)
  end

  # ------------------------------------------------------------------
  # Scheduler: cron, timezone, catch-up and at-most-once

  test "cron computes next times for fields, steps and timezones" do
    base = DateTime.to_unix(~U[2026-01-01 00:07:30Z], :millisecond)

    assert Scheduler.Cron.next_after("*/15 * * * *", "UTC", base) ==
             DateTime.to_unix(~U[2026-01-01 00:15:00Z], :millisecond)

    assert Scheduler.Cron.next_after("0-10/5 * * * *", "UTC", base) ==
             DateTime.to_unix(~U[2026-01-01 00:10:00Z], :millisecond)

    assert Scheduler.Cron.next_after("30 4 * * 1", "UTC", base) ==
             DateTime.to_unix(~U[2026-01-05 04:30:00Z], :millisecond)

    ny_base = DateTime.to_unix(~U[2026-01-10 00:00:00Z], :millisecond)

    assert Scheduler.Cron.next_after("0 9 * * *", "America/New_York", ny_base) ==
             DateTime.to_unix(~U[2026-01-10 14:00:00Z], :millisecond)

    assert Scheduler.Cron.next_after("0 9 * * *", "+02:00", ny_base) ==
             DateTime.to_unix(~U[2026-01-10 07:00:00Z], :millisecond)

    assert Scheduler.Cron.next_after("not a cron", "UTC", base) == nil
    assert Scheduler.Cron.next_after("0 9 * * *", "Not/AZone", ny_base) == nil
  end

  test "scheduler adds validated cron schedules with timezone and catch-up" do
    id = open_session([reply("ok")])

    assert {:ok, schedule} =
             Scheduler.add(id, {:cron, "*/5 * * * *", "UTC"}, "cron beat", catch_up: :skip)

    assert schedule["kind"] == "cron"
    assert schedule["cron"] == "*/5 * * * *"
    assert schedule["timezone"] == "UTC"
    assert schedule["catch_up"] == "skip"
    assert is_binary(schedule["next_at"])
    assert is_binary(schedule["next_run_at"])

    assert {:error, :invalid_cron} = Scheduler.add(id, {:cron, "bad", "UTC"}, "x")
    assert {:error, :invalid_timezone} = Scheduler.add(id, {:cron, "* * * * *", "Not/AZone"}, "x")

    assert {:error, :invalid_catch_up} =
             Scheduler.add(id, {:cron, "* * * * *", "UTC"}, "x", catch_up: :weird)

    assert :ok = Scheduler.remove(schedule["id"])
  end

  test "missed cron instants collapse into the latest catch-up and fire once" do
    id = open_session(List.duplicate(reply("ok"), 5))
    stop_scheduler()

    now = System.os_time(:millisecond)
    at = now - 300_000
    sid = "sch-cron-latest-" <> unique("id")
    seed_schedule(sid, id, %{"next_at" => at, "next_run_at" => at, "prompt" => "cron beat"})
    on_exit(fn -> restore_scheduler([sid]) end)

    start_scheduler()

    schedules =
      await(id, fn schedules ->
        match?([%{"occurrences" => [%{"result" => _} | _]}], schedules)
      end)

    assert [schedule] = schedules
    assert [occurrence] = schedule["occurrences"]
    assert occurrence["missed"] >= 3
    assert schedule["state"] == "active"
    assert parse_iso(schedule["next_at"]) > now
    assert parse_iso(schedule["next_run_at"]) == parse_iso(schedule["next_at"])

    assert [%{"content" => "cron beat", "key" => key}] = fired(id)
    assert String.starts_with?(key, sid <> "@")
  end

  test "a skipped catch-up advances to the next future cron instant without firing" do
    id = open_session([reply("ok")])
    stop_scheduler()

    now = System.os_time(:millisecond)
    at = now - 300_000
    sid = "sch-cron-skip-" <> unique("id")

    seed_schedule(sid, id, %{
      "next_at" => at,
      "next_run_at" => at,
      "catch_up" => "skip",
      "prompt" => "cron skip"
    })

    on_exit(fn -> restore_scheduler([sid]) end)
    start_scheduler()

    schedules =
      await(id, fn
        [%{"next_at" => next}] when is_binary(next) -> parse_iso(next) > now
        _other -> false
      end)

    assert [schedule] = schedules
    assert schedule["occurrences"] == []
    assert fired(id) == []
  end

  test "a cron occurrence fires at most once across a scheduler restart" do
    id = open_session(List.duplicate(reply("ok"), 5))
    stop_scheduler()

    now = System.os_time(:millisecond)
    at = now - 2_000
    sid = "sch-cron-once-" <> unique("id")

    seed_schedule(sid, id, %{
      "cron" => "0 0 29 2 *",
      "next_at" => at,
      "next_run_at" => at,
      "prompt" => "cron once"
    })

    on_exit(fn -> restore_scheduler([sid]) end)
    start_scheduler()

    schedules =
      await(id, fn schedules ->
        match?([%{"occurrences" => [%{"result" => _} | _]}], schedules)
      end)

    assert [schedule] = schedules
    assert length(schedule["occurrences"]) == 1

    assert [%{"content" => "cron once", "key" => key}] = fired(id)
    stop_scheduler()
    start_scheduler()
    Process.sleep(120)

    assert [%{"content" => "cron once", "key" => ^key}] = fired(id)
    assert {:ok, [%{"occurrences" => [_]}]} = Scheduler.list(id)
  end

  test "a claimed cron occurrence without a result is delivered once after a restart" do
    id = open_session(List.duplicate(reply("ok"), 5))
    stop_scheduler()

    now = System.os_time(:millisecond)
    sid = "sch-cron-cut-" <> unique("id")

    seed_schedule(sid, id, %{
      "cron" => "0 0 29 2 *",
      "next_at" => now + 3_600_000,
      "next_run_at" => now + 3_600_000,
      "prompt" => "cron cut",
      "occurrences" => [%{"instant" => 123, "fired_at" => 123, "missed" => 0}]
    })

    on_exit(fn -> restore_scheduler([sid]) end)
    start_scheduler()
    turn_end(id)

    assert [%{"key" => key}] = fired(id)
    assert key == sid <> "@123"

    stop_scheduler()
    start_scheduler()
    Process.sleep(120)
    assert [%{"key" => ^key}] = fired(id)
  end

  # ------------------------------------------------------------------

  defp seed_schedule(id, session_id, fields) do
    record =
      Map.merge(
        %{
          "id" => id,
          "session_id" => session_id,
          "every_ms" => nil,
          "cron" => "* * * * *",
          "timezone" => "UTC",
          "catch_up" => "latest",
          "next_at" => System.os_time(:millisecond),
          "next_run_at" => System.os_time(:millisecond),
          "prompt" => "cron beat",
          "tag" => nil,
          "state" => "active",
          "occurrences" => [],
          "created_at" => 1
        },
        fields
      )

    :ok = Scheduler.Store.default().put("schedules", id, record)
    record
  end

  defp open_session(script) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)

    on_exit(fn ->
      Agent.cancel(id)
      if Process.whereis(Scheduler) == nil, do: start_scheduler()

      case Scheduler.list(id) do
        {:ok, schedules} -> Enum.each(schedules, &Scheduler.remove(&1["id"]))
        _other -> :ok
      end
    end)

    id
  end

  defp turn_end(id),
    do: assert_receive({:agent_event, ^id, %{"kind" => "turn_end"}}, 3_000)

  defp fired(id) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == "queued"))
  end

  defp await(id, ready?, attempts \\ 500) do
    {:ok, schedules} = Scheduler.list(id)

    cond do
      ready?.(schedules) ->
        schedules

      attempts == 0 ->
        flunk("schedules did not settle: #{inspect(schedules)}")

      true ->
        Process.sleep(10)
        await(id, ready?, attempts - 1)
    end
  end

  defp parse_iso(nil), do: nil

  defp parse_iso(value) when is_binary(value) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(value)
    DateTime.to_unix(datetime, :millisecond)
  end

  defp stop_scheduler,
    do: :ok = Supervisor.terminate_child(CosmoHost.Agent.BetweenTurns, Scheduler)

  defp start_scheduler do
    case Supervisor.restart_child(CosmoHost.Agent.BetweenTurns, Scheduler) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      other -> flunk("could not start scheduler: #{inspect(other)}")
    end
  end

  defp restore_scheduler(ids) do
    if Process.whereis(Scheduler) == nil, do: start_scheduler()

    Enum.each(ids, fn id ->
      try do
        Scheduler.remove(id)
      catch
        _, _ -> :ok
      end
    end)
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp unique(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp eventually(fun, attempts \\ 300) do
    cond do
      fun.() ->
        :ok

      attempts == 0 ->
        flunk("condition never held")

      true ->
        Process.sleep(10)
        eventually(fun, attempts - 1)
    end
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)

    if value == :__unset__ do
      Application.delete_env(:cosmo_host, key)
    else
      Application.put_env(:cosmo_host, key, value)
    end

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end
end
