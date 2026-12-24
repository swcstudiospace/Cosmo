defmodule CosmoHost.Agent.Graph.Memory do
  @moduledoc """
  A graph that only records what it was asked, for tests and for hosts without
  a ledger. It keeps the latest 1000 calls.
  """

  @behaviour CosmoHost.Agent.Graph

  use Agent

  @keep 1_000

  @spec start_link(term()) :: Agent.on_start()
  def start_link(_arg), do: Agent.start_link(fn -> [] end, name: __MODULE__)

  @doc "The calls made on the nodes of one session, oldest first."
  @spec calls(String.t()) :: [tuple()]
  def calls(session_id) do
    prefix = "agent-" <> session_id <> "/"

    __MODULE__
    |> Agent.get(& &1)
    |> Enum.filter(&String.starts_with?(elem(&1, 1), prefix))
    |> Enum.reverse()
  end

  @impl true
  def open_turn(session_id, turn, _title, _owner) do
    node_id = "agent-" <> session_id <> "/turn-#{turn}"
    record({:open_turn, node_id})
    {:ok, node_id}
  end

  @impl true
  def gate(node_id, question), do: record({:gate, node_id, question})

  @impl true
  def answer_gate(node_id, decision), do: record({:answer_gate, node_id, decision})

  @impl true
  def land(node_id, entries), do: record({:land, node_id, length(entries)})

  @impl true
  def hold(node_id, reason), do: record({:hold, node_id, reason})

  @impl true
  def resume(node_id), do: record({:resume, node_id})

  defp record(call), do: Agent.update(__MODULE__, &Enum.take([call | &1], @keep))
end
