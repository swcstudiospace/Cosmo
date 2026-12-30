defmodule CosmoHost.BoardWriteTest do
  # The canonical side and the in-memory store are process-global.
  use ExUnit.Case, async: false

  import CosmoHost.BoardFixture

  alias CosmoHost.Board
  alias CosmoHost.Board.{Flow, Ledger, Logic, Write}

  # The test config has no JetStream; every publish logs that.
  @moduletag :capture_log

  setup do
    previous = Application.fetch_env(:cosmo_host, Board)
    Application.delete_env(:cosmo_host, Board)
    Ledger.reset_memory()

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, Board, value)
        :error -> Application.delete_env(:cosmo_host, Board)
      end
    end)
  end

  defp host, do: Application.put_env(:cosmo_host, Board, canonical: :host)

  # Task 1 of the fixture is chained; chains only ever arrive by import.
  defp import_then_host(payload \\ payload()) do
    {:ok, _} = Board.import_payload(payload)
    host()
  end

  defp rows do
    for kind <- [:tasks, :waves, :entries], do: Ledger.all(kind)
  end

  defp detail(id) do
    {:ok, detail} = Board.get_task(id)
    detail
  end

  defp entry_of(task_id, id), do: Enum.find(detail(task_id).entries, &(&1.id == id))

  defp assert_chain_ok(task_id) do
    detail = detail(task_id)
    assert %{ok: true, reason: nil} = detail.chain
    detail
  end

  defp run_every_write(task_id) do
    assert {:ok, %{id: wave}} = Write.add_wave(task_id, %{"title" => "extra"})
    assert {:ok, %{}} = Write.set_wave_status(wave, "blocked")
    assert {:ok, %{id: _}} = Write.log_update(task_id, "halfway")
    assert {:ok, %{id: _}} = Write.post_reply(task_id, "thanks")

    assert {:ok, %{id: call}} =
             Write.start_call(task_id, %{"toolName" => "bash", "summary" => "run tests"})

    assert {:ok, %{}} = Write.heartbeat_call(task_id, call)

    assert {:ok, %{id: ^call}} =
             Write.complete_call(task_id, call, %{"body" => "passed", "toolStatus" => "ok"})

    {wave, call}
  end

  test "a created task carries its thread, waves and derived status through every write" do
    host()
    Flow.subscribe()

    assert {:ok, %{id: task}} =
             Write.create_task(%{
               "title" => "  Ship it  ",
               "prompt" => "do it",
               "upliftedPrompt" => "do it well",
               "waves" => [%{"title" => "one"}, %{"title" => "two", "status" => "pending"}]
             })

    assert_receive {:board, :task, :created, ^task}

    created = detail(task)
    assert created.task.title == "Ship it"
    assert created.task.status.status_line == "Wave 1 of 2 RUNNING — 0 of 2 waves ticked"

    assert Enum.map(created.entries, &{&1.kind, &1.author}) ==
             [{"prompt", "user"}, {"uplift", "agent"}]

    assert Enum.map(created.waves, &{&1.position, &1.status}) == [{1, "running"}, {2, "pending"}]

    {wave, call} = run_every_write(task)
    assert_receive {:board, :call, :completed, ^task}

    detail = detail(task)
    assert detail.chain.reason == "no-chain"
    assert detail.task.status.status_line == "Wave 3 of 3 BLOCKED — 0 of 3 waves ticked"

    assert [status] = Enum.filter(detail.entries, &(&1.kind == "status"))

    assert Logic.parse_wave_transition(status.body) ==
             %{position: 3, title: "extra", wave_id: wave, from: "running", to: "blocked"}

    assert %{tool_status: "ok", body: "passed", call_summary: "run tests"} =
             done =
             entry_of(task, call)

    assert done.completed_at && done.heartbeat_at && is_integer(done.duration_ms)
  end

  test "every write keeps an imported chain verifiable" do
    import_then_host()
    before = assert_chain_ok(1)
    run_every_write(1)

    after_writes = assert_chain_ok(1)
    assert after_writes.chain.entries_checked == before.chain.entries_checked + 4
    assert after_writes.task.chain_checkpoint == before.task.chain_checkpoint
  end

  test "a wave title cannot forge a transition" do
    host()

    {:ok, %{id: task}} =
      Write.create_task(%{
        "title" => "t",
        "prompt" => "p",
        "waves" => [%{"title" => "x [#99]: running → done\nWave 2 — y"}]
      })

    [wave] = detail(task).waves
    assert {:ok, %{}} = Write.set_wave_status(wave.id, "blocked")

    [status] = Enum.filter(detail(task).entries, &(&1.kind == "status"))
    refute status.body =~ "\n"
    refute status.body =~ "[#99]"

    assert %{wave_id: id, from: "running", to: "blocked"} =
             Logic.parse_wave_transition(status.body)

    assert id == wave.id
  end

  test "an unchanged wave status records nothing" do
    import_then_host()
    before = detail(1)

    assert {:ok, %{}} = Write.set_wave_status(2, "blocked")

    after_noop = detail(1)
    assert after_noop.entries == before.entries
    assert after_noop.waves == before.waves
    assert after_noop.task.updated_at != before.task.updated_at
  end

  test "a finished call cannot be completed or kept alive again" do
    host()
    {:ok, %{id: task}} = new_task()
    {:ok, %{id: call}} = Write.start_call(task, %{"toolName" => "bash", "summary" => "s"})
    {:ok, _} = Write.complete_call(task, call, %{"body" => "first", "toolStatus" => "error"})
    before = rows()

    assert {:error, :already_completed} =
             Write.complete_call(task, call, %{"body" => "second", "toolStatus" => "ok"})

    assert {:error, :already_completed} = Write.heartbeat_call(task, call)
    assert rows() == before
  end

  test "a call is only completed through its own task" do
    host()
    {:ok, %{id: task}} = new_task()
    {:ok, %{id: other}} = new_task()
    {:ok, %{id: call}} = Write.start_call(task, %{"toolName" => "bash", "summary" => "s"})

    assert {:error, :not_found} = Write.complete_call(other, call, %{"body" => "b"})
    assert {:error, :not_found} = Write.heartbeat_call(task, 999)
    assert entry_of(task, call).tool_status == "running"
  end

  test "a one-shot call is stored completed, with no duration unless given" do
    host()
    {:ok, %{id: task}} = new_task()
    attrs = %{"toolName" => "bash", "summary" => "s", "toolStatus" => "ok"}

    {:ok, %{id: untimed}} = Write.start_call(task, attrs)
    {:ok, %{id: timed}} = Write.start_call(task, Map.put(attrs, "durationMs", 12))

    assert %{tool_status: "ok", duration_ms: nil, body: "s"} = entry_of(task, untimed)
    assert entry_of(task, untimed).completed_at
    assert entry_of(task, timed).duration_ms == 12
  end

  test "completing a chained call reseals it and every later entry" do
    import_then_host()
    {:ok, %{id: call}} = Write.start_call(1, %{"toolName" => "bash", "summary" => "s"})
    {:ok, %{id: later}} = Write.log_update(1, "meanwhile")
    old_later = entry_of(1, later)

    assert {:ok, _} = Write.complete_call(1, call, %{"body" => "passed"})

    detail = assert_chain_ok(1)
    resealed = entry_of(1, later)
    assert resealed.prev_hash == entry_of(1, call).entry_hash
    assert resealed.prev_hash != old_later.prev_hash
    assert detail.task.chain_head_entry_id == later
    assert detail.task.chain_head_hash == resealed.entry_hash
  end

  test "completing a call that ran before the genesis moves the checkpoint and head" do
    running = entry(2, 1, "tool_call", "ran", %{"toolName" => "bash", "toolStatus" => "running"})

    {chain, entries} =
      chain_thread(
        [entry(1, 1, "prompt", "p"), running],
        [entry(3, 1, "chain_genesis", "chain started"), entry(4, 1, "note", "n")]
      )

    import_then_host(export([task(1, chain)], [], entries))
    before = assert_chain_ok(1).task

    assert {:ok, _} = Write.complete_call(1, 2, %{"body" => "passed", "toolStatus" => "ok"})

    task = assert_chain_ok(1).task
    assert task.chain_checkpoint != before.chain_checkpoint
    assert task.chain_head_hash != before.chain_head_hash
    assert task.chain_head_entry_id == 4
    assert entry_of(1, 3).prev_hash == task.chain_checkpoint
    assert %{entry_hash: nil, prev_hash: nil, body: "passed"} = entry_of(1, 2)
  end

  test "completing a call never reseals over a tampered entry" do
    import_then_host()
    {:ok, %{id: call}} = Write.start_call(1, %{"toolName" => "bash", "summary" => "s"})
    {:ok, %{id: later}} = Write.log_update(1, "what happened")
    :ok = Ledger.put(:entries, [%{entry_of(1, later) | body: "rewritten"}])
    {:ok, [before]} = Ledger.where(:tasks, :id, 1)
    {:ok, _} = Write.log_update(1, "written, head lost")
    :ok = Ledger.put(:tasks, [before])

    assert {:ok, _} = Write.complete_call(1, call, %{"body" => "passed"})

    assert %{tool_status: "ok", body: "passed"} = entry_of(1, call)
    refute detail(1).chain.ok
    # The lost tail is not adopted onto a chain that does not verify.
    {:ok, [task]} = Ledger.where(:tasks, :id, 1)
    assert task.chain_head_hash == before.chain_head_hash
    assert task.chain_head_entry_id == before.chain_head_entry_id
  end

  test "a write succeeds while PubSub is down" do
    host()
    child = Phoenix.PubSub.child_spec(name: CosmoHost.PubSub).id
    # Processes in the agent tree subscribe to PubSub. With it gone they are
    # killed and cannot start again, which can take the application down before
    # it is back, so that tree is stopped first.
    agents = CosmoHost.AgentKeeper
    :ok = Supervisor.terminate_child(CosmoHost.Supervisor, agents)
    :ok = Supervisor.terminate_child(CosmoHost.Supervisor, child)

    on_exit(fn ->
      {:ok, _} = Supervisor.restart_child(CosmoHost.Supervisor, child)
      {:ok, _} = Supervisor.restart_child(CosmoHost.Supervisor, agents)
    end)

    assert {:ok, %{id: id}} = new_task()
    assert {:ok, _} = Board.get_task(id)
  end

  test "a mistyped canonical side refuses imports and writes" do
    Application.put_env(:cosmo_host, Board, canonical: :hots)

    assert Board.import_payload(payload()) == {:error, {:invalid_canonical, :hots}}
    assert new_task() == {:error, {:invalid_canonical, :hots}}
    assert {:ok, []} = Ledger.all(:tasks)
  end

  test "completing a call adopts an entry whose head write was lost, then reseals" do
    import_then_host()
    {:ok, %{id: call}} = Write.start_call(1, %{"toolName" => "bash", "summary" => "s"})
    {:ok, [before]} = Ledger.where(:tasks, :id, 1)
    {:ok, _} = Write.log_update(1, "written, head lost")
    :ok = Ledger.put(:tasks, [before])

    assert {:ok, _} = Write.complete_call(1, call, %{"body" => "passed"})
    assert_chain_ok(1)
  end

  test "an append adopts an entry whose head write was lost" do
    import_then_host()
    {:ok, [before]} = Ledger.where(:tasks, :id, 1)
    {:ok, _} = Write.log_update(1, "written, head lost")
    :ok = Ledger.put(:tasks, [before])

    assert {:ok, _} = Write.log_update(1, "next")
    assert_chain_ok(1)
  end

  test "concurrent appends to a chained task keep ids unique and the chain intact" do
    import_then_host()
    before = detail(1).chain.entries_checked

    ids =
      1..25
      |> Task.async_stream(&Write.log_update(1, "update #{&1}"), max_concurrency: 25)
      |> Enum.map(fn {:ok, {:ok, %{id: id}}} -> id end)

    assert length(Enum.uniq(ids)) == 25
    assert assert_chain_ok(1).chain.entries_checked == before + 25
  end

  test "nothing is written while the Space is canonical" do
    {:ok, _} = Board.import_payload(payload())
    before = rows()

    for result <- [
          new_task(),
          Write.add_wave(1, %{"title" => "w"}),
          Write.set_wave_status(2, "done"),
          Write.log_update(1, "b"),
          Write.post_reply(1, "b"),
          Write.start_call(1, %{"toolName" => "bash", "summary" => "s"}),
          Write.complete_call(1, 4, %{"body" => "b"}),
          Write.heartbeat_call(1, 4)
        ] do
      assert result == {:error, :space_is_canonical}
    end

    assert rows() == before
  end

  test "input outside the console's limits is refused and writes nothing" do
    host()

    assert {:error, {:invalid, messages}} =
             Write.create_task(%{
               "title" => String.duplicate("x", 161),
               "prompt" => "  ",
               "slaLimitMinutes" => 10_081,
               "waves" => [%{"title" => "w", "status" => "waiting"}]
             })

    assert Enum.map(messages, &(&1 |> String.split(" ") |> hd())) ==
             ~w(title prompt slaLimitMinutes waves)

    assert {:error, {:invalid, _}} =
             Write.create_task(%{"title" => "t", "prompt" => "p", "waves" => []})

    assert {:error, {:invalid, _}} = Write.log_update(1, "nul \0 byte")
    assert {:error, {:invalid, _}} = Write.set_wave_status(1, nil)
    assert rows() == [{:ok, []}, {:ok, []}, {:ok, []}]
  end

  test "an unknown task or wave is not found" do
    host()

    assert {:error, :not_found} = Write.add_wave(9, %{"title" => "w"})
    assert {:error, :not_found} = Write.set_wave_status(9, "done")
    assert {:error, :not_found} = Write.log_update(9, "b")
  end

  # The memory store cannot fail a put, so a failed write is the state it
  # leaves: the rows it never got to are removed.
  defp lose(kind, rows), do: :ok = Ledger.delete(kind, Enum.map(rows, & &1.id))

  test "a create whose waves were lost is finished by a retry under its key" do
    host()
    {:ok, %{id: task}} = new_task("k")
    lose(:waves, detail(task).waves)
    Flow.subscribe()

    assert {:ok, %{id: ^task}} = new_task("k")
    assert_receive {:board, :task, :created, ^task}

    assert [%{title: "w", position: 1}] = detail(task).waves
    assert [%{kind: "prompt"}] = detail(task).entries
    assert {:ok, [_]} = Ledger.all(:tasks)

    before = rows()
    assert {:ok, %{id: ^task}} = new_task("k")
    assert rows() == before
  end

  test "ids reserved by a key are not handed to another write" do
    host()
    {:ok, %{id: first}} = new_task("k")
    lose(:entries, detail(first).entries)
    lose(:waves, detail(first).waves)
    {:ok, tasks} = Ledger.all(:tasks)
    lose(:tasks, tasks)

    {:ok, %{id: other}} = new_task()
    assert other != first
    untouched = detail(other)

    assert {:ok, %{id: retried}} = new_task("k")
    assert retried != other
    assert detail(other).waves == untouched.waves
    assert length(detail(retried).waves) == 1
  end

  test "a repeated key answers the same wave, entry and call" do
    host()
    {:ok, %{id: task}} = new_task()

    for write <- [
          &Write.add_wave(task, %{"title" => "w2"}, &1),
          &Write.log_update(task, "halfway", &1),
          &Write.post_reply(task, "thanks", &1),
          &Write.start_call(task, %{"toolName" => "bash", "summary" => "s"}, &1)
        ] do
      assert {:ok, %{id: id}} = write.("k")
      before = rows()
      assert {:ok, %{id: ^id}} = write.("k")
      assert rows() == before
    end
  end

  test "a key is scoped to its task and the first payload wins" do
    host()
    {:ok, %{id: task}} = new_task()
    {:ok, %{id: other}} = new_task()

    {:ok, %{id: id}} = Write.log_update(task, "first", "k")
    assert {:ok, %{id: ^id}} = Write.log_update(task, "second", "k")
    assert entry_of(task, id).body == "first"

    assert {:ok, %{id: elsewhere}} = Write.log_update(other, "first", "k")
    assert elsewhere != id
  end

  test "a retried append whose entry was lost keeps the chain intact" do
    import_then_host()
    {:ok, [before]} = Ledger.where(:tasks, :id, 1)
    {:ok, %{id: lost}} = Write.log_update(1, "lost", "k")
    lose(:entries, [%{id: lost}])
    :ok = Ledger.put(:tasks, [before])
    {:ok, %{id: between}} = Write.log_update(1, "between")
    assert between > lost

    assert {:ok, %{id: retried}} = Write.log_update(1, "lost", "k")
    assert retried > between
    assert entry_of(1, retried).body == "lost"
    assert_chain_ok(1)
  end

  test "a replayed append adopts its entry when the head write was lost" do
    import_then_host()
    {:ok, [before]} = Ledger.where(:tasks, :id, 1)
    {:ok, %{id: id}} = Write.log_update(1, "written, head lost", "k")
    :ok = Ledger.put(:tasks, [before])

    assert {:ok, %{id: ^id}} = Write.log_update(1, "written, head lost", "k")
    assert assert_chain_ok(1).task.chain_head_entry_id == id
  end

  test "an empty or oversized key is refused and writes nothing" do
    host()

    for key <- ["", String.duplicate("k", 201)] do
      assert {:error, {:invalid, ["Idempotency-Key " <> _]}} = new_task(key)
    end

    assert rows() == [{:ok, []}, {:ok, []}, {:ok, []}]
  end

  test "/metrics shows an old or unfinished mirror only while the Space is canonical" do
    refute metrics() =~ ~r/^cosmo_board_mirror_age_seconds \d/m

    {:ok, _} = Board.import_payload(payload())
    assert metrics() =~ ~r/^cosmo_board_mirror_age_seconds \d+$/m
    assert metrics() =~ ~r/^cosmo_board_mirror_incomplete 0$/m

    {:ok, [stamp]} = Ledger.all(:mirror)
    :ok = Ledger.put(:mirror, [%{stamp | pending_exported_at: stamp.exported_at}])
    assert metrics() =~ ~r/^cosmo_board_mirror_incomplete 1$/m

    host()
    refute metrics() =~ ~r/^cosmo_board_mirror_\w+ \d/m
  end

  defp metrics, do: IO.iodata_to_binary(CosmoHost.Metrics.render())

  defp new_task(key \\ nil) do
    attrs = %{"title" => "t", "prompt" => "p", "waves" => [%{"title" => "w"}]}
    Write.create_task(attrs, key)
  end
end
