defmodule CosmoHost.AnchorWorkerTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Anchor
  alias CosmoHost.Anchor.Worker

  @now 1_700_000_123
  @window_seconds 3600

  @row [
    "rcpt-1",
    "2026-12-31T00:46:31.760Z",
    "corr-1",
    "cosmo-host",
    "continuum.record",
    "ok",
    "detail"
  ]

  @row_map %{
    "receipt_id" => "rcpt-1",
    "ts" => "2026-12-31T00:46:31.760Z",
    "correlation_id" => "corr-1",
    "caller" => "cosmo-host",
    "tool" => "continuum.record",
    "outcome" => "ok",
    "detail" => "detail"
  }

  defp iso(seconds) do
    seconds
    |> DateTime.from_unix!()
    |> Calendar.strftime("%Y-%m-%dT%H:%M:%S.000Z")
  end

  defp receipt_ledger(rows, opts \\ []) do
    count = Keyword.get(opts, :count, 0)
    existing = Keyword.get(opts, :existing, [])
    {:ok, recorder} = Agent.start_link(fn -> %{exec: [], query: []} end)

    %{
      query: fn sql ->
        Agent.update(recorder, fn s -> %{s | query: [sql | s.query]} end)

        cond do
          sql =~ "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail" ->
            {:ok, rows}

          sql =~ "SELECT count()" ->
            {:ok, [[count]]}

          sql =~ "SELECT root, signature, status FROM kanbanos_bridge.continuum_anchors" ->
            {:ok, existing}

          true ->
            flunk("unexpected query: #{sql}")
        end
      end,
      exec: fn sql ->
        Agent.update(recorder, fn s -> %{s | exec: [sql | s.exec]} end)
        :ok
      end,
      recorder: recorder
    }
  end

  # The SQL log lives in an Agent, not the process dictionary: since
  # GPC Wave 1 the worker's checkpoint insert is executed by the
  # write gate in its own task, not in the caller, so the log has to
  # be reachable from any executing process. What the tests assert
  # about the SQL is unchanged.
  defp exec_sqls(ledger), do: ledger.recorder |> Agent.get(& &1.exec) |> Enum.reverse()
  defp query_sqls(ledger), do: ledger.recorder |> Agent.get(& &1.query) |> Enum.reverse()

  describe "window_bounds/2" do
    test "aligns to the most recently closed window" do
      assert Worker.window_bounds(@now, @window_seconds) == {1_699_995_600, 1_699_999_200}

      assert Worker.window_bounds(1_699_999_200, @window_seconds) ==
               {1_699_995_600, 1_699_999_200}

      assert Worker.window_bounds(1_699_999_201, @window_seconds) ==
               {1_699_995_600, 1_699_999_200}
    end
  end

  describe "rows_to_maps/1" do
    test "maps list rows to string-keyed maps in select order" do
      assert Worker.rows_to_maps([@row]) == [@row_map]
      assert Worker.rows_to_maps([@row_map]) == [@row_map]
      assert Worker.rows_to_maps([]) == []
    end
  end

  describe "anchor_window/2" do
    test "skips an empty window without submitting or recording" do
      ledger = receipt_ledger([])

      submit = fn _ledger_fun, _from, _to, _opts ->
        flunk("submit must not run for an empty window")
      end

      assert {:ok, %{skipped: true, reason: :empty_window}} =
               Worker.anchor_window(@now, ledger: ledger, submit: submit)

      assert Enum.any?(exec_sqls(ledger), &(&1 =~ "CREATE TABLE IF NOT EXISTS"))
      refute Enum.any?(exec_sqls(ledger), &(&1 =~ "INSERT INTO"))
      refute Enum.any?(query_sqls(ledger), &(&1 =~ "SELECT count()"))
    end

    test "passes an existing confirmed anchor to submit and does not re-record it" do
      root = Anchor.merkle_root([@row_map]).root
      ledger = receipt_ledger([@row], count: 5, existing: [[root, "sig-existing", "confirmed"]])
      parent = self()

      submit = fn _ledger_fun, from_seq, to_seq, opts ->
        send(parent, {:submit, from_seq, to_seq, opts})

        {:ok,
         %{
           skipped: true,
           reason: :already_confirmed,
           root: root,
           signature: "sig-existing",
           manifest: %{"root" => root, "leaf_count" => 1}
         }}
      end

      assert {:ok, %{skipped: true, reason: :already_confirmed}} =
               Worker.anchor_window(@now, ledger: ledger, submit: submit)

      assert_received {:submit, 5, 6, opts}

      assert Keyword.get(opts, :existing_anchor) == %{
               "root" => root,
               "signature" => "sig-existing",
               "status" => "confirmed"
             }

      assert Keyword.get(opts, :opened_at) == 1_699_995_600
      assert Keyword.get(opts, :closed_at) == 1_699_999_200
      assert Keyword.has_key?(opts, :keypair_path)
      assert Keyword.has_key?(opts, :rpc_url)

      receipt_sql =
        Enum.find(
          query_sqls(ledger),
          &(&1 =~ "SELECT receipt_id")
        )

      assert receipt_sql =~ iso(1_699_995_600)
      assert receipt_sql =~ iso(1_699_999_200)
      refute Enum.any?(exec_sqls(ledger), &(&1 =~ "INSERT INTO"))
    end

    test "records a successful submission through the injected ledger" do
      root = Anchor.merkle_root([@row_map]).root
      ledger = receipt_ledger([@row], count: 7, existing: [])
      parent = self()

      submit = fn ledger_fun, from_seq, to_seq, opts ->
        assert {:ok, [@row_map]} = ledger_fun.(from_seq, to_seq)
        assert from_seq == 7
        assert to_seq == 8
        refute Keyword.has_key?(opts, :existing_anchor)
        assert Keyword.get(opts, :opened_at) == 1_699_995_600
        assert Keyword.get(opts, :closed_at) == 1_699_999_200
        send(parent, :submitted)

        {:ok,
         %{
           skipped: false,
           root: root,
           signature: "sig-new",
           manifest: %{"root" => root, "leaf_count" => 1}
         }}
      end

      assert {:ok, %{signature: "sig-new"}} =
               Worker.anchor_window(@now, ledger: ledger, submit: submit)

      assert_received :submitted

      insert =
        Enum.find(
          exec_sqls(ledger),
          &(&1 =~ "INSERT INTO kanbanos_bridge.continuum_anchors")
        )

      assert insert
      assert insert =~ "'#{iso(1_699_995_600)}'"
      assert insert =~ "'#{iso(1_699_999_200)}'"
      assert insert =~ "7, 8, 1"
      assert insert =~ "'#{root}'"
      assert insert =~ "'sig-new'"
      assert insert =~ "'confirmed'"
    end

    test "ledger, DDL and submit errors return errors without raising" do
      submit_error = fn _ledger_fun, _from, _to, _opts -> {:error, :rpc_unreachable} end

      ledger = receipt_ledger([@row], count: 0, existing: [])

      assert Worker.anchor_window(@now, ledger: ledger, submit: submit_error) ==
               {:error, :rpc_unreachable}

      failing_query = %{
        query: fn _sql -> {:error, :ledger_down} end,
        exec: fn _sql -> :ok end
      }

      no_submit = fn _ledger_fun, _from, _to, _opts ->
        flunk("submit must not run when the ledger query failed")
      end

      assert Worker.anchor_window(@now, ledger: failing_query, submit: no_submit) ==
               {:error, :ledger_down}

      failing_ddl = %{
        query: fn _sql -> {:ok, []} end,
        exec: fn _sql -> {:error, :ddl_down} end
      }

      assert Worker.anchor_window(@now, ledger: failing_ddl, submit: no_submit) ==
               {:error, :ddl_down}

      raising_ddl = %{
        query: fn _sql -> {:ok, []} end,
        exec: fn _sql -> raise "boom" end
      }

      assert {:error, {:exception, _message}} =
               Worker.ensure_table(ledger: raising_ddl)
    end
  end
end
