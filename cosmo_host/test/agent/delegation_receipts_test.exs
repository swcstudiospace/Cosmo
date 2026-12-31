defmodule CosmoHost.Agent.DelegationReceiptsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.DelegationReceipts
  alias CosmoHost.Agent.Journal

  setup do
    previous = Application.fetch_env(:cosmo_host, :agent_journal)
    Application.put_env(:cosmo_host, :agent_journal, Journal.Memory)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_journal, old)
        :error -> Application.delete_env(:cosmo_host, :agent_journal)
      end
    end)

    %{parent: "agt-parent-#{System.unique_integer([:positive])}"}
  end

  test "a settled receipt folds started and outcome into one receipt", %{parent: parent} do
    :ok = DelegationReceipts.record_started(parent, "child-1", "compute the thing")
    :ok = DelegationReceipts.record_settled(parent, "child-1", "completed", "the answer")

    assert {:ok, records} = Journal.Memory.load(parent)

    assert [receipt] = DelegationReceipts.receipts(records)
    assert receipt["child_id"] == "child-1"
    assert receipt["work_order"] == "compute the thing"
    assert receipt["status"] == "completed"
    assert receipt["outcome"] == "the answer"
    assert receipt["resumable"] == false
    assert DelegationReceipts.resumable(records) == []
    assert {:error, :not_resumable} = DelegationReceipts.take_up(records, "child-1")
  end

  test "an unsettled child is resumable and continuable exactly once", %{parent: parent} do
    :ok = DelegationReceipts.record_started(parent, "child-2", "wait forever")

    assert {:ok, records} = Journal.Memory.load(parent)
    assert [receipt] = DelegationReceipts.resumable(records)
    assert receipt["child_id"] == "child-2"
    assert {:ok, ^receipt} = DelegationReceipts.take_up(records, "child-2")
    assert {:error, :not_found} = DelegationReceipts.take_up(records, "child-nope")

    assert DelegationReceipts.continuation_id("child-2") == "cont-child-2"
    :ok = DelegationReceipts.record_continuation(parent, "child-2", "child-3")
    # A retried continuation under the same id records nothing twice.
    :ok = DelegationReceipts.record_continuation(parent, "child-2", "child-3")

    assert {:ok, records} = Journal.Memory.load(parent)
    assert [continuation] = DelegationReceipts.continuations(records)
    assert continuation["id"] == "cont-child-2"
    assert continuation["successor_id"] == "child-3"
    assert DelegationReceipts.resumable(records) == []
    assert {:error, :already_continued} = DelegationReceipts.take_up(records, "child-2")
  end

  test "a failed child keeps its error as the receipt outcome", %{parent: parent} do
    :ok = DelegationReceipts.record_started(parent, "child-4", "go")
    :ok = DelegationReceipts.record_settled(parent, "child-4", "failed", "provider_failed")

    assert {:ok, records} = Journal.Memory.load(parent)
    assert [receipt] = DelegationReceipts.resumable(records)
    assert receipt["status"] == "failed"
    assert receipt["outcome"] == "provider_failed"
  end
end
