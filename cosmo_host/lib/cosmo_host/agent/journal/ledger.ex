defmodule CosmoHost.Agent.Journal.Ledger do
  @moduledoc """
  The journal in the continuum receipts ledger: one receipt per entry, tool
  `agent.journal`, correlation `agent/<session>`, the entry as JSON in
  `detail`. The id carries the zero-padded seq, so a retry overwrites.
  """

  @behaviour CosmoHost.Agent.Journal

  alias CosmoHost.Continuum.Ledger

  @tool "agent.journal"
  @id_prefix "rcpt-agent-"
  @correlation_prefix "agent/"
  @limit 50_000

  @impl true
  def append(session_id, entries) do
    Enum.reduce_while(entries, :ok, fn entry, :ok ->
      seq = entry["seq"] |> Integer.to_string() |> String.pad_leading(10, "0")

      case Ledger.seed_receipt(
             @id_prefix <> session_id <> "-" <> seq,
             @tool,
             "OK",
             Jason.encode!(entry),
             @correlation_prefix <> session_id
           ) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @impl true
  def load(session_id) do
    with {:ok, receipts} <-
           all_receipts(&Ledger.receipts_for_correlation(@correlation_prefix <> session_id, &1)) do
      entries =
        for %{"tool" => @tool, "detail" => detail} <- receipts do
          Jason.decode!(detail)
        end

      {:ok, Enum.sort_by(entries, & &1["seq"])}
    end
  end

  @impl true
  def sessions do
    with {:ok, receipts} <- all_receipts(&Ledger.recent_receipts_by_prefix(@id_prefix <> "agt-", &1)) do
      ids =
        for %{"correlation_id" => @correlation_prefix <> session_id} <- receipts, uniq: true do
          session_id
        end

      {:ok, ids}
    end
  end

  # Ledger reads are newest-first LIMITs with no offset, so page by
  # escalating the limit until a short page proves the read exhausted.
  # Truncating at @limit would silently drop journal history on revival.
  defp all_receipts(read), do: all_receipts(read, @limit)

  defp all_receipts(read, limit) do
    case read.(limit) do
      {:ok, receipts} when length(receipts) < limit -> {:ok, receipts}
      {:ok, _receipts} -> all_receipts(read, limit * 2)
      {:error, _} = error -> error
    end
  end
end
