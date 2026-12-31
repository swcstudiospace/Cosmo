defmodule CosmoHost.Agent.SessionIndex do
  @moduledoc """
  A rebuildable ranked full-text index over journal searchable records
  (`input`, `assistant`, `summary`), held in plain Elixir maps so the host needs
  no SQLite/FTS dependency.

  `build/1` folds sessions (records oldest first) into an index; `rebuild/2`
  builds one from a journal module; `search/3` answers a query against an index,
  ranked by how many query tokens matched and how often, newest first on ties.
  Snippets and match positions come with every hit, and `:branch` restricts
  search to one branch's visible records (default branch when omitted).
  """

  alias CosmoHost.Agent.Journal

  require Logger

  @before 80
  @after_match 160
  @default_limit 10
  @max_limit 100

  @type index :: %{
          version: non_neg_integer(),
          docs: [map()],
          terms: %{String.t() => [non_neg_integer()]}
        }

  @doc "Build an index from `[{session_id, records}]` (records oldest first)."
  @spec build([{String.t(), [map()]}]) :: index()
  def build(sessions) when is_list(sessions) do
    docs =
      for {session_id, records} <- sessions,
          branch <- Journal.branch_defs(records),
          branch_id = branch["branch"],
          entry <- Journal.records_on(records, branch_id),
          text = text(entry),
          is_binary(text) do
        tokens = tokens(text)

        %{
          "session_id" => session_id,
          "branch" => branch_id,
          "turn" => entry["turn"],
          "kind" => entry["kind"],
          "at" => entry["at"],
          "seq" => entry["seq"],
          "text" => text,
          "tokens" => tokens,
          "token_set" => MapSet.new(tokens)
        }
      end
      |> Enum.with_index()

    terms =
      Enum.reduce(docs, %{}, fn {doc, at}, acc ->
        doc["token_set"]
        |> Enum.reduce(acc, fn token, terms ->
          Map.update(terms, token, [at], &[at | &1])
        end)
      end)

    %{
      version: 1,
      docs: Enum.map(docs, &elem(&1, 0)),
      terms: terms
    }
  end

  @doc "Rebuild the index from `journal` (default: the configured journal)."
  @spec rebuild(module(), keyword()) :: {:ok, index()} | {:error, term()}
  def rebuild(journal \\ Journal.default(), opts \\ []) do
    with {:ok, sessions} <- load_sessions(journal, opts) do
      {:ok, build(sessions)}
    end
  end

  @doc "Rebuild the index from the journal and answer `query`."
  @spec query(module(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def query(journal, query, opts \\ []) do
    with {:ok, index} <- rebuild(journal, opts), do: search(index, query, opts)
  end

  @doc """
  Ranked hits for `query` in `index`. Options: `:limit` (default 10, max 100),
  `:offset` (default 0), `:branch` (default `"main"`; `:all` searches every
  branch), `:sessions` (list of session ids to keep). Each hit carries
  `session_id`, `branch`, `turn`, `kind`, `at`, `seq`, `text`, `snippet`,
  `matches` (character offsets in `text`), and `score`.
  """
  @spec search(index(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def search(index, query, opts \\ [])

  def search(index, query, opts) when is_binary(query) do
    qs = tokens(query)
    limit = limit(opts[:limit])
    offset = if is_integer(opts[:offset]) and opts[:offset] >= 0, do: opts[:offset], else: 0

    cond do
      qs == [] ->
        {:ok, []}

      not is_map(index) or not is_map(index["terms"] || index[:terms]) ->
        {:error, :invalid_index}

      true ->
        docs = index[:docs] || index["docs"] || []
        terms = index[:terms] || index["terms"] || %{}

        candidates =
          qs
          |> Enum.map(&postings(terms, &1))
          |> Enum.reduce(fn set, acc -> MapSet.intersection(acc, set) end)

        hits =
          for at <- candidates,
              doc = Enum.at(docs, at),
              branch_match?(doc, opts[:branch]),
              sessions_match?(doc, opts[:sessions]),
              score = score(doc, qs),
              score > 0 do
            hit(doc, qs, score)
          end

        unique = Enum.uniq_by(hits, &dedupe_key(&1, opts[:branch]))
        ranked = Enum.sort_by(unique, &{&1["score"], &1["at"] || "", &1["seq"] || 0}, :desc)

        {:ok, ranked |> Enum.drop(offset) |> Enum.take(limit)}
    end
  end

  def search(_index, query, _opts), do: {:error, {:invalid_query, query}}

  # Every doc whose token list contains a token containing `query_token`.
  defp postings(terms, query_token) do
    terms
    |> Enum.reduce(MapSet.new(), fn {term, ats}, acc ->
      if String.contains?(term, query_token) do
        Enum.reduce(ats, acc, &MapSet.put(&2, &1))
      else
        acc
      end
    end)
  end

  defp score(doc, qs) do
    matched =
      Enum.count(qs, fn q ->
        Enum.any?(doc["token_set"], &String.contains?(&1, q))
      end)

    if matched == length(qs) do
      occurrences =
        Enum.reduce(qs, 0, fn q, total ->
          total + Enum.count(doc["tokens"], &String.contains?(&1, q))
        end)

      100 * matched + occurrences
    else
      0
    end
  end

  defp hit(doc, qs, score) do
    text = doc["text"]
    matches = matches(text, qs)

    %{
      "session_id" => doc["session_id"],
      "branch" => doc["branch"],
      "turn" => doc["turn"],
      "kind" => doc["kind"],
      "at" => doc["at"],
      "seq" => doc["seq"],
      "text" => text,
      "snippet" => snippet(text, qs, matches),
      "matches" => matches,
      "score" => score
    }
  end

  @doc false
  def tokens(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.split(~r/\s+/u, trim: true)
  end

  def tokens(_text), do: []

  defp matches(text, qs) do
    lowered = String.downcase(text)

    for q <- qs,
        {at, len} <- all_positions(lowered, q, 0, []),
        do: %{"token" => q, "at" => at, "length" => len}
  end

  defp all_positions(text, needle, from, acc) when from <= byte_size(text) do
    case :binary.match(text, needle, scope: {from, byte_size(text) - from}) do
      {at, len} -> all_positions(text, needle, at + max(len, 1), [{at, len} | acc])
      :nomatch -> Enum.reverse(acc)
    end
  end

  defp snippet(text, _qs, matches) do
    at =
      case matches do
        [%{"at" => at, "length" => length} | _] -> {at, length}
        [] -> nil
      end

    case at do
      nil ->
        text |> String.slice(0, @before + @after_match) |> String.replace_invalid()

      {at, length} ->
        from = boundary(text, max(at - @before, 0))
        to = boundary(text, min(at + length + @after_match, byte_size(text)))
        binary_part(text, from, to - from) |> String.replace_invalid()
    end
  end

  defp boundary(text, at) when at > 0 and at < byte_size(text) do
    if Bitwise.band(:binary.at(text, at), 0xC0) == 0x80,
      do: boundary(text, at - 1),
      else: at
  end

  defp boundary(_text, at), do: at

  defp dedupe_key(%{"session_id" => session_id, "seq" => seq}, :all), do: {session_id, seq}

  defp dedupe_key(hit, _branch),
    do: {hit["session_id"], hit["seq"], hit["branch"], hit["kind"], hit["text"]}

  defp branch_match?(_doc, :all), do: true
  defp branch_match?(doc, nil), do: doc["branch"] == Journal.default_branch()
  defp branch_match?(doc, branch), do: doc["branch"] == branch

  defp sessions_match?(_doc, nil), do: true
  defp sessions_match?(doc, sessions), do: doc["session_id"] in sessions

  defp limit(nil), do: @default_limit

  defp limit(n) when is_integer(n), do: n |> max(1) |> min(@max_limit)
  defp limit(_n), do: @default_limit

  defp load_sessions(journal, opts) do
    ids =
      case opts[:sessions] do
        list when is_list(list) ->
          list

        _other ->
          case journal.sessions() do
            {:ok, ids} -> ids
            {:error, _} = error -> error
          end
      end

    if is_list(ids) do
      {:ok,
       Enum.reduce(ids, [], fn id, acc ->
         case journal.load(id) do
           {:ok, records} ->
             [{id, records} | acc]

           {:error, reason} ->
             Logger.error("session index: journal of #{id} not indexed: #{inspect(reason)}")
             acc
         end
       end)
       |> Enum.reverse()}
    else
      ids
    end
  end

  defp text(%{"kind" => kind} = entry) when kind in ["input", "assistant", "summary"] do
    entry["content"] || entry["text"]
  end

  defp text(_entry), do: nil
end
