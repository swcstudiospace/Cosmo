defmodule CosmoHost.Agent.Journal.Ledger do
  @moduledoc """
  The journal in the continuum receipts ledger: one receipt per entry, tool
  `agent.journal`, correlation `agent/<session>`, the entry as JSON in
  `detail`. The id carries the zero-padded seq, so a retry overwrites.
  """

  @behaviour CosmoHost.Agent.Journal

  alias CosmoHost.Continuum.Ledger

  @tool "agent.journal"
  # Far beyond any real session: thousands of turns of tool calls.
  @max_rows 100_000
  @id_prefix "rcpt-agent-"
  @correlation_prefix "agent/"
  # Rows per statement.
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
    if :binary.match(query, <<0>>) == :nomatch do
      collect(query, limit, 0, [])
    else
      {:error, :invalid_input}
    end
  end

  # The SQL is only a pre-filter: page through it until `limit` exact hits
  # are found or it is exhausted, so metadata matches cannot starve the
  # result the way a single `limit * 3` cap could.
  defp collect(query, limit, offset, acc) do
    case Ledger.query(search_sql(query, limit, offset)) do
      {:ok, rows} ->
        needle = String.downcase(query)

        hits =
          acc ++
            for [@correlation_prefix <> session_id, detail] <- rows,
                hit <- [CosmoHost.Agent.Journal.hit(session_id, Jason.decode!(detail), needle)],
                hit != nil do
              hit
            end

        if length(hits) >= limit or rows == [] do
          {:ok, Enum.take(hits, limit)}
        else
          collect(query, limit, offset + length(rows), hits)
        end

      {:error, _} = error ->
        if acc == [], do: error, else: {:ok, Enum.take(acc, limit)}
    end
  end

  @doc false
  # The query is matched against the entry's JSON text field (`content` for
  # inputs, `text` otherwise), encoded the same way; `instr` has no
  # wildcards and `esc` keeps it inside its literal. The needle must occur
  # at or after that field's value, and the exact hit check still runs in
  # Elixir, so matches elsewhere in the JSON never count as hits.
  @spec search_sql(String.t(), pos_integer(), non_neg_integer()) :: String.t()
  def search_sql(query, limit, offset \\ 0) when is_integer(limit) and is_integer(offset) do
    needle = query |> Jason.encode!() |> String.slice(1..-2//1) |> String.downcase()
    fields = %{"input" => "content", "assistant" => "text", "summary" => "text"}

    kinds =
      Enum.map_join(CosmoHost.Agent.Journal.searched_kinds(), " OR ", fn kind ->
        field = fields[kind]
        from = byte_size(field) + 3

        "(instr(detail, '\"kind\":\"#{kind}\"') > 0 AND " <>
          "instr(lower(substr(detail, instr(lower(detail), '\"#{field}\":\"') + #{from})), " <>
          "'#{Ledger.esc(needle)}') > 0)"
      end)

    "SELECT correlation_id, detail FROM continuum_receipts " <>
      "WHERE tool = '#{@tool}' AND (#{kinds}) ORDER BY ts DESC " <>
      "LIMIT #{limit * 3} OFFSET #{offset}"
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

  # Keyset pages until an empty one: a short page does not prove the end, and
  # dropped history would have its seqs assigned again. Past the cap the load
  # fails rather than exhaust memory.
  defp pages(read, key, last \\ "", acc \\ [], count \\ 0) do
    case read.(last) do
      {:ok, []} -> {:ok, Enum.concat(Enum.reverse(acc))}
      {:ok, rows} when count + length(rows) > @max_rows -> {:error, :journal_too_large}
      {:ok, rows} -> pages(read, key, key.(List.last(rows)), [rows | acc], count + length(rows))
      {:error, _} = error -> error
    end
  end
end
