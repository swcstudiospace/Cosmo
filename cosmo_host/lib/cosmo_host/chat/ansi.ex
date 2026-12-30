defmodule CosmoHost.Chat.Ansi do
  @moduledoc """
  Renders terminal text with ANSI SGR sequences as safe HTML spans.

  Plain text is HTML-escaped. SGR `ESC [ ... m` sequences become spans with
  `ansi-*` classes or inline colours from the xterm 256 palette. Other escape
  sequences (CSI other than `m`, OSC and single-character escapes) are removed.
  Each line keeps only its final carriage-return segment, matching the terminal
  state after a progress line rewrites itself. Input is capped at 64 KiB.
  """

  @max_bytes 65_536

  @doc "Converts terminal text with SGR escape sequences to safe HTML."
  @spec to_html(String.t() | nil, keyword()) :: Phoenix.HTML.safe()
  def to_html(text, opts \\ [])

  def to_html(nil, _opts), do: {:safe, []}

  def to_html(text, _opts) when is_binary(text) do
    text =
      text
      |> String.replace_invalid()
      |> truncate(@max_bytes)

    html =
      text
      |> String.split("\n")
      |> Enum.map(&render_line/1)
      |> Enum.intersperse("\n")

    {:safe, html}
  end

  def to_html(_other, _opts), do: {:safe, []}

  defp truncate(text, max) do
    if byte_size(text) > max do
      <<prefix::binary-size(^max), _::binary>> = text
      valid_prefix(prefix) <> "\n…"
    else
      text
    end
  end

  # Keep only the complete UTF-8 characters of a prefix cut at a byte boundary.
  defp valid_prefix(bin) do
    case :unicode.characters_to_binary(bin) do
      valid when is_binary(valid) -> valid
      {_error, valid, _rest} when is_binary(valid) -> valid
      _ -> ""
    end
  end

  defp render_line(line) do
    line = line |> String.split("\r") |> List.last()
    line |> scan(default_style(), []) |> Enum.reverse()
  end

  defp default_style do
    %{
      bold: false,
      dim: false,
      italic: false,
      underline: false,
      inverse: false,
      strike: false,
      fg: nil,
      bg: nil
    }
  end

  # -- Scanning ---------------------------------------------------------------

  defp scan(<<>>, _style, acc), do: acc

  defp scan(<<0x1B, rest::binary>>, style, acc) do
    case parse_escape(rest) do
      {:sgr, params, remaining} -> scan(remaining, apply_sgr(style, params), acc)
      {:other, remaining} -> scan(remaining, style, acc)
    end
  end

  defp scan(bin, style, acc) do
    case :binary.match(bin, <<0x1B>>) do
      :nomatch ->
        add_text(acc, bin, style)

      {pos, 1} ->
        <<text::binary-size(^pos), rest::binary>> = bin
        acc = add_text(acc, text, style)
        scan(rest, style, acc)
    end
  end

  defp add_text(acc, <<>>, _style), do: acc

  defp add_text(acc, text, style) do
    classes = classes(style)
    styles = styles(style)

    chunk =
      if classes == [] and styles == [] do
        escape(text)
      else
        [open_span(classes, styles), escape(text), "</span>"]
      end

    [chunk | acc]
  end

  defp open_span(classes, styles) do
    class_attr = if classes == [], do: [], else: [" class=\"", Enum.join(classes, " "), "\""]
    style_attr = if styles == [], do: [], else: [" style=\"", Enum.join(styles, ";"), "\""]
    ["<span", class_attr, style_attr, ">"]
  end

  defp classes(style) do
    []
    |> add_class(style.bold, "ansi-bold")
    |> add_class(style.dim, "ansi-dim")
    |> add_class(style.italic, "ansi-italic")
    |> add_class(style.underline, "ansi-underline")
    |> add_class(style.inverse, "ansi-inverse")
    |> add_class(style.strike, "ansi-strike")
    |> fg_class(style.fg)
    |> bg_class(style.bg)
    |> Enum.reverse()
  end

  defp add_class(list, true, name), do: [name | list]
  defp add_class(list, false, _name), do: list

  defp fg_class(list, {:class, n}), do: ["ansi-fg-#{n}" | list]
  defp fg_class(list, _fg), do: list

  defp bg_class(list, {:class, n}), do: ["ansi-bg-#{n}" | list]
  defp bg_class(list, _bg), do: list

  defp styles(style) do
    fg = color_style(style.fg, "color")
    bg = color_style(style.bg, "background-color")
    [fg, bg] |> Enum.reject(&(&1 == [])) |> List.flatten()
  end

  defp color_style({:rgb, r, g, b}, prop) do
    ["#{prop}:#" <> hex(r) <> hex(g) <> hex(b)]
  end

  defp color_style(_other, _prop), do: []

  defp hex(value) do
    value
    |> Integer.to_string(16)
    |> String.pad_leading(2, "0")
    |> String.downcase()
  end

  # -- Escape sequences -------------------------------------------------------

  defp parse_escape(<<?[, rest::binary>>), do: csi(rest, [])
  defp parse_escape(<<?], rest::binary>>), do: osc(rest)

  # Charset designation and other two-byte escapes.
  defp parse_escape(<<char, _byte, rest::binary>>) when char in ~c"()*+", do: {:other, rest}
  defp parse_escape(<<?\\, rest::binary>>), do: {:other, rest}
  defp parse_escape(<<_, rest::binary>>), do: {:other, rest}
  defp parse_escape(<<>>), do: {:other, <<>>}

  defp csi(<<byte, rest::binary>>, acc) when byte >= 0x40 and byte <= 0x7E do
    params = acc |> Enum.reverse() |> IO.iodata_to_binary()

    if byte == ?m,
      do: {:sgr, parse_params(params), rest},
      else: {:other, rest}
  end

  defp csi(<<byte, rest::binary>>, acc), do: csi(rest, [byte | acc])
  defp csi(<<>>, _acc), do: {:other, <<>>}

  defp osc(<<0x07, rest::binary>>), do: {:other, rest}
  defp osc(<<0x1B, ?\\, rest::binary>>), do: {:other, rest}
  defp osc(<<_, rest::binary>>), do: osc(rest)
  defp osc(<<>>), do: {:other, <<>>}

  defp parse_params(""), do: [0]

  defp parse_params(params) do
    params
    |> String.split(";")
    |> Enum.map(fn
      "" ->
        0

      part ->
        case Integer.parse(part) do
          {n, ""} -> n
          _ -> nil
        end
    end)
  end

  # -- SGR --------------------------------------------------------------------

  defp apply_sgr(style, []), do: style
  defp apply_sgr(style, [nil | rest]), do: apply_sgr(style, rest)

  defp apply_sgr(_style, [0 | rest]), do: apply_sgr(default_style(), rest)

  defp apply_sgr(style, [1 | rest]), do: apply_sgr(%{style | bold: true}, rest)
  defp apply_sgr(style, [2 | rest]), do: apply_sgr(%{style | dim: true}, rest)
  defp apply_sgr(style, [3 | rest]), do: apply_sgr(%{style | italic: true}, rest)
  defp apply_sgr(style, [4 | rest]), do: apply_sgr(%{style | underline: true}, rest)
  defp apply_sgr(style, [7 | rest]), do: apply_sgr(%{style | inverse: true}, rest)
  defp apply_sgr(style, [9 | rest]), do: apply_sgr(%{style | strike: true}, rest)

  defp apply_sgr(style, [22 | rest]), do: apply_sgr(%{style | bold: false, dim: false}, rest)
  defp apply_sgr(style, [23 | rest]), do: apply_sgr(%{style | italic: false}, rest)
  defp apply_sgr(style, [24 | rest]), do: apply_sgr(%{style | underline: false}, rest)
  defp apply_sgr(style, [27 | rest]), do: apply_sgr(%{style | inverse: false}, rest)
  defp apply_sgr(style, [29 | rest]), do: apply_sgr(%{style | strike: false}, rest)

  defp apply_sgr(style, [n | rest]) when n >= 30 and n <= 37,
    do: apply_sgr(%{style | fg: {:class, n - 30}}, rest)

  defp apply_sgr(style, [n | rest]) when n >= 90 and n <= 97,
    do: apply_sgr(%{style | fg: {:class, n - 90 + 8}}, rest)

  defp apply_sgr(style, [39 | rest]), do: apply_sgr(%{style | fg: nil}, rest)

  defp apply_sgr(style, [n | rest]) when n >= 40 and n <= 47,
    do: apply_sgr(%{style | bg: {:class, n - 40}}, rest)

  defp apply_sgr(style, [n | rest]) when n >= 100 and n <= 107,
    do: apply_sgr(%{style | bg: {:class, n - 100 + 8}}, rest)

  defp apply_sgr(style, [49 | rest]), do: apply_sgr(%{style | bg: nil}, rest)

  defp apply_sgr(style, [38, 5, n | rest]) do
    fg = if is_integer(n) and n >= 0 and n <= 255, do: color(n), else: style.fg
    apply_sgr(%{style | fg: fg}, rest)
  end

  defp apply_sgr(style, [48, 5, n | rest]) do
    bg = if is_integer(n) and n >= 0 and n <= 255, do: color(n), else: style.bg
    apply_sgr(%{style | bg: bg}, rest)
  end

  defp apply_sgr(style, [38, 2, r, g, b | rest]) do
    fg = if valid_rgb?(r, g, b), do: {:rgb, r, g, b}, else: style.fg
    apply_sgr(%{style | fg: fg}, rest)
  end

  defp apply_sgr(style, [48, 2, r, g, b | rest]) do
    bg = if valid_rgb?(r, g, b), do: {:rgb, r, g, b}, else: style.bg
    apply_sgr(%{style | bg: bg}, rest)
  end

  # Malformed extended colour: consume what is present and ignore it.
  defp apply_sgr(style, [38, 2 | rest]), do: apply_sgr(style, drop(rest, 3))
  defp apply_sgr(style, [48, 2 | rest]), do: apply_sgr(style, drop(rest, 3))
  defp apply_sgr(style, [38, 5 | rest]), do: apply_sgr(style, drop(rest, 1))
  defp apply_sgr(style, [48, 5 | rest]), do: apply_sgr(style, drop(rest, 1))
  defp apply_sgr(style, [_unknown | rest]), do: apply_sgr(style, rest)

  defp valid_rgb?(r, g, b) do
    is_integer(r) and is_integer(g) and is_integer(b) and
      r >= 0 and r <= 255 and g >= 0 and g <= 255 and b >= 0 and b <= 255
  end

  defp drop(rest, 0), do: rest
  defp drop([], _count), do: []
  defp drop([_ | rest], count), do: drop(rest, count - 1)

  defp color(n) when n >= 0 and n <= 15, do: {:class, n}

  defp color(n) when n >= 16 and n <= 231 do
    n = n - 16
    r = div(n, 36)
    g = div(rem(n, 36), 6)
    b = rem(n, 6)
    {:rgb, cube(r), cube(g), cube(b)}
  end

  defp color(n) when n >= 232 and n <= 255 do
    value = 8 + (n - 232) * 10
    {:rgb, value, value, value}
  end

  defp cube(0), do: 0
  defp cube(1), do: 95
  defp cube(2), do: 135
  defp cube(3), do: 175
  defp cube(4), do: 215
  defp cube(5), do: 255

  defp escape(text) do
    {:safe, escaped} = Phoenix.HTML.html_escape(text)
    escaped
  end
end
