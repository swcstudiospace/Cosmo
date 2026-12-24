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
  # Below the transport's page size, so each statement is one page.
  @page 10_000

  @impl true
  def append(session_id, entries) do
    Enum.reduce_while(entries, :ok, fn entry, :ok ->
      if is_integer(entry["seq"]) do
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
      else
        {:halt, {:error, :invalid_entry}}
      end
    end)
  rescue
    _ -> {:error, :invalid_entry}
  end

  @impl true
  def load(session_id) do
    correlation = @correlation_prefix <> session_id

    with {:ok, receipts} <-
           pages(&Ledger.receipts_after(correlation, &1, @page), & &1["receipt_id"]) do
      with {:ok, entries} <- decode_all(receipts) do
        {:ok, Enum.sort_by(entries, & &1["seq"])}
      end
    end
  end

  @impl true
  def sessions do
    with {:ok, correlations} <-
           pages(&Ledger.correlations_after(@id_prefix <> "agt-", &1, @page), & &1) do
      {:ok, for(@correlation_prefix <> session_id <- correlations, do: session_id)}
    end
  end

  # First receipt (the session record) plus the most recent page: listing a
  # stopped session must not page through its entire history. Falls back to
  # a streaming scan when either read is unavailable.
  @impl true
  def summary(session_id) do
    correlation = @correlation_prefix <> session_id
    prefix = @id_prefix <> session_id <> "-"

    with {:ok, [first]} <- Ledger.receipts_after(correlation, "", 1),
         {:ok, recent} <- Ledger.recent_receipts_by_prefix(prefix, 1_000),
         {:ok, entries} <- decode_all([first | recent]) do
      {:ok, CosmoHost.Agent.Journal.summarize(session_id, entries)}
    else
      _ -> streaming_summary(session_id, correlation)
    end
  end

  defp streaming_summary(session_id, correlation) do
    with {:ok, receipts} <-
           pages(&Ledger.receipts_after(correlation, &1, @page), & &1["receipt_id"]),
         {:ok, entries} <- decode_all(receipts) do
      {:ok, CosmoHost.Agent.Journal.summarize(session_id, entries)}
    end
  end

  defp decode_all(receipts) do
    Enum.reduce_while(receipts, {:ok, []}, fn
      %{"tool" => @tool, "detail" => detail}, {:ok, acc} ->
        case Jason.decode(detail) do
          {:ok, entry} when is_map(entry) and is_integer(entry["seq"]) ->
            {:cont, {:ok, [entry | acc]}}
          _ -> {:halt, {:error, :corrupt_journal}}
        end

      _other, {:ok, acc} ->
        {:cont, {:ok, acc}}
    end)
  rescue
    _ -> {:error, :corrupt_journal}
  end

  # Keyset pages: a ledger answer holds one page only, so a larger LIMIT would
  # silently drop journal history.
  defp pages(read, key, last \\ "", acc \\ []) do
    case read.(last) do
      {:ok, rows} when length(rows) < @page -> {:ok, Enum.concat(Enum.reverse([rows | acc]))}
      {:ok, rows} -> pages(read, key, key.(List.last(rows)), [rows | acc])
      {:error, _} = error -> error
    end
  end
end
