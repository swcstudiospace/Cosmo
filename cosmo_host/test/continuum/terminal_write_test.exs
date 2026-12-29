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
  # row) as the one snapshot row.
  defp serve_snapshot(tmp, stored) do
    test = self()

    row =
      case stored do
        nil ->
          []

        machine ->
          snapshot = machine |> Machine.persisted_snapshot() |> Jason.encode!()
          [[machine["state"], snapshot]]
      end

    TestDatabend.start!(tmp, fn
      "SELECT state, snapshot FROM continuum_snapshots" <> _ ->
        row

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
    serve_snapshot(tmp, stored)

    assert :ok = Ledger.terminal_write_check(id, stored)

    {:ok, resumed, _} = Machine.send(stored, %{"type" => "RESUME"})
    assert :ok = Ledger.terminal_write_check(id, resumed)

    {:ok, reproposed, _} = Machine.send(stored, %{"type" => "REPROPOSE"})
    assert :ok = Ledger.terminal_write_check(id, reproposed)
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
