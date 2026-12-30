defmodule CosmoHost.Chat.Markdown do
  @moduledoc """
  Small Markdown to HTML renderer for untrusted model and tool text.

  The output is built only from fixed tags and escaped input: raw HTML in the
  input is shown as text, and links are emitted for `http:`, `https:` and
  `mailto:` URLs only. Parsing is close to linear: emphasis and links are
  matched with a stack, and nesting depth, table width, the number of table
  cells, link length and the scanning spent on broken links are bounded.
  """

  @max_bytes 200_000
  # Nesting of lists and quotes, and of open inline delimiters.
  @max_block_depth 8
  @max_inline_depth 32
  @max_columns 64
  # Table cells in the whole text; a one-byte row renders as `columns` cells.
  @max_cells 5_000
  @max_url_bytes 1024

  @doc "Renders `text` as safe HTML. `nil` renders as nothing."
  @spec to_html(String.t() | nil) :: Phoenix.HTML.safe()
  def to_html(nil), do: {:safe, []}

  def to_html(text) when is_binary(text) do
    text = String.replace_invalid(text)

    if byte_size(text) > @max_bytes do
      {:safe, [~s(<pre class="cc-pre">), escape(text), "</pre>"]}
    else
      lines =
        text
        |> String.replace(<<0>>, "")
        |> String.replace(["\r\n", "\r"], "\n")
        |> String.split("\n")

      cells = :counters.new(1, [])
      :counters.put(cells, 1, @max_cells)

      {:safe, blocks(lines, 0, cells)}
    end
  end

  defp escape(text) do
    {:safe, escaped} = Phoenix.HTML.html_escape(text)
    escaped
  end

  # -- Blocks ----------------------------------------------------------------

  # `cells` counts the table cells still allowed.
  defp blocks(lines, depth, cells),
    do: lines |> parse_blocks(depth, cells) |> Enum.map(&render_block/1)

  defp render_block({:paragraph, text}), do: ["<p>", inline(text), "</p>"]
  defp render_block({:html, html}), do: html

  defp parse_blocks([], _depth, _cells), do: []

  defp parse_blocks([line | rest] = lines, depth, cells) do
    cond do
      blank?(line) ->
        parse_blocks(rest, depth, cells)

      fence = fence(line) ->
        {html, rest} = code_block(fence, rest)
        [{:html, html} | parse_blocks(rest, depth, cells)]

      heading = heading(line) ->
        [{:html, heading} | parse_blocks(rest, depth, cells)]

      rule?(line) ->
        [{:html, "<hr>"} | parse_blocks(rest, depth, cells)]

      depth < @max_block_depth and quote?(line) ->
        {quoted, rest} = Enum.split_while(lines, &quote?/1)
        inner = quoted |> Enum.map(&unquote_line/1) |> blocks(depth + 1, cells)
        [{:html, ["<blockquote>", inner, "</blockquote>"]} | parse_blocks(rest, depth, cells)]

      columns = table_columns(lines) ->
        {html, rest} = table(lines, columns, cells)
        [{:html, html} | parse_blocks(rest, depth, cells)]

      marker = depth < @max_block_depth && marker(line) ->
        {html, rest} = list(marker, rest, depth, cells)
        [{:html, html} | parse_blocks(rest, depth, cells)]

      true ->
        {more, rest} = paragraph(rest, depth, [])
        text = Enum.map_join([line | more], "\n", &String.trim/1)
        [{:paragraph, text} | parse_blocks(rest, depth, cells)]
    end
  end

  defp paragraph([line | rest] = lines, depth, acc) do
    if blank?(line) or interrupts?(lines, depth),
      do: {Enum.reverse(acc), lines},
      else: paragraph(rest, depth, [line | acc])
  end

  defp paragraph([], _depth, acc), do: {Enum.reverse(acc), []}

  defp interrupts?([line | _] = lines, depth) do
    fence(line) != nil or heading(line) != nil or rule?(line) or
      table_columns(lines) != nil or
      (depth < @max_block_depth and (quote?(line) or list_interrupts?(marker(line))))
  end

  # A wrapped sentence such as "... in\n1986. It" is not a list.
  defp list_interrupts?(nil), do: false
  defp list_interrupts?(%{type: :ul, content: content}), do: content != ""
  defp list_interrupts?(%{type: :ol, number: number}), do: number == 1

  defp blank?(line), do: String.trim(line) == ""

  # Fenced code

  defp fence(line) do
    case Regex.run(~r/\A( {0,3})(`{3,}|~{3,})(.*)\z/, line) do
      [_, indent, <<char, _::binary>> = marks, info] ->
        if char == ?~ or not String.contains?(info, "`"),
          do: %{indent: byte_size(indent), marks: marks, info: info}

      nil ->
        nil
    end
  end

  defp code_block(%{indent: indent, marks: marks, info: info}, lines) do
    {code, rest} = Enum.split_while(lines, &(not closing_fence?(&1, marks)))
    code = code |> Enum.map_intersperse("\n", &strip_spaces(&1, indent)) |> IO.iodata_to_binary()
    lang = language(info)
    {:safe, highlighted} = CosmoHost.Chat.Highlight.code(code, lang)

    html = [
      ~s(<div class="cc-code"><div class="cc-code-head"><span class="cc-code-lang">),
      escape(lang),
      ~s(</span><button type="button" class="cc-copy" data-cc-copy>Copy</button></div>),
      ~s(<pre><code class="hl">),
      highlighted,
      "</code></pre></div>"
    ]

    {html, Enum.drop(rest, 1)}
  end

  defp closing_fence?(line, <<char, _::binary>> = marks) do
    trimmed = strip_spaces(line, 3)

    String.starts_with?(trimmed, marks) and
      trimmed |> String.trim_trailing() |> String.trim_leading(<<char>>) == ""
  end

  defp language(info) do
    word = info |> String.split([" ", "\t"], trim: true) |> List.first("")
    if word =~ ~r/\A[A-Za-z0-9_+#.\-]{0,30}\z/, do: word, else: ""
  end

  # Removes at most `count` leading spaces.
  defp strip_spaces(" " <> rest, count) when count > 0, do: strip_spaces(rest, count - 1)
  defp strip_spaces(line, _count), do: line

  # Headings and rules

  defp heading(line) do
    case Regex.run(~r/\A {0,3}(\#{1,6})(?:[ \t]+(.*))?\z/, line) do
      nil ->
        nil

      [_, hashes | text] ->
        level = Integer.to_string(min(byte_size(hashes) + 2, 6))
        text = text |> List.first("") |> strip_closing_hashes()
        ["<h", level, ">", inline(text), "</h", level, ">"]
    end
  end

  defp strip_closing_hashes(text) do
    text = String.trim(text)
    stripped = String.trim_trailing(text, "#")

    if stripped == "" or String.ends_with?(stripped, " "),
      do: String.trim_trailing(stripped),
      else: text
  end

  # Three or more of one mark, with spaces and tabs anywhere between.
  defp rule?(<<space, rest::binary>>) when space in ~c" \t", do: rule?(rest)
  defp rule?(<<char, _::binary>> = marks) when char in ~c"-*_", do: marks?(marks, char, 0)
  defp rule?(_line), do: false

  defp marks?(<<char, rest::binary>>, char, count), do: marks?(rest, char, count + 1)

  defp marks?(<<space, rest::binary>>, char, count) when space in ~c" \t",
    do: marks?(rest, char, count)

  defp marks?(<<>>, _char, count), do: count >= 3
  defp marks?(_rest, _char, _count), do: false

  # Block quotes

  defp quote?(line), do: String.starts_with?(strip_spaces(line, 3), ">")

  defp unquote_line(line) do
    ">" <> rest = strip_spaces(line, 3)
    strip_spaces(rest, 1)
  end

  # Tables

  # The column count when `lines` start a table, else nil.
  defp table_columns([header, delimiter | _]) do
    with true <- String.contains?(header, "|") and String.contains?(delimiter, "|"),
         marks = cells(delimiter),
         columns = length(marks),
         true <- columns <= @max_columns,
         true <- Enum.all?(marks, &(&1 =~ ~r/\A:?-+:?\z/)),
         true <- length(cells(header)) == columns do
      columns
    else
      _ -> nil
    end
  end

  defp table_columns(_lines), do: nil

  # NUL bytes are removed from the input, so one can stand for an escaped pipe.
  defp cells(line) do
    line
    |> String.trim()
    |> String.replace("\\|", <<0>>)
    |> String.replace_prefix("|", "")
    |> String.replace_suffix("|", "")
    |> String.split("|")
    |> Enum.map(&(&1 |> String.replace(<<0>>, "|") |> String.trim()))
  end

  # Rows over the cell budget are shown as their source text.
  defp table([header, delimiter | lines], columns, cells) do
    {body, rest} = Enum.split_while(lines, &(String.contains?(&1, "|") and not blank?(&1)))

    case div(:counters.get(cells, 1), columns) do
      0 ->
        {preformatted([header, delimiter | body]), rest}

      rows ->
        {shown, over} = Enum.split(body, rows - 1)
        :counters.sub(cells, 1, (length(shown) + 1) * columns)

        html = [
          ~s(<div class="cc-table"><table><thead>),
          row(cells(header), "th", columns),
          "</thead><tbody>",
          Enum.map(shown, &row(cells(&1), "td", columns)),
          "</tbody></table></div>",
          if(over == [], do: [], else: preformatted(over))
        ]

        {html, rest}
    end
  end

  defp preformatted(lines),
    do: [~s(<pre class="cc-pre">), escape(Enum.join(lines, "\n")), "</pre>"]

  defp row(cells, tag, columns) do
    padded = Stream.concat(cells, Stream.repeatedly(fn -> "" end))
    cells = Enum.map(Enum.take(padded, columns), &["<", tag, ">", inline(&1), "</", tag, ">"])
    ["<tr>", cells, "</tr>"]
  end

  # Lists

  defp marker(line) do
    line = expand_tabs(line)

    case Regex.run(~r/\A( *)([-*+]|[0-9]{1,9}[.)])(?:[ \t]+|\z)(.*)\z/, line) do
      [_, indent, mark, content] ->
        {type, number} =
          case Integer.parse(mark) do
            {number, _} -> {:ol, number}
            :error -> {:ul, nil}
          end

        %{
          type: type,
          number: number,
          indent: byte_size(indent),
          width: byte_size(line) - byte_size(content),
          content: content
        }

      nil ->
        nil
    end
  end

  defp expand_tabs(line) do
    rest = String.trim_leading(line, " ")

    case rest do
      "\t" <> _ ->
        text = String.trim_leading(rest, "\t")
        spaces = byte_size(line) - byte_size(rest) + 4 * (byte_size(rest) - byte_size(text))
        String.duplicate(" ", spaces) <> text

      _ ->
        line
    end
  end

  defp list(first, lines, depth, cells) do
    {items, rest} = items(first, lines, [first.content], [])
    tag = Atom.to_string(first.type)

    start =
      if first.type == :ol and first.number != 1,
        do: [~s( start="), Integer.to_string(first.number), ~s(")],
        else: []

    body = Enum.map(items, &["<li>", item(&1, depth + 1, cells), "</li>"])
    {["<", tag, start, ">", body, "</", tag, ">"], rest}
  end

  # The first paragraph of an item is not wrapped in <p>.
  defp item(lines, depth, cells) do
    case parse_blocks(lines, depth, cells) do
      [{:paragraph, text} | rest] -> [inline(text) | Enum.map(rest, &render_block/1)]
      blocks -> Enum.map(blocks, &render_block/1)
    end
  end

  # `current` and `done` are reversed. A line indented two or more past the
  # list's marker belongs to the current item.
  defp items(list, [line | rest] = lines, current, done) do
    cond do
      blank?(line) ->
        {blanks, after_blanks} = Enum.split_while(lines, &blank?/1)

        if continues?(list, after_blanks),
          do: items(list, after_blanks, Enum.reverse(blanks, current), done),
          else: close_items(after_blanks, current, done)

      indented?(list, line) ->
        dedented = strip_spaces(expand_tabs(line), list.width)
        items(list, rest, [dedented | current], done)

      sibling = sibling(list, line) ->
        items(list, rest, [sibling.content], [Enum.reverse(current) | done])

      marker(line) == nil and not blank?(hd(current)) and
          not interrupts?(lines, 0) ->
        items(list, rest, [line | current], done)

      true ->
        close_items(lines, current, done)
    end
  end

  defp items(_list, [], current, done), do: close_items([], current, done)

  defp close_items(rest, current, done),
    do: {Enum.reverse(done, [Enum.reverse(current)]), rest}

  defp continues?(_list, []), do: false

  defp continues?(list, [line | _]),
    do: indented?(list, line) or sibling(list, line) != nil

  defp indented?(list, line) do
    line = expand_tabs(line)
    byte_size(line) - byte_size(String.trim_leading(line, " ")) >= list.indent + 2
  end

  defp sibling(%{type: type}, line) do
    case marker(line) do
      %{type: ^type} = marker -> if not rule?(line), do: marker
      _ -> nil
    end
  end

  # -- Inline ----------------------------------------------------------------

  # One left-to-right scan. `stack` holds the open delimiters with the content
  # collected since each; the bottom frame is :root. Content is iodata that may
  # hold {:link, href, label} and {:auto, url} nodes, resolved by `emit/2` so
  # that a link never nests inside another.
  defp inline(""), do: []

  defp inline(text) do
    state = %{
      text: text,
      stack: [{:root, []}],
      open: %{},
      depth: 0,
      ticks: ticks(text),
      # Bytes that may still be spent on destinations that turn out broken.
      misses: 4 * byte_size(text) + @max_url_bytes
    }

    state |> scan(0) |> unwind() |> emit(false)
  end

  # Iodata may be an improper list (escaped text is), so its tail is walked too.
  defp emit([head | tail], linked?), do: [emit(head, linked?) | emit(tail, linked?)]
  defp emit({:link, _href, label}, true), do: emit(label, true)
  defp emit({:link, href, label}, false), do: anchor(href, emit(label, true))
  defp emit({:auto, url}, true), do: escape(url)
  defp emit({:auto, url}, false), do: anchor(url, escape(url))
  defp emit(other, _linked?), do: other

  defp anchor(href, label) do
    [
      ~s(<a href="),
      escape(href),
      ~s(" target="_blank" rel="noopener noreferrer nofollow">),
      label,
      "</a>"
    ]
  end

  defp scan(%{text: text} = state, pos) do
    size = byte_size(text)

    case next_special(slice(text, pos, size), pos) do
      :nomatch ->
        literal(state, slice(text, pos, size))

      {at, length} ->
        state = literal(state, slice(text, pos, at))
        {state, next} = special(binary_part(text, at, length), state, at)
        scan(state, next)
    end
  end

  # Byte scans, not `:binary.match/3` with a list: that compiles an off-heap
  # pattern on every call, and the collections it forces made long inputs
  # quadratic.
  defp next_special(<<char, _::binary>>, at) when char in ~c"\\`*_~[]\n", do: {at, 1}
  defp next_special("http://" <> _, at), do: {at, 7}
  defp next_special("https://" <> _, at), do: {at, 8}
  defp next_special(<<_, rest::binary>>, at), do: next_special(rest, at + 1)
  defp next_special(<<>>, _at), do: :nomatch

  # Where the URL starting here ends.
  defp url_stop(<<char, _::binary>>, at) when char in ~c" \t\n<>\"`[]", do: at
  defp url_stop(<<_, rest::binary>>, at), do: url_stop(rest, at + 1)
  defp url_stop(<<>>, at), do: at

  defp slice(text, from, to), do: binary_part(text, from, to - from)

  defp byte(text, pos) when pos >= 0 and pos < byte_size(text), do: :binary.at(text, pos)
  defp byte(_text, _pos), do: nil

  defp add(%{stack: [{kind, acc} | below]} = state, node),
    do: %{state | stack: [{kind, [acc, node]} | below]}

  defp literal(state, ""), do: state
  defp literal(state, text), do: add(state, escape(text))

  defp special("\n", state, at), do: {add(state, "<br>\n"), at + 1}

  defp special("\\", state, at) do
    next = byte(state.text, at + 1)

    if punctuation?(next),
      do: {literal(state, <<next>>), at + 2},
      else: {literal(state, "\\"), at + 1}
  end

  defp special("`", state, at) do
    length = run_length(state.text, at, ?`)
    from = at + length
    closers = state.ticks |> Map.get(length, []) |> Enum.drop_while(&(&1 < from))
    state = %{state | ticks: Map.put(state.ticks, length, closers)}

    case closers do
      [close | _] ->
        code = code_span(slice(state.text, from, close))
        {add(state, ["<code>", escape(code), "</code>"]), close + length}

      [] ->
        {literal(state, slice(state.text, at, from)), from}
    end
  end

  defp special(char, state, at) when char in ["*", "_", "~"] do
    <<mark>> = char
    length = run_length(state.text, at, mark)
    next = at + length
    before = byte(state.text, at - 1)
    following = byte(state.text, next)
    intraword? = mark == ?_

    open? = not space?(following) and not (intraword? and word?(before))
    close? = not space?(before) and not (intraword? and word?(following))

    state =
      case delimiters(char, length, state) do
        [] -> literal(state, slice(state.text, at, next))
        delimiters -> Enum.reduce(delimiters, state, &delimiter(&2, &1, open?, close?))
      end

    {state, next}
  end

  defp special("[", %{depth: depth} = state, at) when depth < @max_inline_depth,
    do: {push(state, "["), at + 1}

  defp special("[", state, at), do: {literal(state, "["), at + 1}

  defp special("]", %{misses: misses} = state, at) do
    with true <- misses > 0 and Map.get(state.open, "[", 0) > 0,
         ?( <- byte(state.text, at + 1),
         {:ok, url, next} <- destination(state.text, at + 2) do
      {close_link(state, url), next}
    else
      {:error, scanned} -> {literal(%{state | misses: misses - scanned}, "]"), at + 1}
      _ -> {literal(state, "]"), at + 1}
    end
  end

  defp special(scheme, state, at) do
    with false <- word?(byte(state.text, at - 1)),
         url = autolink(state.text, at),
         true <- byte_size(url) > byte_size(scheme) do
      {add(state, {:auto, url}), at + byte_size(url)}
    else
      _ -> {literal(state, scheme), at + byte_size(scheme)}
    end
  end

  defp punctuation?(char),
    do: char in ?!..?/ or char in ?:..?@ or char in ?[..?` or char in ?{..?~

  defp space?(char), do: char in [nil, ?\s, ?\t, ?\n]

  # Any non-ASCII byte counts as part of a word.
  defp word?(nil), do: false

  defp word?(char),
    do: char in ?a..?z or char in ?A..?Z or char in ?0..?9 or char >= 128

  defp run_length(text, at, char, length \\ 1) do
    if byte(text, at + length) == char,
      do: run_length(text, at, char, length + 1),
      else: length
  end

  # Start positions of the backtick runs, grouped by run length, in order.
  defp ticks(text), do: ticks(text, 0, 0, %{})

  defp ticks(<<?`, rest::binary>>, at, run, map), do: ticks(rest, at + 1, run + 1, map)

  defp ticks(<<_, rest::binary>>, at, run, map),
    do: ticks(rest, at + 1, 0, add_run(map, at, run))

  defp ticks(<<>>, at, run, map),
    do: map |> add_run(at, run) |> Map.new(fn {run, starts} -> {run, Enum.reverse(starts)} end)

  defp add_run(map, _end, 0), do: map
  defp add_run(map, stop, run), do: Map.update(map, run, [stop - run], &[stop - run | &1])

  defp code_span(code) do
    code = String.replace(code, "\n", " ")
    size = byte_size(code)

    if size > 2 and :binary.first(code) == ?\s and :binary.last(code) == ?\s and
         String.trim(code) != "",
       do: binary_part(code, 1, size - 2),
       else: code
  end

  # Emphasis

  defp delimiters("~", 2, _state), do: ["~~"]
  defp delimiters("~", _length, _state), do: []
  defp delimiters(char, 1, _state), do: [char]
  defp delimiters(char, 2, _state), do: [char <> char]

  # "***" closes the innermost delimiter first.
  defp delimiters(char, 3, %{stack: [{char, _} | _]}), do: [char, char <> char]
  defp delimiters(char, 3, _state), do: [char <> char, char]
  defp delimiters(_char, _length, _state), do: []

  defp delimiter(state, mark, open?, close?) do
    cond do
      close? and Map.get(state.open, mark, 0) > 0 -> close_emphasis(state, mark)
      open? and state.depth < @max_inline_depth -> push(state, mark)
      true -> literal(state, mark)
    end
  end

  defp push(state, kind) do
    %{
      state
      | stack: [{kind, []} | state.stack],
        open: Map.update(state.open, kind, 1, &(&1 + 1)),
        depth: state.depth + 1
    }
  end

  defp pop(%{stack: [{kind, acc} | below]} = state) do
    state = %{
      state
      | stack: below,
        open: Map.update!(state.open, kind, &(&1 - 1)),
        depth: state.depth - 1
    }

    {kind, acc, state}
  end

  # Turns delimiters opened after `kind` back into text.
  defp abandon_until(%{stack: [{kind, _} | _]} = state, kind), do: state

  defp abandon_until(state, kind) do
    {mark, acc, state} = pop(state)
    state |> add([mark, acc]) |> abandon_until(kind)
  end

  defp close_emphasis(state, mark) do
    {^mark, acc, state} = state |> abandon_until(mark) |> pop()

    case acc do
      [] ->
        literal(state, mark <> mark)

      _ ->
        tag = tag(mark)
        add(state, ["<", tag, ">", acc, "</", tag, ">"])
    end
  end

  defp tag("~~"), do: "del"
  defp tag(mark) when mark in ["**", "__"], do: "strong"
  defp tag(mark) when mark in ["*", "_"], do: "em"

  defp unwind(state) do
    case abandon_until(state, :root) do
      %{stack: [{:root, acc}]} -> acc
    end
  end

  # Links

  defp close_link(state, url) do
    {"[", label, state} = state |> abandon_until("[") |> pop()

    cond do
      not allowed_url?(url) -> add(state, ["[", label, escape("](" <> url <> ")")])
      label == [] -> add(state, {:auto, url})
      true -> add(state, {:link, url, label})
    end
  end

  # The URL from `from` to its closing parenthesis. It holds no whitespace or
  # control characters and at most @max_url_bytes bytes. An error carries the
  # number of bytes scanned.
  defp destination(text, from) do
    window = binary_part(text, from, min(byte_size(text) - from, @max_url_bytes + 1))

    case url_length(window, 0, 0) do
      {:ok, length} -> {:ok, binary_part(text, from, length), from + length + 1}
      error -> error
    end
  end

  defp url_length(<<?), _::binary>>, length, 0), do: {:ok, length}

  defp url_length(<<char, _::binary>>, length, _parens) when char <= 32 or char == 127,
    do: {:error, length}

  defp url_length(_window, length, _parens) when length >= @max_url_bytes, do: {:error, length}
  defp url_length(<<?(, rest::binary>>, length, open), do: url_length(rest, length + 1, open + 1)
  defp url_length(<<?), rest::binary>>, length, open), do: url_length(rest, length + 1, open - 1)
  defp url_length(<<_, rest::binary>>, length, open), do: url_length(rest, length + 1, open)
  defp url_length(<<>>, length, _parens), do: {:error, length}

  defp allowed_url?(url) do
    scheme = url |> binary_part(0, min(byte_size(url), 8)) |> String.downcase(:ascii)
    String.starts_with?(scheme, ["http://", "https://", "mailto:"])
  end

  defp autolink(text, at) do
    stop = url_stop(slice(text, at, byte_size(text)), at)
    url = slice(text, at, stop)
    excess = length(:binary.matches(url, ")")) - length(:binary.matches(url, "("))
    binary_part(url, 0, trimmed_length(url, byte_size(url), excess))
  end

  # Drops trailing punctuation and unbalanced closing parentheses.
  defp trimmed_length(url, length, excess) do
    case byte(url, length - 1) do
      char when char in ~c".,;:!?'*_~" -> trimmed_length(url, length - 1, excess)
      ?) when excess > 0 -> trimmed_length(url, length - 1, excess - 1)
      _ -> length
    end
  end
end
