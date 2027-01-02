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
    * an answer arriving through the session-provider seam's dispatch
      surface (the `:agent_muse_session` channel the owner's card
      answer travels) is consumed by `answer/3`, which writes the
      `hitl.answer` receipt and returns the decision the harness then
      drives into the machine.

  A question is *pending* while its node is gated: the machine is the
  record, the receipts are its trace.
  """

  alias CosmoHost.Continuum.{Ledger, Machine, Node}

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
  The node's pending gate question: `{:ok, receipt}` while the node is
  gated (`"receipt_id"` is nil when the ledger holds no receipt for the
  question), `:none` when it is not, `{:error, reason}` when the node's
  state or the receipt cannot be read.
  """
  def pending(node_id) do
    with {:ok, _pid} <- Node.ensure_node(node_id),
         {:ok, machine} <- Node.read(node_id) do
      if Machine.state(machine) == "gated" do
        with {:ok, receipt_id} <- question_receipt(node_id) do
          {:ok,
           %{
             "receipt_id" => receipt_id,
             "correlation_id" => node_id,
             "tool" => "hitl.question",
             "detail" => Machine.context(machine)["gateQuestion"]
           }}
        end
      else
        :none
      end
    end
  end

  defp question_receipt(node_id) do
    case Ledger.latest_receipt(node_id, "hitl.question") do
      {:ok, %{"receipt_id" => id}} -> {:ok, id}
      :none -> {:ok, nil}
      {:error, _} = error -> error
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
