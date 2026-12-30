defmodule CosmoHost.Continuum.TerminalWriteTest do
  # async: false — these tests enable the ledger against the
  # Databend stand-in, which rewrites the Ledger app env.
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Ledger, Machine}
  alias CosmoHost.TestDatabend

  @moduletag :tmp_dir

  # The sticky-terminal conformance check (EC-10): held and landed
  # are terminal against every writer. The stand-in serves exactly
  # one stored snapshot row; every other statement is reported to
  # the test mailbox, so a test can prove a refused write never
  # reached a DELETE or INSERT.

  defp held_machine(node_id) do
    machine = Machine.new(node_id, "t", "owner")
    {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
    {:ok, machine, _} = Machine.send(machine, %{"type" => "HOLD", "reason" => "operator hold"})
    machine
  end

  defp landed_machine(node_id) do
    machine = Machine.new(node_id, "t", "owner")
    {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})

    {:ok, machine, _} =
      Machine.send(machine, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"})

    machine
  end

  # Start the stand-in serving `stored` (a machine, or nil for no
  # row) as the one snapshot row, and transition rows built from
  # `rows_machine`'s history (default: `stored` itself) — the rows
  # a held extension must agree with.
  defp serve_snapshot(tmp, stored, rows_machine \\ nil) do
    test = self()

    row =
      case stored do
        nil ->
          []

        machine ->
          snapshot = machine |> Machine.persisted_snapshot() |> Jason.encode!()
          [[machine["state"], snapshot]]
      end

    transition_rows =
      case rows_machine || stored do
        nil ->
          []

        machine ->
          machine
          |> Machine.history()
          |> Enum.with_index(1)
          |> Enum.map(fn {record, seq} ->
            [seq, record["from"], record["to"], record["event"], "", "", record["at"], ""]
          end)
      end

    TestDatabend.start!(tmp, fn
      "SELECT state, snapshot FROM continuum_snapshots" <> _ ->
        row

      "SELECT seq, from_state, to_state, event" <> _ ->
        transition_rows

      sql ->
        send(test, {:write_sql, sql})
        []
    end)
  end

  test "a foreign writer mutating a held node's snapshot is refused", %{tmp_dir: tmp} do
    id = "test-terminal/held"
    stored = held_machine(id)
    serve_snapshot(tmp, stored)

    # A projection writer recomputing the node back to active, with
    # a history that is not the stored history's continuation.
    foreign = Machine.new(id, "t", "owner")
    {:ok, foreign, _} = Machine.send(foreign, %{"type" => "ACTIVATE"})

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, foreign)

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.upsert_snapshot(id, "test-terminal", foreign)

    # The refusal happened at the guard: no DELETE, no INSERT.
    refute_received {:write_sql, _}
  end

  test "a held node's own recorded continuation is accepted, as is its identical resave", %{
    tmp_dir: tmp
  } do
    id = "test-terminal/held-own"
    stored = held_machine(id)
    {:ok, resumed, _} = Machine.send(stored, %{"type" => "RESUME"})

    # The stand-in serves the RESUME row the host's write order
    # (row first, snapshot second) would have inserted.
    serve_snapshot(tmp, stored, resumed)

    assert :ok = Ledger.terminal_write_check(id, stored)
    assert :ok = Ledger.terminal_write_check(id, resumed)
  end

  test "a held node's recorded REPROPOSE is likewise accepted", %{tmp_dir: tmp} do
    id = "test-terminal/held-repropose"
    stored = held_machine(id)
    {:ok, reproposed, _} = Machine.send(stored, %{"type" => "REPROPOSE"})
    serve_snapshot(tmp, stored, reproposed)

    assert :ok = Ledger.terminal_write_check(id, reproposed)
  end

  test "a fabricated extension — history appended with no transition row behind it — is refused",
       %{tmp_dir: tmp} do
    id = "test-terminal/held-forged"
    stored = held_machine(id)
    # Rows served are only the stored history's: the RESUME below
    # was computed locally and never recorded (review F-3/F-6).
    serve_snapshot(tmp, stored)

    {:ok, resumed, _} = Machine.send(stored, %{"type" => "RESUME"})

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, resumed)
  end

  test "an extension whose state does not match its last record is refused (F-11/F-18)",
       %{tmp_dir: tmp} do
    id = "test-terminal/held-state-lie"
    stored = held_machine(id)
    {:ok, resumed, _} = Machine.send(stored, %{"type" => "RESUME"})
    # The RESUME row stands in the ledger (rows served from the
    # resumed machine) — but the incoming snapshot claims the node
    # landed, which the record does not produce.
    serve_snapshot(tmp, stored, resumed)

    lying = Map.put(resumed, "state", "landed")

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, lying)
  end

  test "a context tamper riding a genuine extension is refused by the replay (F-22/F-26)",
       %{tmp_dir: tmp} do
    id = "test-terminal/held-context-ride"
    stored = held_machine(id)
    {:ok, resumed, _} = Machine.send(stored, %{"type" => "RESUME"})
    # Rows served from the resumed machine: the RESUME is genuine.
    # But the incoming snapshot rewrites the owner in its context —
    # replaying the recorded events from the stored snapshot does
    # not produce it.
    serve_snapshot(tmp, stored, resumed)

    tampered = put_in(resumed, ["context", "owner"], "foreign-writer")

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, tampered)
  end

  test "a stored snapshot with an unknown state fails closed, not open (F-23)", %{tmp_dir: tmp} do
    id = "test-terminal/bogus-state"
    stored = held_machine(id)

    snapshot =
      stored |> Machine.persisted_snapshot() |> Map.put("value", "bogus") |> Jason.encode!()

    test = self()

    TestDatabend.start!(tmp, fn
      "SELECT state, snapshot FROM continuum_snapshots" <> _ ->
        [["bogus", snapshot]]

      sql ->
        send(test, {:write_sql, sql})
        []
    end)

    assert {:error, {:terminal_snapshot_unreadable, ^id, "bogus"}} =
             Ledger.terminal_write_check(id, held_machine(id))
  end

  test "an extension by an event that cannot leave held is refused, row or no row (F-11/F-18)",
       %{tmp_dir: tmp} do
    id = "test-terminal/held-bad-exit"
    stored = held_machine(id)

    forged_record = %{
      "from" => "held",
      "to" => "landed",
      "event" => "LAND",
      "origin" => "held",
      "evidence" => "ledger://receipts/fake",
      "at" => "2026-12-30T00:00:00Z",
      "note" => ""
    }

    history = Machine.history(stored) ++ [forged_record]

    incoming =
      stored
      |> Map.put("state", "landed")
      |> put_in(["context", "history"], history)
      |> put_in(["context", "evidenceRef"], "ledger://receipts/fake")

    # Even with a matching row served for the forged record, LAND
    # is not an exit from held, so the write is refused.
    rows =
      Enum.with_index(history, 1)
      |> Enum.map(fn {record, seq} ->
        [
          seq,
          record["from"],
          record["to"],
          record["event"],
          "",
          record["evidence"] || "",
          record["at"],
          ""
        ]
      end)

    test = self()
    snapshot = stored |> Machine.persisted_snapshot() |> Jason.encode!()

    TestDatabend.start!(tmp, fn
      "SELECT state, snapshot FROM continuum_snapshots" <> _ ->
        [[stored["state"], snapshot]]

      "SELECT seq, from_state, to_state, event" <> _ ->
        rows

      sql ->
        send(test, {:write_sql, sql})
        []
    end)

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, incoming)
  end

  test "a context edited without a transition is a mutation, even at the same history length", %{
    tmp_dir: tmp
  } do
    id = "test-terminal/held-context"
    stored = held_machine(id)
    serve_snapshot(tmp, stored)

    tampered =
      put_in(stored, ["context", "holdReason"], "rewritten by a projection writer")

    assert {:error, {:terminal_snapshot_write_refused, ^id, "held"}} =
             Ledger.terminal_write_check(id, tampered)
  end

  test "a landed node accepts only its identical resave — no extension exists", %{tmp_dir: tmp} do
    id = "test-terminal/landed"
    stored = landed_machine(id)
    serve_snapshot(tmp, stored)

    assert :ok = Ledger.terminal_write_check(id, stored)

    foreign = held_machine(id)

    assert {:error, {:terminal_snapshot_write_refused, ^id, "landed"}} =
             Ledger.terminal_write_check(id, foreign)
  end

  test "a non-terminal stored snapshot, and no snapshot at all, are unguarded", %{tmp_dir: tmp} do
    id = "test-terminal/active"
    active = Machine.new(id, "t", "owner")
    {:ok, active, _} = Machine.send(active, %{"type" => "ACTIVATE"})
    serve_snapshot(tmp, active)

    assert :ok = Ledger.terminal_write_check(id, held_machine(id))
  end

  test "no stored row means no guard", %{tmp_dir: tmp} do
    serve_snapshot(tmp, nil)

    assert :ok =
             Ledger.terminal_write_check(
               "test-terminal/absent",
               held_machine("test-terminal/absent")
             )
  end
end
