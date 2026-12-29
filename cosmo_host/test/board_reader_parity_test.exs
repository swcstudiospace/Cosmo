defmodule CosmoHost.BoardReaderParityTest do
  # The LiveView reads against the console they replace (33d8ebcb^).
  # The expected values are literals produced once by the console's own
  # logic.ts, actions.ts (computeCurrentActivity, computeLiveness) and
  # App.tsx (buildCallGroups) over `payload/0`; see priv/board/parity_check.md.
  # The ledger memory and the continuum flow are shared, so not async.
  use ExUnit.Case, async: false

  import CosmoHost.BoardFixture

  alias CosmoHost.Board

  @now ~U[2026-12-01 12:00:00.000Z]

  setup do
    Board.Ledger.reset_memory()
  end

  defp ago(minutes), do: @now |> DateTime.add(-minutes, :minute) |> DateTime.to_iso8601()

  defp item(id, task_id, kind, body, minutes, extra \\ %{}),
    do: entry(id, task_id, kind, body, Map.put(extra, "createdAt", ago(minutes)))

  defp call(id, task_id, minutes, status, extra \\ %{}) do
    fields = Map.merge(%{"toolName" => "bash", "toolStatus" => status}, extra)
    item(id, task_id, "tool_call", "call #{id}", minutes, fields)
  end

  defp row(id, extra \\ %{}),
    do: task(id, Map.merge(%{"createdAt" => ago(600), "updatedAt" => ago(600)}, extra))

  defp waves(task_id, statuses) do
    for {status, position} <- Enum.with_index(statuses, 1),
        do: wave(task_id * 10 + position, task_id, position, status)
  end

  @doc false
  def parity_payload do
    tasks = [
      row(1, %{"prompt" => String.duplicate("é", 141)}),
      row(2),
      row(3),
      row(4),
      row(5),
      row(6),
      row(7, %{"slaLimitMinutes" => 60}),
      row(8, %{"statusOverride" => "waiting"}),
      row(9, %{"statusOverride" => "running", "updatedAt" => ago(31)}),
      row(10, %{"statusOverride" => "blocked"}),
      row(11, %{"statusOverride" => "done"}),
      row(12, %{"statusOverride" => "done"})
    ]

    waves =
      Enum.concat([
        waves(2, ["done", "running", "pending"]),
        waves(3, ["done", "pending", "blocked", "blocked"]),
        waves(4, ["done", "done"]),
        waves(5, ["running"]),
        waves(6, ["done", "pending"]),
        waves(7, ["running"]),
        waves(8, ["running"]),
        waves(10, ["done"]),
        waves(11, ["done", "done"]),
        waves(12, ["pending"])
      ])

    entries = [
      item(1, 1, "prompt", "do it", 500),
      item(2, 2, "prompt", "do it", 400),
      item(3, 2, "uplift", "uplifted", 399),
      call(4, 2, 398, "ok", %{"sessionId" => "s1"}),
      item(5, 2, "status", "Wave 1 — W1 [#21]: pending → running", 397),
      call(6, 2, 396, "ok", %{"sessionId" => "s1"}),
      call(7, 2, 395, "error", %{"sessionId" => "s2"}),
      call(8, 2, 394, "ok", %{"sessionId" => "s1"}),
      item(9, 2, "status", "Wave 1 — W1 [#21]: running → done", 393),
      # Legacy transition: no wave id, so the position names the wave.
      item(10, 2, "status", "Wave 2 — W2: pending → running", 392),
      call(11, 2, 391, "ok"),
      item(12, 2, "status", "Wave 9 — gone [#99]: pending → running", 390),
      call(13, 2, 389, "error", %{"sessionId" => "s3"}),
      item(14, 2, "status", "Wave 7 — older: pending → running", 388),
      call(15, 2, 387, "ok"),
      item(16, 2, "status", "Task status back to wave-derived", 386),
      item(17, 2, "lane_action", "lane", 385),
      item(18, 2, "edit", "edit", 384),
      item(19, 2, "update", "progress", 383),
      item(20, 2, "reply", "go on", 382),
      item(21, 2, "note", "noted", 381),
      item(22, 2, "chain_genesis", "chain started", 380),
      call(23, 2, 50, "running", %{
        "sessionId" => "s2",
        "callSummary" => String.duplicate("s", 181),
        "startedAt" => ago(49),
        "heartbeatAt" => ago(2)
      }),
      call(24, 3, 40, "error"),
      item(25, 4, "reply", "thanks", 300),
      item(26, 4, "reply", "bye", 200, %{"completedAt" => ago(150)}),
      item(27, 5, "note", "n", 30),
      # An abandoned call: running, but its heartbeat stopped.
      call(28, 6, 300, "running", %{"heartbeatAt" => ago(45)}),
      item(29, 7, "note", "n", 90),
      item(30, 8, "note", "n", 5)
    ]

    export(tasks, waves, entries)
  end

  # {status, manual, status_line, {done, running, blocked, total}}
  @statuses %{
    1 => {"waiting", false, "No waves yet", {0, 0, 0, 0}},
    2 => {"running", false, "Wave 2 of 3 RUNNING — 1 of 3 waves ticked", {1, 1, 0, 3}},
    3 => {"blocked", false, "Wave 3 of 4 BLOCKED — 1 of 4 waves ticked", {1, 0, 2, 4}},
    4 => {"done", false, "All 2 waves complete", {2, 0, 0, 2}},
    5 => {"running", false, "Wave 1 of 1 RUNNING — 0 of 1 wave ticked", {0, 1, 0, 1}},
    6 => {"running", false, "Wave 2 of 2 RUNNING — 1 of 2 waves ticked", {1, 0, 0, 2}},
    7 => {"running", false, "Wave 1 of 1 RUNNING — 0 of 1 wave ticked", {0, 1, 0, 1}},
    8 => {"waiting", true, "WAITING — 0 of 1 wave ticked", {0, 1, 0, 1}},
    9 => {"running", true, "RUNNING — 0 of 0 waves ticked", {0, 0, 0, 0}},
    10 => {"blocked", true, "BLOCKED — 1 of 1 wave ticked", {1, 0, 0, 1}},
    11 => {"done", true, "All 2 waves complete", {2, 0, 0, 2}},
    12 => {"done", true, "DONE — 0 of 1 wave ticked", {0, 0, 0, 1}}
  }

  # {entry_count, reply_count, last_activity_at, {state, age_minutes, limit_minutes}}
  @activity %{
    1 => {1, 0, "2026-12-01T03:40:00.000Z", {"n/a", 500, 120}},
    2 => {22, 1, "2026-12-01T11:58:00.000Z", {"live", 2, 120}},
    3 => {1, 0, "2026-12-01T11:20:00.000Z", {"n/a", 40, 120}},
    4 => {2, 2, "2026-12-01T09:30:00.000Z", {"n/a", 150, 120}},
    5 => {1, 0, "2026-12-01T11:30:00.000Z", {"quiet", 30, 120}},
    6 => {1, 0, "2026-12-01T11:15:00.000Z", {"feed-dark", 45, 120}},
    7 => {1, 0, "2026-12-01T10:30:00.000Z", {"stalled", 90, 60}},
    8 => {1, 0, "2026-12-01T11:55:00.000Z", {"n/a", 5, 120}},
    9 => {0, 0, "2026-12-01T11:29:00.000Z", {"feed-dark", 31, 120}},
    10 => {0, 0, "2026-12-01T02:00:00.000Z", {"n/a", 600, 120}},
    11 => {0, 0, "2026-12-01T02:00:00.000Z", {"n/a", 600, 120}},
    12 => {0, 0, "2026-12-01T02:00:00.000Z", {"n/a", 600, 120}}
  }

  @current %{
    2 => %{
      entry_id: 23,
      tool_name: "bash",
      summary: String.duplicate("s", 180) <> "…",
      started_at: "2026-12-01T11:11:00.000Z",
      last_heartbeat: "2026-12-01T11:58:00.000Z"
    },
    6 => %{
      entry_id: 28,
      tool_name: "bash",
      summary: "call 28",
      started_at: "2026-12-01T07:00:00.000Z",
      last_heartbeat: "2026-12-01T11:15:00.000Z"
    }
  }

  # Thread order: {entry id, kind}
  @threads %{
    1 => [{1, "prompt"}],
    2 => [
      {2, "prompt"},
      {3, "uplift"},
      {4, "tool_call"},
      {5, "status"},
      {6, "tool_call"},
      {7, "tool_call"},
      {8, "tool_call"},
      {9, "status"},
      {10, "status"},
      {11, "tool_call"},
      {12, "status"},
      {13, "tool_call"},
      {14, "status"},
      {15, "tool_call"},
      {16, "status"},
      {17, "lane_action"},
      {18, "edit"},
      {19, "update"},
      {20, "reply"},
      {21, "note"},
      {22, "chain_genesis"},
      {23, "tool_call"}
    ],
    3 => [{24, "tool_call"}],
    4 => [{25, "reply"}, {26, "reply"}],
    5 => [{27, "note"}],
    6 => [{28, "tool_call"}],
    7 => [{29, "note"}],
    8 => [{30, "note"}],
    9 => [],
    10 => [],
    11 => [],
    12 => []
  }

  # {key, label, sub, total, errors, [{session key, label, call ids, errors}]}
  defp empty(key, label, sub), do: {key, label, sub, 0, 0, []}

  defp unattributed(ids, errors), do: {"__unattributed", "Unattributed session", ids, errors}

  defp expected_groups(task_id) do
    removed = "Named by a status entry; no longer on the wave TODO"
    pre = {"pre", "Pre-wave", "Calls before the first wave status change"}

    pre_group = fn ids, errors ->
      {key, label, sub} = pre
      {key, label, sub, length(ids), errors, [unattributed(ids, errors)]}
    end

    idle = fn statuses ->
      for {status, position} <- Enum.with_index(statuses, 1) do
        empty("wave-#{position}", "Wave #{position} — W#{position}", "Wave status: #{status}")
      end
    end

    case task_id do
      1 ->
        []

      2 ->
        [
          {"pre", "Pre-wave", "Calls before the first wave status change", 1, 0,
           [{"s1", "Session s1", [4], 0}]},
          {"wave-id-21", "Wave 1 — W1", "Wave status: done", 3, 1,
           [{"s1", "Session s1", [6, 8], 0}, {"s2", "Session s2", [7], 1}]},
          {"wave-2", "Wave 2 — W2", "Wave status: running", 1, 0, [unattributed([11], 0)]},
          empty("wave-3", "Wave 3 — W3", "Wave status: pending"),
          {"wave-id-99", "Wave #99", removed, 1, 1, [{"s3", "Session s3", [13], 1}]},
          {"wave-7", "Wave 7", removed, 2, 0,
           [unattributed([15], 0), {"s2", "Session s2", [23], 0}]}
        ]

      3 ->
        [pre_group.([24], 1) | idle.(["done", "pending", "blocked", "blocked"])]

      4 ->
        idle.(["done", "done"])

      5 ->
        idle.(["running"])

      6 ->
        [pre_group.([28], 0) | idle.(["done", "pending"])]

      7 ->
        idle.(["running"])

      8 ->
        idle.(["running"])

      9 ->
        []

      10 ->
        idle.(["done"])

      11 ->
        idle.(["done", "done"])

      12 ->
        idle.(["pending"])
    end
  end

  defp status_row(s),
    do: {s.status, s.manual, s.status_line, {s.done, s.running, s.blocked, s.total}}

  defp groups(call_groups) do
    for g <- call_groups do
      sessions =
        for s <- g.sessions, do: {s.key, s.label, Enum.map(s.calls, & &1.id), s.errors}

      {g.key, g.label, g.sub, g.total, g.errors, sessions}
    end
  end

  defp liveness_row(l) do
    assert l.feed_dark_after_minutes == 30
    {l.state, l.age_minutes, l.limit_minutes}
  end

  test "list and detail reads equal the console's rows, threads and call groups" do
    assert {:ok, _} = Board.import_payload(parity_payload())
    assert {:ok, tasks} = Board.list_tasks(now: @now)
    assert Enum.sort(Enum.map(tasks, & &1.id)) == Enum.to_list(1..12)

    for summary <- tasks do
      id = summary.id
      {entry_count, reply_count, last, liveness} = @activity[id]

      assert status_row(summary.status) == @statuses[id], "task #{id}"
      assert {summary.entry_count, summary.reply_count} == {entry_count, reply_count}
      assert summary.last_activity_at == last, "task #{id}"
      assert summary.current_activity == @current[id], "task #{id}"
      assert liveness_row(summary.liveness) == liveness, "task #{id}"

      preview = if id == 1, do: String.duplicate("é", 140) <> "…", else: "do it"
      assert summary.prompt_preview == preview

      assert {:ok, detail} = Board.get_task(id, now: @now)
      assert status_row(detail.task.status) == @statuses[id], "task #{id}"
      assert detail.task.last_activity_at == last, "task #{id}"
      assert detail.task.current_activity == @current[id], "task #{id}"
      assert liveness_row(detail.task.liveness) == liveness, "task #{id}"
      assert Enum.map(detail.entries, &{&1.id, &1.kind}) == @threads[id], "task #{id}"
      assert groups(detail.call_groups) == expected_groups(id), "task #{id}"
    end
  end

  describe "a mirrored write" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp} do
      token = Path.join(tmp, "token")
      File.write!(token, "not-a-real-token\n")

      # The application's flow is disabled in test; stand an enabled one in
      # under its name, against the fake server.
      supervisor = CosmoHost.Continuum.Supervisor
      :ok = Supervisor.terminate_child(supervisor, CosmoHost.Continuum.Flow)
      # Runs after the test's supervised processes have stopped.
      on_exit(fn -> {:ok, _} = Supervisor.restart_child(supervisor, CosmoHost.Continuum.Flow) end)

      port = CosmoHost.TestNats.start!(self())
      start_supervised!({CosmoHost.Continuum.Flow, enabled: true, port: port, token_path: token})
      assert CosmoHost.Continuum.Flow.connected?()
      :ok
    end

    test "publishes its board event with an acked publish" do
      assert {:ok, _} = Board.import_payload(parity_payload())
      assert :ok = Board.Flow.publish(:mirror, :imported, nil)
      assert_receive {:nats_publish, "continuum.board.mirror.imported", _headers, body}
      assert %{"task_id" => nil} = Jason.decode!(body)
    end
  end
end
