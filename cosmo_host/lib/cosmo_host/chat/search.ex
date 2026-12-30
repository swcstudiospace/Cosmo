defmodule CosmoHost.Chat.Search do
  @moduledoc """
  Searches chats by title and durable journal content.

  A blank query matches every chat. Otherwise chat titles (falling back to
  the session status title, then `"New chat"`) and journal hits for the
  chat sessions are matched case-insensitively; content matches carry a
  short snippet around the first matching line.
  """

  alias CosmoHost.Agent.Journal

  @snippet_width 160
  @snippet_context 70
  @search_limit 200

  @doc """
  Returns the matching chat ids and one content snippet per matching chat.
  """
  @spec search([CosmoHost.Chat.chat()], map(), String.t()) :: %{
          ids: MapSet.t(String.t()),
          snippets: %{String.t() => String.t()}
        }
  def search(chats, statuses, query)
      when is_list(chats) and is_map(statuses) and is_binary(query) do
    if String.valid?(query) do
      do_search(chats, statuses, query)
    else
      all_ids(chats)
    end
  end

  def search(chats, _statuses, _query) when is_list(chats), do: all_ids(chats)
  def search(_chats, _statuses, _query), do: %{ids: MapSet.new(), snippets: %{}}

  defp all_ids(chats), do: %{ids: MapSet.new(chats, &Map.get(&1, :id)), snippets: %{}}

  defp do_search(chats, statuses, query) do
    trimmed = String.trim(query)

    if trimmed == "" do
      all_ids(chats)
    else
      needle = String.downcase(trimmed)
      chat_ids = MapSet.new(chats, &Map.get(&1, :id))
      title_ids = title_matches(chats, statuses, needle)
      hits = journal_hits(trimmed)
      {content_ids, snippets} = content_matches(hits, chat_ids, needle)

      %{ids: MapSet.union(title_ids, content_ids), snippets: snippets}
    end
  end

  defp title_matches(chats, statuses, needle) do
    Enum.reduce(chats, MapSet.new(), fn chat, ids ->
      title = chat_title(chat, statuses)

      if is_binary(title) and String.valid?(title) and
           String.contains?(String.downcase(title), needle),
         do: MapSet.put(ids, Map.get(chat, :id)),
         else: ids
    end)
  end

  defp chat_title(chat, statuses) do
    Map.get(chat, :title) || status_title(statuses, Map.get(chat, :id)) || "New chat"
  end

  defp status_title(statuses, id) do
    case Map.get(statuses, id) do
      %{"title" => title} when is_binary(title) -> title
      _ -> nil
    end
  end

  defp journal_hits(query) do
    case Journal.default().search(query, @search_limit) do
      {:ok, hits} when is_list(hits) -> hits
      hits when is_list(hits) -> hits
      _ -> []
    end
  rescue
    _ -> []
  catch
    _, _ -> []
  end

  defp content_matches(hits, chat_ids, needle) do
    Enum.reduce(hits, {MapSet.new(), %{}}, fn
      %{"session_id" => session_id, "text" => text}, {ids, snippets}
      when is_binary(session_id) and is_binary(text) ->
        if String.valid?(text) and MapSet.member?(chat_ids, session_id) do
          ids = MapSet.put(ids, session_id)

          snippets =
            if Map.has_key?(snippets, session_id) do
              snippets
            else
              case snippet(text, needle) do
                nil -> snippets
                snippet -> Map.put(snippets, session_id, snippet)
              end
            end

          {ids, snippets}
        else
          {ids, snippets}
        end

      _hit, acc ->
        acc
    end)
  end

  defp snippet(text, needle) do
    case Enum.find(String.split(text, ~r/\r\n|\n|\r/), &contains?(needle, &1)) do
      nil ->
        nil

      line ->
        line = String.trim(line)

        if String.length(line) > @snippet_width,
          do: window(line, needle),
          else: line
    end
  end

  defp contains?(needle, line), do: String.contains?(String.downcase(line), needle)

  defp window(line, needle) do
    length = String.length(line)

    {match_start, match_length} =
      case Regex.run(~r/#{Regex.escape(needle)}/i, line, return: :index) do
        [{start, size}] ->
          {char_index(line, start), String.length(binary_part(line, start, size))}

        _ ->
          {0, 0}
      end

    start = max(match_start - @snippet_context, 0)
    finish = min(match_start + match_length + @snippet_context, length)

    leading = if start > 0, do: "…", else: ""
    trailing = if finish < length, do: "…", else: ""

    leading <> String.slice(line, start, finish - start) <> trailing
  end

  defp char_index(line, byte_offset) do
    line
    |> binary_part(0, byte_offset)
    |> String.length()
  end
end
