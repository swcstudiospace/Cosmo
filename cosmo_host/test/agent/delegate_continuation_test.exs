defmodule CosmoHost.Agent.Tools.DelegateContinuationTest do
  @moduledoc """
  A-04 evidence: a child whose waiter is killed mid-work leaves a started,
  resumable receipt in the parent's journal, and a successor continues the
  same work order from that receipt.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools.Delegate

  defmodule Hanging do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(%{session_id: id}, _reply_to, _ref) do
      send(Application.fetch_env!(:cosmo_host, :delegate_test_pid), {:requested, id})
      :ok
    end
  end

  setup do
    [delegate] = Delegate.tools()
    plain = for name <- ["echo", "deploy"], do: %{delegate | name: name}
    put_env(:agent_tools, plain ++ [delegate])
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    put_env(:delegate_test_pid, self())
    %{delegate: delegate}
  end

  test "a killed child's work is continued from its receipt", %{delegate: delegate} do
    put_env(:agent_provider, Hanging)
    :ok = Agent.subscribe_turns()
    context = context()

    waiter = spawn(fn -> delegate.run.(%{"task" => "wait forever"}, context) end)
    assert_receive {:requested, child}, 2_000

    # The receipt was written before the work was submitted.
    assert {:ok, records} = Journal.Memory.load(context.session_id)
    assert [receipt] = CosmoHost.Agent.DelegationReceipts.resumable(records)
    assert receipt["child_id"] == child
    assert receipt["work_order"] == "wait forever"

    Process.exit(waiter, :kill)
    assert_receive {:agent_turn, ^child, %{"reason" => "interrupted"}}, 2_000

    # A successor takes the same work order up from the receipt.
    start_supervised!({Scripted, [reply("finished at last")]})
    put_env(:agent_provider, Scripted)

    assert {:ok, "finished at last"} = Delegate.continue_child(child, context)

    assert {:ok, records} = Journal.Memory.load(context.session_id)
    assert [continuation] = CosmoHost.Agent.DelegationReceipts.continuations(records)
    assert continuation["child_id"] == child
    assert continuation["id"] == "cont-" <> child

    receipts = CosmoHost.Agent.DelegationReceipts.receipts(records)
    successor = Enum.find(receipts, &(&1["continues"] == child))
    assert successor["status"] == "completed"
    assert successor["outcome"] == "finished at last"
    assert CosmoHost.Agent.DelegationReceipts.resumable(records) == []

    assert {:error, message} = Delegate.continue_child(child, context)
    assert message =~ "already continued"
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp context do
    Map.merge(
      %{
        session_id: "agt-parent-#{System.unique_integer([:positive])}",
        turn: 1,
        principal: "operator",
        kind: "primary",
        depth: 0,
        tools: ["delegate"]
      },
      %{}
    )
    |> Map.update!(:tools, fn tools ->
      Enum.map(
        tools,
        &Enum.find(Application.fetch_env!(:cosmo_host, :agent_tools), fn t -> t.name == &1 end)
      )
    end)
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end
end
