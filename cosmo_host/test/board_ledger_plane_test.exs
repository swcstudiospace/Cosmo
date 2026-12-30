defmodule CosmoHost.BoardLedgerPlaneTest do
  # Ledger plane branches against a fake plane recording the SQL:
  # DDL splitting, REPLACE/esc/wave_position, keyset pagination,
  # plane delete. async: false because it sets the plane config.
  use ExUnit.Case, async: false

  alias CosmoHost.Board
  alias CosmoHost.Board.Ledger

  @at "2026-12-01T10:00:00.250Z"

  defmodule FakePlane do
    def child_spec(arg), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}}

    def start_link(_) do
      state = %{execs: [], queries: [], responses: [], fail_on: nil}
      Agent.start_link(fn -> state end, name: __MODULE__)
    end

    def enabled?, do: true
    def esc(value), do: CosmoHost.Continuum.Ledger.esc(value)

    def exec(sql) do
      Agent.get_and_update(__MODULE__, fn s ->
        failed? = s.fail_on != nil and String.starts_with?(sql, s.fail_on)
        result = if failed?, do: {:error, :plane_down}, else: :ok
        {result, %{s | execs: s.execs ++ [sql]}}
      end)
    end

    def fail_on(prefix), do: Agent.update(__MODULE__, &%{&1 | fail_on: prefix})

    def query(sql) do
      Agent.get_and_update(__MODULE__, fn s ->
        {response, rest} =
          case s.responses do
            [r | rs] -> {r, rs}
            [] -> {{:ok, []}, []}
          end

        {response, %{s | queries: s.queries ++ [sql], responses: rest}}
      end)
    end

    def execs, do: Agent.get(__MODULE__, & &1.execs)
    def queries, do: Agent.get(__MODULE__, & &1.queries)

    def queue(responses),
      do: Agent.update(__MODULE__, &%{&1 | responses: &1.responses ++ responses})
  end

  setup do
    start_supervised!(FakePlane)
    prior = Application.get_env(:cosmo_host, Ledger)
    Application.put_env(:cosmo_host, Ledger, plane: FakePlane)

    on_exit(fn ->
      if prior,
        do: Application.put_env(:cosmo_host, Ledger, prior),
        else: Application.delete_env(:cosmo_host, Ledger)
    end)

    :ok
  end

  # board_tasks values in column order, ids as strings (decode_int).
  defp task_values(id),
    do: [Integer.to_string(id), "t#{id}", "p", nil, nil, nil, nil, nil, nil, nil, nil, @at, @at]

  defp task_row(id) do
    %{
      id: id,
      title: "t#{id}",
      prompt: "p",
      uplifted_prompt: nil,
      status_override: nil,
      sla_limit_minutes: nil,
      chain_head_hash: nil,
      chain_head_entry_id: nil,
      chain_genesis_entry_id: nil,
      chain_checkpoint: nil,
      tracker_sync: nil,
      created_at: @at,
      updated_at: @at
    }
  end

  test "ensure_tables/0 loads the DDL file and execs one statement per table" do
    assert :ok = Ledger.ensure_tables()
    execs = FakePlane.execs()
    assert length(execs) == 5
    assert Enum.all?(execs, &String.starts_with?(&1, "CREATE TABLE IF NOT EXISTS board_"))
    refute Enum.any?(execs, &String.contains?(&1, "Board core tables"))
  end

  test "put/2 generates REPLACE with wave_position and escaped literals" do
    wave = %{
      id: 1,
      task_id: 1,
      position: 2,
      title: "it's a \\wave",
      detail: "d",
      status: "pending",
      created_at: @at,
      updated_at: @at,
      status_changed_at: @at
    }

    assert :ok = Ledger.put(:waves, [wave])
    assert [sql] = FakePlane.execs()
    assert sql =~ "REPLACE INTO board_waves (id, task_id, wave_position, title, detail, status,"
    assert sql =~ "'it\\'s a \\\\wave'"
    refute sql =~ "(id, task_id, position,"

    assert :ok = Ledger.put(:tasks, [task_row(1)])
    assert [_wave, task_sql] = FakePlane.execs()
    assert task_sql =~ "NULL"
  end

  test "put/2 keeps control bytes inside the literal" do
    wave = %{
      id: 1,
      task_id: 1,
      position: 1,
      title: "x" <> <<0x1B>>,
      detail: "",
      status: "pending",
      created_at: @at,
      updated_at: @at,
      status_changed_at: @at
    }

    assert :ok = Ledger.put(:waves, [wave])
    assert [sql] = FakePlane.execs()
    assert sql =~ "'x" <> <<0x1B>> <> "'"
  end

  test "all/1 walks keyset pages until an empty page" do
    FakePlane.queue([{:ok, [task_values(1), task_values(2)]}, {:ok, [task_values(3)]}, {:ok, []}])
    assert {:ok, rows} = Ledger.all(:tasks)
    assert Enum.map(rows, & &1.id) == [1, 2, 3]
    [q1, q2, q3] = FakePlane.queries()
    assert q1 =~ "WHERE id > -1"
    assert q2 =~ "WHERE id > 2"
    assert q3 =~ "WHERE id > 3"
    assert q1 =~ "ORDER BY id LIMIT 1000"
  end

  test "where/3 adds the keyset filter clause" do
    FakePlane.queue([{:ok, [task_values(5)]}, {:ok, []}])
    assert {:ok, [%{id: 5}]} = Ledger.where(:tasks, :id, 5)
    assert hd(FakePlane.queries()) =~ "AND id = 5"
  end

  test "delete/2 execs a plane DELETE" do
    assert :ok = Ledger.delete(:tasks, [1, 2])
    assert FakePlane.execs() == ["DELETE FROM board_tasks WHERE id IN (1,2)"]
  end

  test "duplicate mirror rows are an error, not a crash (F-2)" do
    FakePlane.queue([{:ok, [task_values(1), task_values(1)]}, {:ok, []}])
    assert {:error, :duplicate_rows} = Board.get_task(1)
    FakePlane.queue([{:ok, [task_values(1), task_values(1)]}, {:ok, []}])
    assert {:error, :duplicate_rows} = Board.verify_chain(1)
  end

  test "max_id/1 reads max(id), 0 on an empty table" do
    FakePlane.queue([{:ok, [["7"]]}, {:ok, [[nil]]}, {:ok, [[nil]]}, {:ok, [[nil]]}])
    assert {:ok, 7} = Ledger.max_id(:entries)
    assert {:ok, 0} = Ledger.max_id(:tasks)
    assert hd(FakePlane.queries()) == "SELECT max(id) FROM board_thread_entries"
  end

  test "max_id/1 counts the ids reserved by idempotency keys" do
    FakePlane.queue([{:ok, [["7"]]}, {:ok, [["9"]]}])
    assert {:ok, 9} = Ledger.max_id(:tasks)

    assert List.last(FakePlane.queries()) ==
             "SELECT max(row_id) FROM board_idempotency WHERE kind IN ('create_task')"
  end

  test "keyed/3 looks the key up escaped, narrowed to the task" do
    FakePlane.queue([{:ok, [["1", "a'b", "reply", "2", "3"]]}, {:ok, []}])
    assert {:ok, %{id: 1, row_id: 3}} = Ledger.keyed("reply", "a'b", 2)

    assert hd(FakePlane.queries()) =~
             "AND kind = 'reply' AND idem_key = 'a\\'b' AND task_id = 2"
  end

  test "a keyed create stores the key before the task, and stops where a put fails" do
    previous = Application.fetch_env(:cosmo_host, Board)
    Application.put_env(:cosmo_host, Board, canonical: :host)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, Board, value)
        :error -> Application.delete_env(:cosmo_host, Board)
      end
    end)

    FakePlane.fail_on("REPLACE INTO board_waves")
    attrs = %{"title" => "t", "prompt" => "p", "waves" => [%{"title" => "w"}]}

    assert {:error, :plane_down} = CosmoHost.Board.Write.create_task(attrs, "k")

    assert ["board_idempotency", "board_tasks", "board_thread_entries", "board_waves"] ==
             for("REPLACE INTO " <> rest <- FakePlane.execs(), do: hd(String.split(rest)))
  end

  test "search/2 escapes quotes and backslashes and refills a short page" do
    row = fn id -> [id, "1", "note", nil, nil, nil, "b", @at] end
    FakePlane.queue([{:ok, [["3"]]}, {:ok, [row.("9")]}, {:ok, [row.("4")]}])

    assert {:ok, %{total: 3, rows: [%{id: 9}, %{id: 4}]}} =
             Ledger.search("It's \\ here", task_id: 1, kind: "note", limit: 2)

    [count, first, second] = FakePlane.queries()
    literal = "locate(lower('it\\'s \\\\ here'), lower(body)) > 0"
    assert count =~ literal
    assert count =~ "AND task_id = 1 AND kind = 'note'"
    assert first =~ literal
    assert first =~ "ORDER BY id DESC LIMIT 2"
    assert second =~ "AND id < 9 ORDER BY id DESC LIMIT 1"
  end

  test "entry_activity/0 aggregates per task without reading bodies" do
    FakePlane.queue([{:ok, [["2", "3", "1", @at, nil, nil]]}])

    assert {:ok, %{2 => %{count: 3, replies: 1, last_created_at: @at}}} = Ledger.entry_activity()

    [first, next] = FakePlane.queries()
    refute first =~ "body"
    assert next =~ "WHERE task_id > 2"
  end

  test "a part-failed import stays marked unfinished until a retry completes" do
    payload = CosmoHost.BoardFixture.payload()
    exported_at = CosmoHost.BoardFixture.at()
    stamps = fn -> Enum.filter(FakePlane.execs(), &(&1 =~ "REPLACE INTO board_mirror")) end
    # The stored mirror row as that failure leaves it, then the empty page.
    pending = [{:ok, [["1", nil, nil, exported_at]]}, {:ok, []}]

    FakePlane.fail_on("REPLACE INTO board_waves")
    assert {:error, :plane_down} = Board.import_payload(payload)
    assert [mark] = stamps.()
    assert mark =~ "(1,NULL,NULL,'#{exported_at}')"

    FakePlane.queue(pending)
    assert {:ok, %{incomplete: true}} = Board.mirror_stamp()

    FakePlane.queue(pending)
    older = %{payload | "exportedAt" => "2026-11-30T00:00:00Z"}
    assert {:error, :stale_export} = Board.import_payload(older)
    assert [^mark] = stamps.()

    FakePlane.fail_on(nil)
    FakePlane.queue(pending)
    assert {:ok, _} = Board.import_payload(payload)
    assert List.last(stamps.()) =~ ~r/\(1,'#{exported_at}','[^']+',NULL\)/
  end
end
