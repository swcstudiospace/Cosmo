defmodule CosmoHost.Agent.Graph.Harness do
  @moduledoc """
  Turn nodes on the continuum harness: graph `agent-<session>`, node
  `turn-<n>`. LAND cites a receipt that summarizes the turn.

  A rejected gate would leave the node held with its question consumed, while
  the turn goes on (the model is told the call was denied). So after recording
  the rejection the node is reproposed and activated again.
  """

  @behaviour CosmoHost.Agent.Graph

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Harness

  @impl true
  def open_turn(session_id, turn, title, owner) do
    case Harness.propose("agent-" <> session_id, "turn-#{turn}", title, owner) do
      {:ok, %{"node_id" => node_id, "state" => "proposed"}} ->
        with :ok <- result(Harness.activate(node_id)), do: {:ok, node_id}

      {:ok, %{"node_id" => node_id}} ->
        {:ok, node_id}

      other ->
        result(other)
    end
  end

  @impl true
  def gate(node_id, question), do: result(Harness.gate(node_id, question))

  @impl true
  def answer_gate(node_id, "approve"), do: result(answer(node_id, "approve"))

  def answer_gate(node_id, "reject") do
    with :ok <- result(answer(node_id, "reject")),
         :ok <- result(Harness.repropose(node_id, "gate rejected; the turn goes on")) do
      result(Harness.activate(node_id))
    end
  end

  @impl true
  def land(node_id, entries) do
    receipt_id = "rcpt-turnland-" <> String.replace(node_id, "/", "-")

    detail =
      Jason.encode!(%{
        node: node_id,
        entries: length(entries),
        last_seq: entries |> Enum.map(& &1["seq"]) |> Enum.max(fn -> 0 end)
      })

    case Ledger.seed_receipt(receipt_id, "agent.turn", "OK", detail, node_id) do
      :ok -> result(Harness.land(node_id, "ledger://receipts/" <> receipt_id))
      {:error, _} = error -> error
    end
  end

  @impl true
  def hold(node_id, reason), do: result(Harness.hold(node_id, reason))

  @impl true
  def resume(node_id), do: result(Harness.resume(node_id))

  defp answer(node_id, decision), do: Harness.answer_gate(node_id, decision, "", engine: true)

  defp result({:ok, _view}), do: :ok
  defp result({:refused, why}), do: {:error, {:refused, why}}
  defp result({:error, _} = error), do: error
end
