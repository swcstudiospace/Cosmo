defmodule CosmoHost.Harness.Relay do
  @moduledoc """
  The host side of the HITL relay (harness design §1.3 / contract §5).

  A gate raises a question onto the relay surface; the far end of the
  relay is Muse's chat cards — this module is deliberately only the
  host side: **raising, recording, and consuming an answer**. It
  builds no new channel to the owner.

  The relay surface is the estate's existing record surfaces, exactly
  as the design specifies the flow (`hitl.question` event → HITL card
  → `hitl.answer` → GATE_APPROVE / GATE_REJECT):

    * raising a gate writes a `hitl.question` receipt to the
      continuum ledger, correlated to the node — the question is on
      the node's record, next to the gate the machine recorded;
    * an answer arriving through the bridge/dispatch surface (the
      channel the owner's card answer travels) is consumed by
      `answer/3`, which writes the `hitl.answer` receipt and returns
      the decision the harness then drives into the machine.

  A question is *pending* while the newest relay receipt for its node
  is a question with no answer after it.
  """

  alias CosmoHost.Continuum.Ledger

  @doc """
  Raise a gate question for a node onto the relay. Returns
  `{:ok, receipt_id}` — the question is recorded in the ledger,
  correlated to the node, before this returns.
  """
  def raise_question(node_id, question) do
    id = relay_id("hitl-q")

    case Ledger.seed_receipt(id, "hitl.question", "raised", question, node_id) do
      :ok -> {:ok, id}
      {:error, _} = error -> error
    end
  end

  @doc """
  The node's pending gate question: `{:ok, receipt}` when the newest
  relay receipt for the node is an unanswered question, `:none` when
  no question is outstanding, `{:error, reason}` on ledger failure.
  """
  def pending(node_id) do
    case Ledger.receipts_for_correlation(node_id, 200) do
      {:ok, rows} ->
        relay_rows = Enum.filter(rows, &(&1["tool"] in ["hitl.question", "hitl.answer"]))

        case relay_rows do
          [%{"tool" => "hitl.question"} = question | _] -> {:ok, question}
          _ -> :none
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Consume an answer delivered for a node's pending question.
  `decision` is `"approve"` or `"reject"`; `note` is the answer's
  text as delivered. Writes the `hitl.answer` receipt and returns
  `{:ok, receipt_id}`.
  """
  def answer(node_id, decision, note \\ "") when decision in ["approve", "reject"] do
    id = relay_id("hitl-a")
    detail = if note in [nil, ""], do: decision, else: decision <> ": " <> note

    case Ledger.seed_receipt(id, "hitl.answer", decision, detail, node_id) do
      :ok -> {:ok, id}
      {:error, _} = error -> error
    end
  end

  defp relay_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
