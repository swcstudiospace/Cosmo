defmodule CosmoHost.Continuum.RefusalRecordingTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Driver, Ledger}

  # L-06: a refused transition is recorded as a first-class
  # crossing-attempt receipt (Phases model). The ledger is disabled
  # in the test env, so recording is a no-op here — what these tests
  # pin is the contract around it: refusals keep their exact public
  # shape, successful transitions are untouched, and the recording
  # entry point itself is total (never raises, never blocks the
  # refusal it records).

  defp unique_id(tag), do: "test-refusal/#{tag}-#{System.unique_integer([:positive])}"

  defp mirror do
    %{
      insert: fn _node, _graph, _seq, _record, _ref -> :ok end,
      publish: fn _node, seq, _record -> {:ok, seq} end,
      snapshot: fn _node, _graph, _machine -> :ok end
    }
  end

  test "a machine refusal keeps its {:refused, why} shape with the ledger disabled" do
    id = unique_id("machine")
    # GATE from proposed is not a legal crossing (and carries no
    # driver precheck, so the refusal is the machine's own).
    assert {:refused, why} =
             Driver.transition(id, %{"type" => "GATE", "note" => "q?"}, mirror: mirror())

    assert is_binary(why)
  end

  test "LAND refusals: no evidenceRef is a machine refusal; an unresolvable evidenceRef is a precheck refusal" do
    # land_precheck keys on the event's "evidenceRef": absent, the
    # precheck passes and the machine itself refuses the crossing.
    # Present, the precheck must resolve it in the ledger; with the
    # plane disabled the lookup reads as unresolvable and the
    # precheck refuses — never a silent landing. Both refusals are
    # first-class {:refused, why} results the recording path
    # carries (a no-op with the plane disabled).
    id = unique_id("land")
    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())

    assert {:refused, why} = Driver.transition(id, %{"type" => "LAND"}, mirror: mirror())
    assert why =~ "machine refused"

    assert {:refused, "evidence ref does not resolve"} =
             Driver.transition(
               id,
               %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"},
               mirror: mirror()
             )
  end

  test "successful transitions are unaffected by the recording path" do
    id = unique_id("ok")
    assert {:ok, record} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())
    assert record["event"] == "ACTIVATE"

    assert {:ok, record, 2} =
             Driver.transition_with_seq(id, %{"type" => "HOLD", "reason" => "r"},
               mirror: mirror()
             )

    assert record["event"] == "HOLD"
  end

  test "Ledger.record_refusal is a no-op :ok while the plane is disabled" do
    assert :ok =
             Ledger.record_refusal(
               "graph/node",
               "LAND",
               "proposed",
               "no evidence",
               "2026-12-29T00:00:00Z"
             )
  end
end
