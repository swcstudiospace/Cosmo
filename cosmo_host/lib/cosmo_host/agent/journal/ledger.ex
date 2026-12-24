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
  def search(query, limit) do
    with :nomatch <- :binary.match(query, <<0>>),
         {:ok, rows} <- Ledger.query(search_sql(query, limit)) do
      needle = String.downcase(query)

      hits =
        for [@correlation_prefix <> session_id, detail] <- rows,
            hit <- [CosmoHost.Agent.Journal.hit(session_id, Jason.decode!(detail), needle)],
            hit != nil do
          hit
        end

      {:ok, Enum.take(hits, limit)}
    else
      {:error, _} = error -> error
      _nul -> {:error, :invalid_input}
    end
  end

  @doc false
  # The query is matched against the entry's JSON, so it is encoded the same
  # way; `instr` has no wildcards and `esc` keeps it inside its literal. Rows
  # that match outside the text are dropped after decoding, hence the margin.
  @spec search_sql(String.t(), pos_integer()) :: String.t()
  def search_sql(query, limit) when is_integer(limit) do
    needle = query |> Jason.encode!() |> String.slice(1..-2//1) |> String.downcase()

    kinds =
      Enum.map_join(CosmoHost.Agent.Journal.searched_kinds(), " OR ", fn kind ->
        ~s|instr(detail, '"kind":"#{kind}"') > 0|
      end)

    "SELECT correlation_id, detail FROM continuum_receipts " <>
      "WHERE tool = '#{@tool}' AND instr(lower(detail), '#{Ledger.esc(needle)}') > 0 " <>
      "AND (#{kinds}) ORDER BY ts DESC LIMIT #{limit * 3}"
  end

  @impl true
  def sessions do
    with {:ok, correlations} <-
           pages(&Ledger.correlations_after(@id_prefix <> "agt-", &1, @page), & &1) do
      {:ok, for(@correlation_prefix <> session_id <- correlations, do: session_id)}
    end
  end

  defp decode_all(receipts) do
    Enum.reduce_while(receipts, {:ok, []}, fn
      %{"tool" => @tool, "detail" => detail}, {:ok, acc} ->
        case Jason.decode(detail) do
          {:ok, entry} when is_map(entry) -> {:cont, {:ok, [entry | acc]}}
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
