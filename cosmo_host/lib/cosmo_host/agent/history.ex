# Origin: wanda
defmodule CosmoHost.Agent.History do
  @moduledoc """
  Looks up, in a session's journal, what compaction or the prompt ceiling took
  out of the model's context. The journal keeps every input, reply and result as
  it was first; `summary` records are not searched.

  A message's row is its place among those messages, from 0.
  """

  # The tool's own calls and results would match every query.
  @name "history_search"
  @kinds ["input", "assistant", "tool_result"]
  @max_query 256
  @max_id 4_096
  @max_offset 1_000_000_000
  @max_matches 20
  @max_page 8_000
  @before 80
  @following 160

  @doc """
  Answers one call from the session's journal. Each answer reads the whole
  journal, so calls for one session are answered one at a time.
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
      {:ok, records} -> answer(asked, offset, Enum.filter(records, &(&1["kind"] in @kinds)))
      {:error, _reason} -> {:error, "the history cannot be read"}
    end
  end

  # A model may give `null` for what it leaves out.
  defp asked(args) when is_map(args) do
    args = Map.reject(args, fn {_key, value} -> is_nil(value) end)
    offset = Map.get(args, "offset", 0)

    with true <- is_integer(offset) and offset >= 0 and offset <= @max_offset,
         [{key, value}] <- args |> Map.take(["query", "row", "id"]) |> Map.to_list(),
         true <- sound?(key, value) do
      {:ok, {key, value}, offset}
    else
      _other -> refused()
    end
  end

  defp asked(_args), do: refused()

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
         "0 to #{@max_offset})"}

  defp answer({"query", query}, offset, messages) do
    pattern = Regex.compile!(Regex.escape(query), "iu")

    found =
      for {message, row} <- Enum.with_index(messages),
          text = searched(message),
          [{at, length}] <- [Regex.run(pattern, text, return: :index)],
          do: {message, row, text, at, length}

    matches = found |> Enum.drop(offset) |> Enum.take(@max_matches) |> Enum.map(&match/1)
    {:ok, %{"matches" => matches, "total" => length(found)}}
  end

  defp answer({"row", row}, offset, messages) do
    case Enum.at(messages, row) do
      nil -> {:error, "there is no row #{row}: the history has #{length(messages)} rows"}
      message -> page(message, row, offset, messages)
    end
  end

  # An id may have been used again in a later turn: the latest is given.
  defp answer({"id", id}, offset, messages) do
    messages
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.find(fn {message, _row} -> message["id"] == id end)
    |> case do
      nil -> {:error, "no message has that id"}
      {message, row} -> page(message, row, offset, messages)
    end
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

    "#{message["name"]} #{written(call["args"])} (#{status})\n#{written(message["content"])}"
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
