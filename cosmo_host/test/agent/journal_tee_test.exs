defmodule CosmoHost.Agent.Journal.TeeTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal}
  alias CosmoHost.Agent.Journal.{Audit, Tee}
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.TestDatabend

  @moduletag :capture_log

  defmodule Model do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(_request, reply_to, ref) do
      reply = %{stop: "end", text: "done", calls: [], usage: nil}
      send(reply_to, {:agent_model, ref, {:ok, reply}})
      :ok
    end
  end

  # The native scanner, running `:between_writes` once, as the next frame is made.
  defmodule Interrupting do
    @moduledoc false

    def journal_scan(bytes), do: CosmoHost.Native.journal_scan(bytes)
    def journal_followed(bytes, at), do: CosmoHost.Native.journal_followed(bytes, at)

    def journal_header(payload) do
      case Application.get_env(:cosmo_host, :between_writes) do
        nil ->
          :ok

        write ->
          Application.delete_env(:cosmo_host, :between_writes)
          write.()
      end

      CosmoHost.Native.journal_header(payload)
    end
  end

  setup do
    # Unique to this run: `:tmp_dir` is the same path for every run of the suite on
    # this checkout, so two of them at once would delete each other's journals.
    name = "cosmo-tee-#{System.pid()}-#{System.unique_integer([:positive])}"
    tmp = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(tmp)
    previous_dir = Application.get_env(:cosmo_host, :agent_journal_dir)
    previous_ledger = Application.get_env(:cosmo_host, Ledger)
    Application.put_env(:cosmo_host, :agent_journal_dir, Path.join(tmp, "journal"))

    on_exit(fn ->
      for {_, pid, _, _} <-
            DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)

      Application.put_env(:cosmo_host, Ledger, previous_ledger)
      # What is still queued is dropped now that the ledger is off again.
      _ = Audit.flush()
      Application.put_env(:cosmo_host, :agent_journal_dir, previous_dir)
      File.rm_rf!(tmp)
    end)

    %{tmp_dir: tmp}
  end

  defp outage(tmp) do
    password = Path.join(tmp, "password")
    File.write!(password, "not-a-real-password\n")

    Application.put_env(:cosmo_host, Ledger,
      enabled: true,
      url: "http://127.0.0.1:1",
      password_path: password
    )
  end

  defp row(id, entry) do
    seq = entry["seq"] |> Integer.to_string() |> String.pad_leading(10, "0")
    detail = Jason.encode!(entry)

    [
      "rcpt-agent-#{id}-#{seq}",
      "ts",
      "agent/#{id}",
      "omega-host",
      "agent.journal",
      "OK",
      detail
    ]
  end

  test "the ledger copy is starred and the disk journal stays exact", %{tmp_dir: tmp} do
    token = "ghp_" <> String.duplicate("a1B2", 9)
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "REPLACE INTO", do: send(test, {:receipt, sql})
      []
    end)

    call = %{"id" => "c1", "name" => "deploy", "args" => %{"command" => "push " <> token}}
    entry = %{"seq" => 1, "kind" => "assistant", "turn" => 1, "text" => "", "calls" => [call]}

    assert :ok = Tee.append("agt-redacted", [entry])
    :ok = Journal.File.close("agt-redacted")
    assert :ok = Audit.flush()

    assert_received {:receipt, sql}
    refute sql =~ token
    assert sql =~ "push ghp_****"
    assert sql =~ "redacted"
    assert {:ok, [^entry]} = Journal.File.load("agt-redacted")
  end

  test "a session with the default tools is revived from the ledger copy", %{tmp_dir: tmp} do
    {:ok, store} = Elixir.Agent.start_link(fn -> %{} end)

    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "REPLACE INTO" ->
          [_, receipt, detail] =
            Regex.run(~r/VALUES \('([^']*)'.*'agent\.journal', 'OK', '(.*)'\)\z/s, sql)

          detail = Regex.replace(~r/\\(.)/s, detail, "\\1")
          Elixir.Agent.update(store, &Map.put(&1, receipt, detail))
          []

        sql =~ "receipt_id > ''" ->
          for {receipt, detail} <- Enum.sort(Elixir.Agent.get(store, & &1)) do
            [receipt, "ts", "agent/x", "omega-host", "agent.journal", "OK", detail]
          end

        true ->
          []
      end
    end)

    {:ok, id} = Agent.open_session(provider: Model, journal: Tee, graph: Graph.Memory)
    assert :ok = Audit.flush()

    :ok = DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, Agent.whereis(id))
    :ok = Journal.File.close(id)
    File.rm_rf!(Path.join(tmp, "journal"))

    assert {:ok, _pid} = Agent.revive(id, provider: Model, journal: Tee, graph: Graph.Memory)
  end

  test "a call restored from a redacted ledger copy is not executed", %{tmp_dir: tmp} do
    id = "agt-fromredacted"
    test = self()
    call = %{"id" => "c1", "name" => "deploy", "args" => %{"command" => "push ****"}}
    input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}

    records =
      [
        %{"kind" => "session", "turn" => 0, "title" => "t", "tools" => ["deploy"]},
        Map.merge(input, %{"kind" => "queued", "turn" => 0}),
        %{"kind" => "turn_start", "turn" => 1, "node_id" => "n"},
        Map.merge(input, %{"kind" => "input", "turn" => 1}),
        %{"kind" => "assistant", "turn" => 1, "text" => "", "calls" => [call]},
        Map.merge(call, %{"kind" => "approval", "turn" => 1})
      ]
      |> Enum.with_index(1)
      |> Enum.map(fn {record, seq} ->
        record = Map.merge(record, %{"seq" => seq, "at" => "2026-01-01T00:00:00Z"})

        if record["kind"] in ["assistant", "approval"],
          do: Map.put(record, "redacted", true),
          else: record
      end)

    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "REPLACE INTO" -> []
        sql =~ "receipt_id > ''" -> Enum.map(records, &row(id, &1))
        true -> []
      end
    end)

    deploy = %{
      name: "deploy",
      class: "execute",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "deploy",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _ctx ->
        send(test, :deployed)
        {:ok, "deployed"}
      end
    }

    :ok = Agent.subscribe(id)

    {:ok, _pid} =
      Agent.revive(id, provider: Model, tools: [deploy], journal: Tee, graph: Graph.Memory)

    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000
    refute_received :deployed
    {:ok, transcript} = Agent.transcript(id)

    assert [%{"content" => "not executed: arguments were redacted"}] =
             Enum.filter(transcript, &(&1["kind"] == "tool_result"))
  end

  test "a new session keeps its history on disk unless another journal is configured" do
    previous = Application.get_env(:cosmo_host, :agent_journal)
    Application.delete_env(:cosmo_host, :agent_journal)
    on_exit(fn -> Application.put_env(:cosmo_host, :agent_journal, previous) end)

    {:ok, id} = Agent.open_session(provider: Model, tools: [])

    assert {:ok, [%{"kind" => "session"} | _]} = Journal.File.load(id)
  end

  test "a ledger outage does not fail a session, and the ledger gets it all later",
       %{tmp_dir: tmp} do
    outage(tmp)

    {:ok, id} =
      Agent.open_session(provider: Model, tools: [], journal: Tee, graph: Graph.Memory)

    :ok = Agent.subscribe(id)
    {:ok, _input} = Agent.submit(id, "go")

    assert_receive {:agent_event, ^id, %{"kind" => "turn_end", "completed" => true}}, 2_000
    assert {:ok, %{"state" => "idle"}} = Agent.status(id)
    {:ok, records} = Tee.load(id)
    assert {:error, _} = Audit.flush()

    test = self()

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "REPLACE INTO", do: send(test, {:receipt, sql})
      []
    end)

    assert :ok = Audit.flush()

    for %{"seq" => seq} <- records do
      receipt = "rcpt-agent-#{id}-" <> String.pad_leading(Integer.to_string(seq), 10, "0")
      assert_received {:receipt, sql}
      assert sql =~ receipt
    end

    # Sent once: nothing is left.
    assert :ok = Audit.flush()
    refute_received {:receipt, _}
  end

  test "a session that is only in the ledger loads, and goes on from disk", %{tmp_dir: tmp} do
    id = "agt-ledgeronly"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "old", "tools" => []}
    note = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "r"}

    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "REPLACE INTO" -> []
        sql =~ "receipt_id > ''" -> [row(id, first), row(id, note)]
        true -> []
      end
    end)

    assert {:ok, [^first, ^note]} = Tee.load(id)

    # The ledger goes away: the session goes on all the same.
    outage(tmp)
    later = %{"seq" => 3, "kind" => "note", "turn" => 0, "reason" => "later"}
    assert :ok = Tee.append(id, [later])
    :ok = Journal.File.close(id)

    assert {:ok, [^first, ^note, ^later]} = Journal.File.load(id)
  end

  test "entries only the ledger has beyond the disk journal are appended to it on load",
       %{tmp_dir: tmp} do
    id = "agt-rolledback"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "t", "tools" => []}
    later = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "written by the old host"}
    :ok = Journal.File.append(id, [first])
    :ok = Journal.File.close(id)

    outage(tmp)
    assert {:ok, [^first]} = Tee.load(id)

    test = self()
    last_on_disk = "receipt_id > 'rcpt-agent-#{id}-0000000001'"

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "REPLACE INTO", do: send(test, :copied_back)
      if sql =~ last_on_disk, do: [row(id, later)], else: []
    end)

    assert {:ok, [^first, ^later]} = Tee.load(id)
    assert {:ok, [^first, ^later]} = Journal.File.load(id)
  end

  test "repair restores later entries from the ledger, and cuts nothing without it",
       %{tmp_dir: tmp} do
    id = "agt-repaired"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "t", "tools" => []}
    second = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "lost to a bad sector"}
    third = %{"seq" => 3, "kind" => "note", "turn" => 0, "reason" => "behind the damage"}
    for entry <- [first, second, third], do: :ok = Journal.File.append(id, [entry])
    :ok = Journal.File.close(id)

    # A payload byte of the second frame.
    log = Path.join([Application.get_env(:cosmo_host, :agent_journal_dir), id, "journal.log"])
    <<size::32, _::binary>> = bytes = File.read!(log)
    at = 12 + size + 14
    <<head::binary-size(^at), byte, rest::binary>> = bytes
    damaged = head <> <<Bitwise.bxor(byte, 1)>> <> rest
    File.write!(log, damaged)

    # On, and not answering.
    outage(tmp)
    assert {:error, {:ledger_unavailable, _}} = Tee.repair(id)
    assert File.read!(log) == damaged

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "receipt_id > 'rcpt-agent-#{id}-0000000001'",
        do: [row(id, second), row(id, third)],
        else: []
    end)

    assert {:ok, %{"kept_entries" => 1, "restored" => 2}} = Tee.repair(id)
    assert {:ok, [^first, ^second, ^third, %{"kind" => "gave_up"}]} = Journal.File.load(id)
  end

  test "ledger entries that cannot be written to disk fail the load, another writer or not",
       %{tmp_dir: tmp} do
    id = "agt-unwritable"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "t", "tools" => []}
    later = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "r"}
    :ok = Journal.File.append(id, [first])
    :ok = Journal.File.close(id)

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "receipt_id > 'rcpt-agent-#{id}-0000000001'", do: [row(id, later)], else: []
    end)

    log = Path.join([tmp, "journal", id, "journal.log"])
    # Read-only: the journal loads, and nothing can be appended to it.
    File.chmod!(log, 0o400)
    assert {:error, :locked} = hold_writer(id, fn -> Tee.load(id) end)
    assert {:error, :eacces} = Tee.load(id)
  end

  # Runs `fun` while another process holds the session's writer lease.
  defp hold_writer(id, fun) do
    test = self()
    dir = Path.join(Application.get_env(:cosmo_host, :agent_journal_dir), id)

    holder =
      spawn_link(fn ->
        {:ok, lease} = Journal.Lease.acquire(dir)
        send(test, :held)

        receive do
          :release -> send(test, {:released, Journal.Lease.release(lease)})
        end
      end)

    assert_receive :held
    result = fun.()
    send(holder, :release)
    assert_receive {:released, :ok}
    result
  end

  test "a session that cannot be copied holds no other back", %{tmp_dir: tmp} do
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "REPLACE INTO" and sql =~ "agt-bad" ->
          send(test, :refused)
          {:error, "refused"}

        sql =~ "REPLACE INTO" ->
          send(test, :copied)
          []

        true ->
          []
      end
    end)

    note = [%{"seq" => 1, "kind" => "session", "turn" => 0}]
    :ok = Tee.append("agt-bad", note)

    # After the fourth refusal its next try is two seconds away.
    for _ <- 1..4, do: assert_receive(:refused, 3_000)

    :ok = Tee.append("agt-good", note)
    assert_receive :copied, 1_000
    File.rm_rf!(Path.join([tmp, "journal", "agt-bad"]))
  end

  test "a ledger that hangs does not hold a load", %{tmp_dir: tmp} do
    previous = Application.get_env(:cosmo_host, :agent_ledger_read_ms)
    Application.put_env(:cosmo_host, :agent_ledger_read_ms, 50)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_ledger_read_ms, previous),
        else: Application.delete_env(:cosmo_host, :agent_ledger_read_ms)
    end)

    TestDatabend.start!(tmp, fn _sql ->
      Process.sleep(1_000)
      []
    end)

    assert {:error, :timeout} = Tee.load("agt-hung")
  end

  test "an emptied journal leaves no mark that would skip a later entry", %{tmp_dir: tmp} do
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "REPLACE INTO", do: send(test, {:receipt, sql})
      []
    end)

    id = "agt-emptied"
    entry = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "a"}
    :ok = Tee.append(id, [entry])
    :ok = Journal.File.close(id)
    assert_receive {:receipt, _}, 1_000
    assert :ok = Audit.flush()

    File.write!(Path.join([tmp, "journal", id, "journal.log"]), "")
    Audit.dirty(id)
    assert :ok = Audit.flush()

    # As long as the one it replaces, so it ends where the old mark was.
    :ok = Tee.append(id, [%{entry | "title" => "b"}])
    assert_receive {:receipt, sql}, 1_000
    assert sql =~ ~s("title":"b")
  end

  test "a journal that shrinks while it is read stays within the contract", %{tmp_dir: tmp} do
    id = "agt-shrinking"
    :ok = Journal.File.append(id, [%{"seq" => 1, "kind" => "session"}])
    :ok = Journal.File.close(id)
    log = Path.join([tmp, "journal", id, "journal.log"])
    whole = File.read!(log)
    long = String.duplicate(whole, 20)

    shrinking =
      spawn_link(fn ->
        Stream.repeatedly(fn ->
          File.write!(log, long)
          File.write!(log, whole)
        end)
        |> Stream.run()
      end)

    for _ <- 1..5_000 do
      result = Journal.File.frames_after(id, byte_size(whole))
      assert match?({:ok, _}, result) or result == :reset or match?({:error, _}, result)
    end

    Process.unlink(shrinking)
    Process.exit(shrinking, :kill)
  end

  test "writers of the ledger mark do not take each other's draft" do
    id = "agt-marks"
    :ok = Journal.File.append(id, [%{"seq" => 1, "kind" => "session"}])
    :ok = Journal.File.close(id)

    results =
      1..16
      |> Enum.map(fn n ->
        Task.async(fn -> for _ <- 1..50, do: Journal.File.put_ack(id, n) end)
      end)
      |> Task.await_many(10_000)
      |> List.flatten()

    assert Enum.uniq(results) == [:ok]
    assert Journal.File.ack(id) in 1..16
  end

  test "a copy that could not list the journals at start is tried again", %{tmp_dir: tmp} do
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "REPLACE INTO" and sql =~ "agt-boot", do: send(test, :copied)
      []
    end)

    :ok = Journal.File.append("agt-boot", [%{"seq" => 1, "kind" => "session"}])
    :ok = Journal.File.close("agt-boot")

    good = Application.get_env(:cosmo_host, :agent_journal_dir)
    bad = Path.join(tmp, "not-a-directory")
    File.write!(bad, "")
    Application.put_env(:cosmo_host, :agent_journal_dir, bad)

    supervisor = CosmoHost.Agent.Supervisor
    :ok = Supervisor.terminate_child(supervisor, Audit)
    {:ok, _pid} = Supervisor.restart_child(supervisor, Audit)
    _ = :sys.get_state(Audit)
    Application.put_env(:cosmo_host, :agent_journal_dir, good)

    assert_receive :copied, 3_000
  end

  test "a journal that appears while the ledger is read is what loads", %{tmp_dir: tmp} do
    id = "agt-appeared"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "t", "tools" => []}
    on_disk = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "written meanwhile"}

    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "receipt_id > ''" ->
          :ok = Journal.File.append(id, [first, on_disk])
          :ok = Journal.File.close(id)
          [row(id, first)]

        true ->
          []
      end
    end)

    assert {:ok, [^first, ^on_disk]} = Tee.load(id)
  end

  test "no other writer gets between the ledger entries and the mark over them",
       %{tmp_dir: tmp} do
    id = "agt-between"
    first = %{"seq" => 1, "kind" => "session", "turn" => 0, "title" => "t", "tools" => []}
    newer = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "old host"}
    other = %{"seq" => 2, "kind" => "note", "turn" => 0, "reason" => "another writer"}
    :ok = Journal.File.append(id, [first])
    :ok = Journal.File.close(id)

    TestDatabend.start!(tmp, fn sql ->
      if sql =~ "receipt_id > 'rcpt-agent-#{id}-0000000001'", do: [row(id, newer)], else: []
    end)

    test = self()

    Application.put_env(:cosmo_host, :agent_journal_native, Interrupting)

    Application.put_env(:cosmo_host, :between_writes, fn ->
      writer =
        Task.async(fn ->
          result = Journal.File.append(id, [other])
          _ = Journal.File.close(id)
          result
        end)

      send(test, {:other_writer, Task.await(writer)})
    end)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :agent_journal_native)
      Application.delete_env(:cosmo_host, :between_writes)
    end)

    assert {:ok, [^first, ^newer]} = Tee.load(id)
    assert_received {:other_writer, {:error, :locked}}
    assert {:ok, [^first, ^newer]} = Journal.File.load(id)
  end
end
