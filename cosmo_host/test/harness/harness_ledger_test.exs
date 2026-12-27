defmodule CosmoHost.HarnessLedgerTest do
  @moduledoc "Gates, guards and outages against a stand-in ledger."
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Driver, Machine, Node}
  alias CosmoHost.Harness
  alias CosmoHost.Harness.Relay
  alias CosmoHost.Learning
  alias CosmoHost.TestDatabend

  @moduletag :capture_log
  @moduletag :tmp_dir

  # Every statement is reported to the test; `answers` picks rows by substring.
  defp ledger(tmp, answers) do
    test = self()

    TestDatabend.start!(tmp, fn sql ->
      send(test, {:sql, sql})

      Enum.find_value(answers, [], fn {part, answer} ->
        if String.contains?(sql, part), do: answer
      end)
    end)
  end

  defp statements(acc \\ []) do
    receive do
      {:sql, sql} -> statements([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp unique_id(tag), do: "test-harness/#{tag}-#{System.unique_integer([:positive])}"

  test "a gate answer whose transition fails leaves the question pending", %{tmp_dir: tmp} do
    ledger(tmp, [{"INSERT INTO continuum_transitions", {:error, "ledger down"}}])
    id = unique_id("gate")
    {:ok, _} = Node.ensure_node(id)
    {:ok, _} = Node.send_event(id, %{"type" => "ACTIVATE"})
    {:ok, _} = Node.send_event(id, %{"type" => "GATE", "question" => "ship?"})

    assert {:error, {:mirror_failed, "GATE_APPROVE", _}} = Harness.answer_gate(id, "approve")

    assert {:ok, %{"detail" => "ship?"}} = Relay.pending(id)
  end

  test "a gate answer that cannot be receipted does not move the node", %{tmp_dir: tmp} do
    ledger(tmp, [{"'hitl.answer'", {:error, "ledger down"}}])
    id = unique_id("unreceipted")
    {:ok, _} = Node.ensure_node(id)
    {:ok, _} = Node.send_event(id, %{"type" => "ACTIVATE"})
    {:ok, _} = Node.send_event(id, %{"type" => "GATE", "question" => "ship?"})

    assert {:error, {:answer_not_receipted, "ledger down"}} =
             Harness.answer_gate(id, "approve")

    refute Enum.any?(statements(), &(&1 =~ "INSERT INTO continuum_transitions"))
    assert {:ok, %{"detail" => "ship?"}} = Relay.pending(id)
  end

  test "an unreadable question receipt is an error, not a question without one", %{tmp_dir: tmp} do
    ledger(tmp, [{"'hitl.question'", {:error, "ledger down"}}])
    id = unique_id("unread")
    {:ok, _} = Node.ensure_node(id)
    {:ok, _} = Node.send_event(id, %{"type" => "ACTIVATE"})
    {:ok, _} = Node.send_event(id, %{"type" => "GATE", "question" => "ship?"})

    assert {:error, "ledger down"} = Relay.pending(id)
  end

  test "the driver applies the outcome-typed guard to a direct LAND", %{tmp_dir: tmp} do
    ledger(tmp, [
      {"SELECT receipt_id FROM", [["r"]]},
      {"continuum_graph_policies", [["outcome-typed"]]}
    ])

    assert {:refused, why} =
             Driver.transition(unique_id("typed"), %{
               "type" => "LAND",
               "evidenceRef" => "ledger://receipts/r"
             })

    assert why =~ "A-1"
  end

  test "a failed policy read refuses rather than dropping the guard", %{tmp_dir: tmp} do
    ledger(tmp, [{"continuum_graph_policies", {:error, "timeout"}}])

    assert {:refused, why} = CosmoHost.Learning.LandGuard.check("g/n", "ledger://receipts/r")

    assert why =~ "policy lookup failed"
  end

  test "an unreadable ledger is not a verdict on the evidence", %{tmp_dir: tmp} do
    ledger(tmp, [{"SELECT receipt_id FROM", {:error, "timeout"}}])

    assert {:error, {:ledger_unavailable, "timeout"}} =
             Harness.land(unique_id("outage"), "ledger://receipts/r")

    assert {:error, {:evidence_unavailable, "timeout"}} =
             Learning.record_outcome(%{
               "episode_id" => "ep",
               "scorer_kind" => "verifier",
               "scorer_id" => "kit",
               "verdict" => "pass",
               "evidence_refs" => ["ledger://receipts/r"]
             })

    sql = statements()
    refute Enum.any?(sql, &(&1 =~ "GATE_REFUSAL"))
    refute Enum.any?(sql, &(&1 =~ "unverifiable"))
  end

  test "a failed efficacy read never rewrites the record", %{tmp_dir: tmp} do
    ledger(tmp, [{"FROM continuum_efficacy", {:error, "timeout"}}])

    assert {:error, "timeout"} =
             Learning.apply_efficacy(%{
               "artefact_kind" => "tool",
               "artefact_id" => "t",
               "version" => "1",
               "score" => 1.0,
               "credit" => :primary,
               "task_class" => "ops"
             })

    refute Enum.any?(statements(), &(&1 =~ "DELETE"))
  end

  test "an expected refusal that is legal fails the drive without moving the node", %{
    tmp_dir: tmp
  } do
    ledger(tmp, [
      {"SELECT graph_id", [["g"]]},
      {"SELECT count()", [[0]]}
    ])

    id = "g/dry-#{System.unique_integer([:positive])}"

    assert {:error, message} =
             Driver.drive(%{
               "graph_id" => "g",
               "nodes" => [
                 %{"id" => id, "events" => [%{"type" => "ACTIVATE", "expect_refusal" => true}]}
               ]
             })

    assert message =~ "conformance violation"
    assert Machine.state(Node.machine(id)) == "proposed"
  end
end
