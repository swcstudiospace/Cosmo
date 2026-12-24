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

    def start_link(_),
      do: Agent.start_link(fn -> %{execs: [], queries: [], responses: []} end, name: __MODULE__)

    def enabled?, do: true
    def esc(value), do: CosmoHost.Continuum.Ledger.esc(value)

    def exec(sql) do
      Agent.update(__MODULE__, fn s -> %{s | execs: s.execs ++ [sql]} end)
      :ok
    end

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
    assert length(execs) == 3
    assert Enum.all?(execs, &String.starts_with?(&1, "CREATE TABLE IF NOT EXISTS board_"))
    refute Enum.any?(execs, &String.contains?(&1, "Board core tables"))
  end

  test "ensure_tables/0 returns {:error, _} when the DDL file is missing (F-3)" do
    ddl = Application.app_dir(:cosmo_host, "priv/board/ddl/0001_board_core.sql")
    backup = ddl <> ".test-backup"
    File.rename!(ddl, backup)

    try do
      assert {:error, _reason} = Ledger.ensure_tables()
    after
      File.rename!(backup, ddl)
    end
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
end
