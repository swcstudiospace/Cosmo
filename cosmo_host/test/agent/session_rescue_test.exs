defmodule CosmoHost.Agent.SessionRescueTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{
    Journal,
    Provider.Scripted,
    SessionRescue
  }

  alias CosmoHost.Agent

  # A journal double standing in for the two stores of the A-09 gap:
  # while `:a6_store_mode` is `:a` everything delegates to Journal.Memory
  # (store A); once flipped to `:replaced`, appends fail the way a
  # replaced store's would and loads read store B (a file journal in a
  # fresh directory) — which has never seen the session's entries.
  defmodule ReplaceableJournal do
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    defp mode, do: Application.get_env(:cosmo_host, :a6_store_mode, :a)

    @impl true
    def append(session, records) do
      case mode() do
        :a -> Journal.Memory.append(session, records)
        :replaced -> {:error, :store_replaced}
      end
    end

    @impl true
    def load(session) do
      case mode() do
        :a -> Journal.Memory.load(session)
        :replaced -> Journal.File.load(session)
      end
    end

    @impl true
    def sessions, do: Journal.Memory.sessions()

    @impl true
    def search(query, opts), do: Journal.Memory.search(query, opts)
  end

  defmodule FailingJournal do
    @behaviour CosmoHost.Agent.Journal

    @impl true
    def append(_session, _records), do: {:error, :down}
    @impl true
    def load(_session), do: {:ok, []}
    @impl true
    def sessions, do: []
    @impl true
    def search(_query, _opts), do: []
  end

  setup do
    base =
      Path.join(
        System.tmp_dir!(),
        "rescue-test-#{System.unique_integer([:positive])}"
      )

    rescue_dir = Path.join(base, "rescue")
    journal_dir = Path.join(base, "journal-b")

    previous = %{
      rescue: Application.get_env(:cosmo_host, :agent_rescue_dir),
      journal: Application.get_env(:cosmo_host, :agent_journal_dir),
      mode: Application.get_env(:cosmo_host, :a6_store_mode)
    }

    Application.put_env(:cosmo_host, :agent_rescue_dir, rescue_dir)
    Application.put_env(:cosmo_host, :agent_journal_dir, journal_dir)
    Application.put_env(:cosmo_host, :a6_store_mode, :a)

    on_exit(fn ->
      for {key, env} <- [
            rescue: :agent_rescue_dir,
            journal: :agent_journal_dir,
            mode: :a6_store_mode
          ] do
        if previous[key],
          do: Application.put_env(:cosmo_host, env, previous[key]),
          else: Application.delete_env(:cosmo_host, env)
      end

      File.rm_rf!(base)
    end)

    {:ok, base: base, rescue_dir: rescue_dir, journal_dir: journal_dir}
  end

  defp stamped(seq, text) do
    %{
      "kind" => "input",
      "content" => text,
      "seq" => seq,
      "turn" => seq,
      "at" => "2026-01-01T00:00:00Z"
    }
  end

  test "diverted entries are pending until the journal holds them" do
    id = "agt-rescue-unit"
    entries = [stamped(1, "one"), stamped(2, "two")]

    assert :ok = SessionRescue.divert(id, entries)
    assert SessionRescue.pending(id) == {:ok, entries}
    assert SessionRescue.rescued?(id)

    # Diverting the same stamped entries again does not duplicate them.
    assert :ok = SessionRescue.divert(id, entries)
    assert SessionRescue.pending(id) == {:ok, entries}
  end

  test "reconcile appends what the journal lacks and retires the file" do
    id = "agt-rescue-unit"
    :ok = SessionRescue.divert(id, [stamped(1, "one"), stamped(2, "two")])
    :ok = Journal.Memory.append(id, [stamped(1, "one")])

    assert {:ok, merged} = SessionRescue.reconcile(id, Journal.Memory, [stamped(1, "one")])
    assert Enum.map(merged, & &1["content"]) == ["one", "two"]
    assert {:ok, stored} = Journal.Memory.load(id)
    assert Enum.map(stored, & &1["seq"]) == [1, 2]
    refute SessionRescue.rescued?(id)
  end

  test "reconcile with nothing missing just retires the file" do
    id = "agt-rescue-unit"
    records = [stamped(1, "one")]
    :ok = SessionRescue.divert(id, records)

    assert {:ok, ^records} = SessionRescue.reconcile(id, Journal.Memory, records)
    refute SessionRescue.rescued?(id)
  end

  test "a failed reconcile keeps the file and the records untouched" do
    id = "agt-rescue-unit"
    :ok = SessionRescue.divert(id, [stamped(1, "one")])

    assert {:ok, []} = SessionRescue.reconcile(id, FailingJournal, [])
    assert SessionRescue.rescued?(id)
    assert SessionRescue.pending(id) == {:ok, [stamped(1, "one")]}
  end

  test "a divergent entry at a reused seq keeps the rescue file" do
    # F-4: the journal holds a DIFFERENT entry at the rescued seq
    # (seq reuse after replacement). Retiring would drop the rescued
    # entry silently; the file stays and the journal is untouched.
    id = "agt-rescue-conflict"
    :ok = SessionRescue.divert(id, [stamped(1, "rescued words")])
    held = [stamped(1, "other words")]

    assert {:ok, ^held} = SessionRescue.reconcile(id, Journal.Memory, held)
    assert SessionRescue.rescued?(id)
    assert SessionRescue.pending(id) == {:ok, [stamped(1, "rescued words")]}
  end

  test "rescue files are private from the moment they are created", %{rescue_dir: dir} do
    # F-3: mode 0600 on the file and 0700 on the directory.
    id = "agt-rescue-perms"
    :ok = SessionRescue.divert(id, [stamped(1, "one")])

    assert File.stat!(SessionRescue.path(id)).mode |> Bitwise.band(0o777) == 0o600
    assert File.stat!(dir).mode |> Bitwise.band(0o777) == 0o700
  end

  test "stale/1 lists rescue files past the retention window", %{rescue_dir: dir} do
    id = "agt-rescue-stale"
    :ok = SessionRescue.divert(id, [stamped(1, "one")])
    path = SessionRescue.path(id)
    assert Path.dirname(path) == dir

    assert SessionRescue.stale(retention_ms: 999_999_999_999) == []

    old = {{2020, 1, 1}, {0, 0, 0}}
    File.touch!(path, old)

    assert [%{"path" => ^path, "stale" => true, "entries" => 1}] =
             SessionRescue.stale(retention_ms: 60_000)
  end

  # ---------------------------------------------------------------
  # The live gap: persist fails against a replaced store, the process
  # dies, the session revives against the replacement store.

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp eventually(fun, attempts \\ 60)
  defp eventually(fun, 0), do: fun.()

  defp eventually(fun, attempts) do
    case fun.() do
      nil ->
        Process.sleep(50)
        eventually(fun, attempts - 1)

      value ->
        value
    end
  end

  test "entries pending against a replaced store survive into the revived session" do
    start_supervised!({Scripted, [reply("first answer"), reply("second answer")]})

    assert {:ok, id} =
             Agent.open_session(
               provider: Scripted,
               tools: [],
               journal: ReplaceableJournal,
               graph: CosmoHost.Agent.Graph.Memory
             )

    :ok = Agent.subscribe(id)

    on_exit(fn ->
      if pid = Agent.whereis(id), do: GenServer.stop(pid)
    end)

    assert {:ok, _turn} = Agent.submit(id, "first")
    assert_receive {:agent_event, _id, %{"kind" => "turn_end"}}, 5_000

    # The store is replaced underneath the live session: the next turn's
    # journal append fails, the session stalls, and the stamped input is
    # diverted to the rescue file.
    Application.put_env(:cosmo_host, :a6_store_mode, :replaced)

    # The submit itself surfaces the failed persist — and the session
    # diverts the stamped input before it stalls.
    assert {:error, :journal_unavailable} = Agent.submit(id, "second")

    pending =
      eventually(fn ->
        case SessionRescue.pending(id) do
          {:ok, []} -> nil
          {:ok, entries} -> entries
        end
      end)

    assert Enum.map(pending, & &1["content"]) == ["second"]

    # Store B has never seen either turn: without the rescue the second
    # input is simply gone (the A-09 gap, proven against the live path).
    assert {:ok, []} = Journal.File.load(id)

    GenServer.stop(Agent.whereis(id))

    # Revive against the replacement store: load reconciles the rescue
    # file into it before the session continues.
    assert {:ok, _pid} =
             Agent.revive(id,
               provider: Scripted,
               tools: [],
               journal: Journal.File,
               graph: CosmoHost.Agent.Graph.Memory
             )

    assert {:ok, stored} = Journal.File.load(id)
    contents = Enum.map(stored, & &1["content"])
    assert "second" in contents
    refute SessionRescue.rescued?(id)

    assert {:ok, transcript} = Agent.transcript(id)
    assert Enum.any?(transcript, &(&1[:content] == "second" or &1["content"] == "second"))

    GenServer.stop(Agent.whereis(id))
  end
end
