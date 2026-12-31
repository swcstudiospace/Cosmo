# Origin: wanda
defmodule CosmoHost.Agent.History do
  @moduledoc """
  Looks up, in a session's journal, what compaction or the prompt ceiling took
  out of the model's context. The journal keeps every input, reply and result as
  it was first; `summary` records are not searched.

  A message's row is its place among those messages, from 0.
  """

  alias CosmoHost.Agent.BlobStore

  # The tool's own calls and results would match every query.
  @name "history_search"
  @kinds ["input", "assistant", "tool_result"]
  @max_query 256
  @max_id 4_096
  @max_offset 1_000_000_000
  @max_matches 20
  @max_limit 100
  @max_page 8_000
  @before 80
  @following 160

  @doc """
  Answers one call from the session's journal. Each answer reads the whole
  journal, so calls for one session are answered one at a time.

  Optional windowing: `tail` limits lookup to the last N messages (their rows
  keep their absolute numbers), `limit` bounds matches or listed messages, and
  `cursor` (the `next_cursor` of a previous answer) continues where it left off.
  """
  @spec run(term(), module(), String.t()) :: {:ok, map()} | {:error, String.t()}
  def run(args, journal, session_id) do
    with {:ok, asked, offset} <- asked(args) do
      # The lock of a caller that dies is given up.
      :global.trans(
        {{__MODULE__, session_id}, self()},
        fn -> look_up(asked, offset, journal, session_id) end,
        [node()]
      )
    end
  end

  defp look_up(asked, offset, journal, session_id) do
    case journal.load(session_id) do
      {:ok, records} ->
        messages = Enum.filter(records, &(&1["kind"] in @kinds))
        answer(asked, offset, messages)

      {:error, _reason} ->
        {:error, "the history cannot be read"}
    end
  end

  # A model may give `null` for what it leaves out.
  defp asked(args) when is_map(args) do
    args = Map.reject(args, fn {_key, value} -> is_nil(value) end)
    offset = Map.get(args, "offset", 0)
    cursor = args["cursor"]
    limit = args["limit"]
    tail = args["tail"]

    with true <- is_integer(offset) and offset >= 0 and offset <= @max_offset,
         true <- valid_limit?(limit),
         true <- tail == nil or (is_integer(tail) and tail >= 0 and tail <= @max_offset),
         {:ok, offset} <- cursor_offset(cursor, offset),
         selected = args |> Map.take(["query", "row", "id"]) |> Map.to_list(),
         {:ok, key} <- selection(selected, limit, tail),
         true <- sound_selection?(key) do
      {:ok, key, %{offset: offset, limit: limit, tail: tail}}
    else
      _other -> refused()
    end
  end

  defp asked(_args), do: refused()

  defp valid_limit?(nil), do: true
  defp valid_limit?(limit), do: is_integer(limit) and limit >= 1 and limit <= @max_limit

  defp cursor_offset(nil, offset), do: {:ok, offset}

  defp cursor_offset("offset:" <> number, _offset) do
    case Integer.parse(number) do
      {value, ""} when value >= 0 and value <= @max_offset -> {:ok, value}
      _other -> :error
    end
  end

  defp cursor_offset(_cursor, _offset), do: :error

  defp selection([{key, value}], _limit, _tail) when key in ["query", "row", "id"] do
    {:ok, {:key, key, value}}
  end

  defp selection([], limit, tail) when limit != nil or tail != nil, do: {:ok, :list}
  defp selection(_selection, _limit, _tail), do: :error

  defp sound_selection?(:list), do: true
  defp sound_selection?({:key, key, value}), do: sound?(key, value)

  defp sound?("query", query), do: text?(query, @max_query)
  defp sound?("row", row), do: is_integer(row) and row >= 0
  defp sound?("id", id), do: text?(id, @max_id)

  defp text?(value, most),
    do: is_binary(value) and byte_size(value) in 1..most and String.valid?(value)

  defp refused,
    do:
      {:error,
       "give one of `query` (a string of 1 to #{@max_query} bytes), `row` (an integer from 0) " <>
         "or `id` (a string of 1 to #{@max_id} bytes), and if wanted `offset` (an integer from " <>
         "0 to #{@max_offset}), `limit`, `tail` or `cursor`"}

  defp answer({:key, "query", query}, window, messages) do
    pattern = Regex.compile!(Regex.escape(query), "iu")
    {messages, start} = tailed(messages, window.tail)

    found =
      for {message, row} <- Enum.with_index(messages, start),
          text = searched(message),
          [{at, length}] <- [Regex.run(pattern, text, return: :index)],
          do: {message, row, text, at, length}

    take = window.limit || @max_matches
    total = length(found)
    matches = found |> Enum.drop(window.offset) |> Enum.take(take) |> Enum.map(&match/1)
    next = next_cursor(window.offset + length(matches), total)

    {:ok,
     %{"matches" => matches, "total" => total}
     |> maybe_put("next_cursor", next)}
  end

  defp answer({:key, "row", row}, window, messages) do
    offset = window.offset

    case Enum.at(messages, row) do
      nil -> {:error, "there is no row #{row}: the history has #{length(messages)} rows"}
      message -> page(message, row, offset, messages)
    end
  end

  # An id may have been used again in a later turn: the latest is given.
  defp answer({:key, "id", id}, window, messages) do
    offset = window.offset
    {messages, start} = tailed(messages, window.tail)

    messages
    |> Enum.with_index(start)
    |> Enum.reverse()
    |> Enum.find(fn {message, _row} -> message["id"] == id end)
    |> case do
      nil -> {:error, "no message has that id"}
      {message, row} -> page(message, row, offset, messages)
    end
  end

  defp answer(:list, window, messages) do
    {messages, start} = tailed(messages, window.tail)
    total = length(messages)
    take = min(window.limit || @max_matches, @max_limit)

    page =
      messages
      |> Enum.with_index(start)
      |> Enum.drop(window.offset)
      |> Enum.take(take)
      |> Enum.map(fn {message, row} ->
        header(message, row)
        |> Map.put("preview", preview(message, row, messages))
      end)

    next = next_cursor(window.offset + length(page), total)

    {:ok,
     %{
       "messages" => page,
       "total" => total,
       "offset" => window.offset,
       "limit" => take
     }
     |> maybe_put("next_cursor", next)
     |> maybe_put("next_offset", from_cursor(next))}
  end

  defp tailed(messages, nil), do: {messages, 0}

  defp tailed(messages, n) do
    start = max(length(messages) - n, 0)
    {Enum.drop(messages, start), start}
  end

  defp next_cursor(next, total) when next < total, do: "offset:" <> Integer.to_string(next)
  defp next_cursor(_next, _total), do: nil

  defp from_cursor("offset:" <> number) do
    case Integer.parse(number) do
      {value, ""} -> value
      _other -> nil
    end
  end

  defp from_cursor(_cursor), do: nil

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp preview(message, row, messages) do
    text = shown(message, row, messages)

    if byte_size(text) > 500,
      do: binary_part(text, 0, boundary(text, 500)),
      else: text
  end

  defp match({message, row, text, at, length}) do
    from = boundary(text, max(at - @before, 0))
    to = boundary(text, min(at + length + @following, byte_size(text)))
    Map.put(header(message, row), "snippet", binary_part(text, from, to - from))
  end

  defp page(message, row, offset, messages) do
    text = shown(message, row, messages)
    size = byte_size(text)

    if offset > size do
      {:error, "the offset is past the end of the message, which has #{size} bytes"}
    else
      from = boundary(text, offset)
      to = boundary(text, min(from + @max_page, size))

      {:ok,
       header(message, row)
       |> Map.put("text", binary_part(text, from, to - from))
       |> Map.put("next_offset", if(to < size, do: to))}
    end
  end

  defp header(message, row) do
    message
    |> Map.take(["id", "name"])
    |> Map.merge(%{"role" => role(message), "row" => row})
  end

  defp role(%{"kind" => "input"}), do: "user"
  defp role(%{"kind" => "assistant"}), do: "assistant"
  defp role(%{"kind" => "tool_result"}), do: "tool"

  # The start of the character that holds the byte at `at`, or the end of the text.
  defp boundary(text, at) when at > 0 and at < byte_size(text) do
    if Bitwise.band(:binary.at(text, at), 0xC0) == 0x80, do: boundary(text, at - 1), else: at
  end

  defp boundary(_text, at), do: at

  # What a query is matched against: the strings as they are, so that quotes and
  # line breaks are found as the model saw them.
  defp searched(%{"kind" => "tool_result", "name" => @name}), do: ""

  defp searched(%{"kind" => "assistant", "text" => text, "calls" => calls}) do
    calls = Enum.reject(calls, &(&1["name"] == @name))
    Enum.join([texts(text) | Enum.map(calls, &"#{&1["name"]} #{texts(&1["args"])}")], "\n")
  end

  defp searched(%{"kind" => "tool_result"} = message), do: texts(BlobStore.content(message))
  defp searched(message), do: texts(message["content"])

  defp texts(map) when is_map(map),
    do: Enum.map_join(map, "\n", fn {key, value} -> "#{key}: #{texts(value)}" end)

  defp texts(list) when is_list(list), do: Enum.map_join(list, "\n", &texts/1)
  defp texts(value), do: written(value)

  # What a page is cut from: a result comes with the name and arguments of its call.
  defp shown(%{"kind" => "tool_result", "id" => id} = message, row, messages) do
    call =
      messages
      |> Enum.take(row)
      |> Enum.reverse()
      |> Enum.find_value(fn earlier ->
        Enum.find(Map.get(earlier, "calls", []), &(&1["id"] == id))
      end)

    status = Enum.join([message["status"] | List.wrap(message["why"])], ", ")

    "#{message["name"]} #{written(call["args"])} (#{status})\n#{written(BlobStore.content(message))}"
  end

  defp shown(%{"kind" => "assistant", "text" => text, "calls" => calls}, _row, _messages) do
    lines = Enum.map(calls, &"#{&1["name"]} #{written(&1["args"])}")
    Enum.join([written(text) | lines], "\n")
  end

  defp shown(message, _row, _messages), do: written(message["content"])

  defp written(nil), do: ""
  defp written(text) when is_binary(text), do: text
  defp written(value), do: Jason.encode!(value)
end
