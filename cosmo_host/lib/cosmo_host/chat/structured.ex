defmodule CosmoHost.Chat.Structured do
  @moduledoc """
  Parses structured tool output for the chat tool cards. Pure: no I/O, no atom
  creation from input, and bounded work on hostile input.

  * `{:json, term}` — the trimmed text decodes with `Jason.decode/1` to a map
    or a list.
  * `{:xml, [%{tag: tag, body: body}]}` — the text is one or more top-level
    XML tag sections (`<content>…</content>`), optionally preceded by an HTML
    comment.
  * `:text` — anything else (plain text, scalars, malformed JSON or XML).
  """

  # Tool output is clipped before it reaches the chat cards; these caps keep
  # direct callers bounded too.
  @max_bytes 512_000
  @max_sections 200
  @max_tag_length 64
  @max_attrs_bytes 1_024

  @type section :: %{tag: String.t(), body: String.t()}
  @type result :: {:json, map() | list()} | {:xml, [section()]} | :text

  @spec parse(term()) :: result()
  def parse(text) when is_binary(text) do
    if byte_size(text) > @max_bytes do
      :text
    else
      trimmed = String.trim(text)

      cond do
        trimmed == "" ->
          :text

        json_candidate?(trimmed) ->
          case Jason.decode(trimmed) do
            {:ok, term} when is_map(term) or is_list(term) -> {:json, term}
            _other -> :text
          end

        true ->
          case parse_xml(trimmed) do
            {:ok, sections} -> {:xml, sections}
            :error -> :text
          end
      end
    end
  end

  def parse(_other), do: :text

  defp json_candidate?(text) do
    String.starts_with?(text, "{") or String.starts_with?(text, "[")
  end

  # --- XML sections ----------------------------------------------------------

  defp parse_xml(text) do
    text = text |> strip_leading_comment() |> String.trim_leading()
    if text == "", do: :error, else: parse_sections(text, [], 0)
  end

  defp strip_leading_comment(<<"<!--", rest::binary>>) do
    case :binary.match(rest, "-->") do
      {pos, 3} ->
        size = pos + 3
        <<_::binary-size(^size), after_comment::binary>> = rest
        after_comment

      :nomatch ->
        ""
    end
  end

  defp strip_leading_comment(text), do: text

  defp parse_sections("", acc, count) do
    if acc == [] or count == 0, do: :error, else: {:ok, Enum.reverse(acc)}
  end

  defp parse_sections(_text, _acc, count) when count >= @max_sections, do: :error

  defp parse_sections(text, acc, count) do
    case parse_section(text) do
      {:ok, section, rest} ->
        parse_sections(String.trim_leading(rest), [section | acc], count + 1)

      :error ->
        :error
    end
  end

  defp parse_section(<<"<", rest::binary>>) do
    case take_tag_name(rest) do
      {:ok, tag, after_name} ->
        case opening_rest(after_name) do
          {:self_closing, after_tag} ->
            {:ok, %{tag: tag, body: ""}, after_tag}

          {:ok, after_open} ->
            find_close(tag, after_open)

          :error ->
            :error
        end

      :error ->
        :error
    end
  end

  defp parse_section(_text), do: :error

  defp take_tag_name(<<first, _::binary>> = bin)
       when (first >= ?a and first <= ?z) or (first >= ?A and first <= ?Z) do
    size = byte_size(bin)
    len = name_len(bin, 1, size)

    if len > @max_tag_length do
      :error
    else
      <<name::binary-size(^len), rest::binary>> = bin
      {:ok, name, rest}
    end
  end

  defp take_tag_name(_bin), do: :error

  defp name_len(bin, pos, size) do
    if pos < size and name_byte?(:binary.at(bin, pos)),
      do: name_len(bin, pos + 1, size),
      else: pos
  end

  defp name_byte?(b) do
    (b >= ?a and b <= ?z) or (b >= ?A and b <= ?Z) or (b >= ?0 and b <= ?9) or b == ?_ or
      b == ?-
  end

  defp opening_rest(<<">", rest::binary>>), do: {:ok, rest}
  defp opening_rest(<<"/", ">", rest::binary>>), do: {:self_closing, rest}

  defp opening_rest(<<b, _::binary>> = bin) when b in [?\s, ?\t, ?\n, ?\r] do
    skip_attrs(bin, 0)
  end

  defp opening_rest(_bin), do: :error

  defp skip_attrs(_bin, walked) when walked > @max_attrs_bytes, do: :error
  defp skip_attrs(<<>>, _walked), do: :error
  defp skip_attrs(<<"/", ">", rest::binary>>, _walked), do: {:self_closing, rest}
  defp skip_attrs(<<">", rest::binary>>, _walked), do: {:ok, rest}

  defp skip_attrs(<<q, rest::binary>>, walked) when q in [?", ?'] do
    case :binary.match(rest, <<q>>) do
      {pos, 1} ->
        consumed = pos + 2

        if walked + consumed > @max_attrs_bytes do
          :error
        else
          size = pos + 1
          <<_::binary-size(^size), remaining::binary>> = rest
          skip_attrs(remaining, walked + consumed)
        end

      :nomatch ->
        :error
    end
  end

  defp skip_attrs(<<"<", _::binary>>, _walked), do: :error
  defp skip_attrs(<<_b, rest::binary>>, walked), do: skip_attrs(rest, walked + 1)

  # Scans `bin` for the closing `</tag>`, counting nested `<tag>` sections.
  defp find_close(tag, bin), do: scan_close(tag, bin, 0, byte_size(bin), 1)

  defp scan_close(_tag, _bin, pos, size, _depth) when pos >= size, do: :error

  defp scan_close(tag, bin, pos, size, depth) do
    case :binary.match(bin, "<", scope: {pos, size - pos}) do
      :nomatch ->
        :error

      {at, 1} ->
        segment = :binary.part(bin, at, size - at)

        case token_at(segment, tag) do
          {:close, rest} ->
            next = at + (byte_size(segment) - byte_size(rest))

            if depth == 1 do
              {:ok, %{tag: tag, body: :binary.part(bin, 0, at)}, rest}
            else
              scan_close(tag, bin, next, size, depth - 1)
            end

          {:open, rest} ->
            next = at + (byte_size(segment) - byte_size(rest))
            scan_close(tag, bin, next, size, depth + 1)

          {:self_closing, rest} ->
            next = at + (byte_size(segment) - byte_size(rest))
            scan_close(tag, bin, next, size, depth)

          :other ->
            scan_close(tag, bin, at + 1, size, depth)
        end
    end
  end

  defp token_at(<<"</", rest::binary>>, tag) do
    case take_tag_name(rest) do
      {:ok, ^tag, <<">", after_close::binary>>} -> {:close, after_close}
      _other -> :other
    end
  end

  defp token_at(<<"<", rest::binary>>, tag) do
    case take_tag_name(rest) do
      {:ok, ^tag, after_name} ->
        case opening_rest(after_name) do
          {:self_closing, after_tag} -> {:self_closing, after_tag}
          {:ok, after_tag} -> {:open, after_tag}
          :error -> :other
        end

      _other ->
        :other
    end
  end

  defp token_at(_segment, _tag), do: :other
end
