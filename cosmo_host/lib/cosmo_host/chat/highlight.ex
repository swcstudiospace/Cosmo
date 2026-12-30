defmodule CosmoHost.Chat.Highlight do
  @moduledoc """
  Small, bounded syntax highlighter for chat code blocks and diffs.

  The output is built only from fixed `<span class="hl-*">` tags and escaped
  input. Unknown languages are rendered as plain escaped text. Lexing consumes
  at most one character per step, and input is capped at 100 KiB.
  """

  @max_bytes 100_000

  # -- Language tables --------------------------------------------------------

  @aliases %{
    "elixir" => :elixir,
    "ex" => :elixir,
    "exs" => :elixir,
    "eex" => :elixir,
    "heex" => :elixir,
    "leex" => :elixir,
    "javascript" => :javascript,
    "js" => :javascript,
    "jsx" => :javascript,
    "ts" => :javascript,
    "tsx" => :javascript,
    "mjs" => :javascript,
    "cjs" => :javascript,
    "json" => :json,
    "bash" => :bash,
    "sh" => :bash,
    "shell" => :bash,
    "zsh" => :bash,
    "console" => :bash,
    "rust" => :rust,
    "rs" => :rust,
    "html" => :html,
    "xml" => :html,
    "svg" => :html,
    "css" => :css,
    "scss" => :css,
    "diff" => :diff,
    "patch" => :diff,
    "yaml" => :yaml,
    "yml" => :yaml,
    "python" => :python,
    "py" => :python,
    "sql" => :sql,
    "markdown" => :markdown,
    "md" => :markdown
  }

  @path_languages %{
    ".ex" => "elixir",
    ".exs" => "elixir",
    ".heex" => "elixir",
    ".eex" => "elixir",
    ".js" => "javascript",
    ".jsx" => "javascript",
    ".ts" => "javascript",
    ".tsx" => "javascript",
    ".mjs" => "javascript",
    ".cjs" => "javascript",
    ".json" => "json",
    ".sh" => "bash",
    ".bash" => "bash",
    ".rs" => "rust",
    ".html" => "html",
    ".xml" => "html",
    ".svg" => "html",
    ".css" => "css",
    ".scss" => "css",
    ".diff" => "diff",
    ".patch" => "diff",
    ".yml" => "yaml",
    ".yaml" => "yaml",
    ".py" => "python",
    ".sql" => "sql",
    ".md" => "markdown"
  }

  @elixir_keywords MapSet.new(~w(defmodule defp defmacro defmacrop defguard defguardp defdelegate
                        defprotocol defimpl defstruct defexception defoverridable def do
                        end fn when then else rescue after catch case cond if unless try
                        receive send raise reraise with for in and or not true false nil
                        alias import require use quote unquote unquote_splicing super
                        __MODULE__ __DIR__ __ENV__ __CALLER__ __STACKTRACE__))
  @elixir_defs MapSet.new(
                 ~w(def defp defmacro defmacrop defguard defguardp defdelegate defstruct defexception)
               )
  @elixir_classes MapSet.new(~w(defmodule defprotocol defimpl))
  @elixir_types MapSet.new(
                  ~w(integer float boolean atom string list map tuple pid port reference function binary bitstring)
                )

  @js_keywords MapSet.new(
                 ~w(break case catch class const continue debugger default delete do else export
                    extends finally for function if import in instanceof let new return super
                    switch this throw try typeof var void while with yield async await of static
                    get set from as true false null undefined)
               )
  @js_types MapSet.new(
              ~w(String Number Boolean Array Object Promise Map Set Date RegExp Error JSON Math
                 Symbol BigInt)
            )
  @js_defs MapSet.new(~w(function))
  @js_classes MapSet.new(~w(class))

  @rust_keywords MapSet.new(
                   ~w(as break const continue crate dyn else enum extern false fn for if impl in
                      let loop match mod move mut pub ref return self Self static struct super
                      trait true type unsafe use where while async await)
                 )
  @rust_types MapSet.new(
                ~w(i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str
                   String Vec Option Result Box)
              )
  @rust_defs MapSet.new(~w(fn))
  @rust_classes MapSet.new(~w(struct enum trait type impl mod))

  @python_keywords MapSet.new(
                     ~w(False None True and as assert async await break class continue def del elif
                       else except finally for from global if import in is lambda nonlocal not or
                       pass raise return try while with yield match case)
                   )
  @python_types MapSet.new(
                  ~w(int float str bool list dict set tuple bytes bytearray complex frozenset
                     object type range len print open)
                )
  @python_defs MapSet.new(~w(def))
  @python_classes MapSet.new(~w(class))

  @sql_keywords MapSet.new(
                  ~w(select from where insert into values update set delete create table alter drop
                    index view join inner left right outer full on as and or not null is in like
                    between order by group having limit offset union all distinct case when then
                    else end primary key foreign references default unique check constraint exists
                    count sum avg min max)
                )
  @sql_types MapSet.new(
               ~w(int integer text varchar char timestamp date boolean numeric decimal bigint
                  smallint)
             )

  @bash_keywords MapSet.new(
                   ~w(if then else elif fi for while until do done case esac function in select
                     time coproc)
                 )
  @bash_types MapSet.new(
                ~w(echo cd export local readonly declare unset set source alias return exit test)
              )

  @json_keywords MapSet.new(~w(true false null))
  @yaml_keywords MapSet.new(~w(true false null yes no on off))
  @css_keywords MapSet.new(
                  ~w(@media @import @keyframes @supports @font-face @charset color background
                     margin padding border display position font-size width height flex grid
                     align-items justify-content gap)
                )

  @base_config %{
    keywords: MapSet.new(),
    types: MapSet.new(),
    defs: MapSet.new(),
    classes: MapSet.new(),
    line_comments: [],
    block_comments: [],
    strings: [],
    atom: false,
    capitalize_types: false,
    ident_bang: false,
    ident_dollar: false,
    function_call: true,
    case_insensitive: false,
    numbers: true,
    rust_char: false,
    at_keyword: false
  }

  @configs %{
    elixir:
      Map.merge(@base_config, %{
        keywords: @elixir_keywords,
        types: @elixir_types,
        defs: @elixir_defs,
        classes: @elixir_classes,
        line_comments: ["#"],
        strings: ["\"\"\"", "'''", "\"", "'"],
        atom: true,
        capitalize_types: true,
        ident_bang: true
      }),
    javascript:
      Map.merge(@base_config, %{
        keywords: @js_keywords,
        types: @js_types,
        defs: @js_defs,
        classes: @js_classes,
        line_comments: ["//"],
        block_comments: [{"/*", "*/"}],
        strings: ["`", "\"", "'"],
        ident_dollar: true
      }),
    json:
      Map.merge(@base_config, %{
        keywords: @json_keywords,
        strings: ["\""],
        function_call: false
      }),
    rust:
      Map.merge(@base_config, %{
        keywords: @rust_keywords,
        types: @rust_types,
        defs: @rust_defs,
        classes: @rust_classes,
        line_comments: ["//"],
        block_comments: [{"/*", "*/"}],
        strings: ["\""],
        rust_char: true
      }),
    python:
      Map.merge(@base_config, %{
        keywords: @python_keywords,
        types: @python_types,
        defs: @python_defs,
        classes: @python_classes,
        line_comments: ["#"],
        strings: ["\"\"\"", "'''", "\"", "'"]
      }),
    bash:
      Map.merge(@base_config, %{
        keywords: @bash_keywords,
        types: @bash_types,
        line_comments: ["#"],
        strings: ["\"", "'"]
      }),
    yaml:
      Map.merge(@base_config, %{
        keywords: @yaml_keywords,
        line_comments: ["#"],
        strings: ["\"", "'"]
      }),
    sql:
      Map.merge(@base_config, %{
        keywords: @sql_keywords,
        types: @sql_types,
        line_comments: ["--"],
        block_comments: [{"/*", "*/"}],
        strings: ["'", "\""],
        case_insensitive: true
      }),
    css:
      Map.merge(@base_config, %{
        keywords: @css_keywords,
        line_comments: ["//"],
        block_comments: [{"/*", "*/"}],
        strings: ["\"", "'"],
        at_keyword: true
      })
  }

  @doc "Highlights `text` as `language`, returning safe HTML."
  @spec code(String.t() | nil, String.t() | atom() | nil) :: Phoenix.HTML.safe()
  def code(text, language) do
    text = normalize_text(text)

    case language_kind(language) do
      nil ->
        {:safe, escape(text)}

      :html ->
        {:safe, lex_html(text)}

      :diff ->
        {:safe, lex_diff(text)}

      :markdown ->
        {:safe, lex_markdown(text)}

      kind ->
        {:safe, lex(text, Map.fetch!(@configs, kind), %{pending: nil}, []) |> Enum.reverse()}
    end
  end

  @doc "Maps a file path's extension to a highlight language, or `nil`."
  @spec language_for_path(String.t() | nil) :: String.t() | nil
  def language_for_path(path) when is_binary(path) do
    path
    |> Path.extname()
    |> String.downcase()
    |> then(&Map.get(@path_languages, &1))
  end

  def language_for_path(_path), do: nil

  defp language_kind(language) when is_binary(language) do
    language
    |> String.trim()
    |> String.downcase()
    |> then(&Map.get(@aliases, &1))
  end

  defp language_kind(language) when is_atom(language) and not is_nil(language) do
    language_kind(Atom.to_string(language))
  end

  defp language_kind(_language), do: nil

  # -- Input handling ---------------------------------------------------------

  defp normalize_text(text) do
    text =
      text
      |> text_of()
      |> String.replace_invalid()

    if byte_size(text) > @max_bytes do
      <<prefix::binary-size(@max_bytes), _::binary>> = text
      valid_prefix(prefix) <> "…"
    else
      text
    end
  end

  defp text_of(text) when is_binary(text), do: text
  defp text_of(nil), do: ""
  defp text_of(text) when is_atom(text) or is_integer(text) or is_float(text), do: to_string(text)
  defp text_of(_other), do: ""

  defp valid_prefix(bin) do
    case :unicode.characters_to_binary(bin) do
      valid when is_binary(valid) -> valid
      {_error, valid, _rest} when is_binary(valid) -> valid
      _ -> ""
    end
  end

  defp escape(text) do
    {:safe, escaped} = Phoenix.HTML.html_escape(text)
    escaped
  end

  defp token_chunk(nil, text), do: escape(text)

  defp token_chunk(class, text) do
    [~s(<span class="), class, ~s(">), escape(text), "</span>"]
  end

  # -- Generic lexer ----------------------------------------------------------

  defp lex(<<>>, _cfg, _state, acc), do: acc

  defp lex(bin, cfg, state, acc) do
    byte = :binary.at(bin, 0)

    cond do
      whitespace?(byte) ->
        {token, rest} = take_run(bin, &whitespace?/1)
        lex(rest, cfg, state, [escape(token) | acc])

      prefix = find_prefix(bin, cfg.line_comments) ->
        _ = prefix
        {token, rest} = take_line_comment(bin)
        lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-com", token) | acc])

      block = find_block(bin, cfg.block_comments) ->
        {open, close} = block
        {token, rest} = take_block_comment(bin, open, close)
        lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-com", token) | acc])

      delim = find_string(bin, cfg.strings) ->
        {token, rest} = take_string(bin, delim)
        lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-str", token) | acc])

      cfg.numbers and digit?(byte) ->
        {token, rest} = take_number(bin)
        lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-num", token) | acc])

      cfg.atom and byte == ?: and String.starts_with?(bin, "::") ->
        <<"::", rest::binary>> = bin
        lex(rest, cfg, %{state | pending: nil}, [escape("::") | acc])

      cfg.atom and byte == ?: ->
        case atom_token(bin, cfg) do
          {:ok, token, rest} ->
            lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-atom", token) | acc])

          :no ->
            {token, rest} = take_utf8(bin)
            lex(rest, cfg, %{state | pending: nil}, [escape(token) | acc])
        end

      cfg.rust_char and byte == ?' ->
        case rust_char(bin) do
          {:ok, token, rest} ->
            lex(rest, cfg, %{state | pending: nil}, [token_chunk("hl-str", token) | acc])

          :no ->
            {token, rest} = take_utf8(bin)
            lex(rest, cfg, %{state | pending: nil}, [escape(token) | acc])
        end

      cfg.at_keyword and byte == ?@ and byte_size(bin) > 1 and
          ident_start?(:binary.at(bin, 1), cfg) ->
        <<?@, rest::binary>> = bin
        {ident, remaining} = take_ident(rest, cfg)
        lex(remaining, cfg, %{state | pending: nil}, [token_chunk("hl-kw", "@" <> ident) | acc])

      ident_start?(byte, cfg) ->
        {ident, rest} = take_ident(bin, cfg)
        {class, state} = classify(ident, rest, cfg, state)
        lex(rest, cfg, state, [token_chunk(class, ident) | acc])

      true ->
        {token, rest} = take_utf8(bin)
        lex(rest, cfg, %{state | pending: nil}, [escape(token) | acc])
    end
  end

  defp whitespace?(b), do: b == ?\s or b == ?\t or b == ?\n or b == ?\r or b == ?\v or b == ?\f

  defp take_run(bin, fun) do
    size = byte_size(bin)
    pos = run_end(bin, 0, fun, size)
    take_part(bin, pos)
  end

  defp run_end(bin, pos, fun, size) do
    if pos < size and fun.(:binary.at(bin, pos)),
      do: run_end(bin, pos + 1, fun, size),
      else: pos
  end

  defp take_part(bin, pos) do
    <<token::binary-size(^pos), rest::binary>> = bin
    {token, rest}
  end

  defp take_utf8(bin) do
    case bin do
      <<c::utf8, _::binary>> ->
        take_part(bin, utf8_size(c))

      <<byte, rest::binary>> ->
        {<<byte>>, rest}
    end
  end

  defp utf8_size(c) when c < 0x80, do: 1
  defp utf8_size(c) when c < 0x800, do: 2
  defp utf8_size(c) when c < 0x10000, do: 3
  defp utf8_size(_c), do: 4

  defp find_prefix(_bin, []), do: nil

  defp find_prefix(bin, prefixes) do
    Enum.find(prefixes, fn prefix -> String.starts_with?(bin, prefix) end)
  end

  defp find_block(_bin, []), do: nil

  defp find_block(bin, blocks) do
    Enum.find(blocks, fn {open, _close} -> String.starts_with?(bin, open) end)
  end

  defp find_string(_bin, []), do: nil

  defp find_string(bin, strings) do
    Enum.find(strings, fn delim -> String.starts_with?(bin, delim) end)
  end

  defp take_line_comment(bin) do
    case :binary.match(bin, "\n") do
      {pos, 1} -> take_part(bin, pos)
      :nomatch -> {bin, <<>>}
    end
  end

  defp take_block_comment(bin, open, close) do
    open_size = byte_size(open)
    <<_::binary-size(^open_size), after_open::binary>> = bin

    case :binary.match(after_open, close) do
      {pos, close_size} ->
        take_part(bin, open_size + pos + close_size)

      :nomatch ->
        {bin, <<>>}
    end
  end

  defp take_string(bin, delim) do
    delim_size = byte_size(delim)
    size = byte_size(bin)

    case find_unescaped(bin, delim, delim_size, delim_size, size) do
      {:ok, pos} -> take_part(bin, pos + delim_size)
      :none -> {bin, <<>>}
    end
  end

  defp find_unescaped(_bin, _delim, pos, _delim_size, size) when pos >= size, do: :none

  defp find_unescaped(bin, delim, pos, delim_size, size) do
    cond do
      pos + delim_size <= size and :binary.part(bin, pos, delim_size) == delim ->
        {:ok, pos}

      :binary.at(bin, pos) == ?\\ and pos + 1 < size ->
        find_unescaped(bin, delim, pos + 2, delim_size, size)

      true ->
        find_unescaped(bin, delim, pos + 1, delim_size, size)
    end
  end

  defp digit?(b), do: b >= ?0 and b <= ?9
  defp digit_under?(b), do: digit?(b) or b == ?_
  defp hex?(b), do: digit?(b) or (b >= ?a and b <= ?f) or (b >= ?A and b <= ?F)
  defp hex_under?(b), do: hex?(b) or b == ?_
  defp bin_under?(b), do: b == ?0 or b == ?1 or b == ?_
  defp oct_under?(b), do: (b >= ?0 and b <= ?7) or b == ?_

  defp take_number(bin) do
    size = byte_size(bin)

    cond do
      size >= 2 and :binary.at(bin, 0) == ?0 and :binary.at(bin, 1) in [?x, ?X] ->
        take_radix(bin, size, &hex_under?/1)

      size >= 2 and :binary.at(bin, 0) == ?0 and :binary.at(bin, 1) in [?b, ?B] ->
        take_radix(bin, size, &bin_under?/1)

      size >= 2 and :binary.at(bin, 0) == ?0 and :binary.at(bin, 1) in [?o, ?O] ->
        take_radix(bin, size, &oct_under?/1)

      true ->
        take_decimal(bin, size)
    end
  end

  defp take_radix(bin, size, predicate) do
    pos = run_end(bin, 2, predicate, size)
    if pos > 2, do: take_part(bin, pos), else: take_part(bin, 1)
  end

  defp take_decimal(bin, size) do
    pos = run_end(bin, 0, &digit_under?/1, size)

    pos =
      if pos + 1 < size and :binary.at(bin, pos) == ?. and digit?(:binary.at(bin, pos + 1)) do
        run_end(bin, pos + 2, &digit_under?/1, size)
      else
        pos
      end

    pos =
      if pos < size and :binary.at(bin, pos) in [?e, ?E] do
        exp =
          if pos + 1 < size and :binary.at(bin, pos + 1) in [?+, ?-],
            do: pos + 2,
            else: pos + 1

        if exp < size and digit?(:binary.at(bin, exp)) do
          run_end(bin, exp + 1, &digit_under?/1, size)
        else
          pos
        end
      else
        pos
      end

    take_part(bin, pos)
  end

  defp ident_byte?(b, cfg) do
    (b >= ?a and b <= ?z) or (b >= ?A and b <= ?Z) or (b >= ?0 and b <= ?9) or b == ?_ or
      (cfg.ident_dollar and b == ?$)
  end

  defp ident_start?(b, cfg) do
    (b >= ?a and b <= ?z) or (b >= ?A and b <= ?Z) or b == ?_ or
      (cfg.ident_dollar and b == ?$)
  end

  defp take_ident(bin, cfg) do
    size = byte_size(bin)
    pos = run_end(bin, 0, &ident_byte?(&1, cfg), size)

    pos =
      if cfg.ident_bang and pos < size and :binary.at(bin, pos) in [?!], do: pos + 1, else: pos

    take_part(bin, pos)
  end

  defp classify(ident, rest, cfg, state) do
    lookup = if cfg.case_insensitive, do: String.downcase(ident), else: ident

    cond do
      MapSet.member?(cfg.keywords, lookup) ->
        pending =
          cond do
            MapSet.member?(cfg.classes, lookup) -> :type
            MapSet.member?(cfg.defs, lookup) -> :fn
            true -> nil
          end

        {"hl-kw", %{state | pending: pending}}

      state.pending == :fn ->
        {"hl-fn", %{state | pending: nil}}

      state.pending == :type ->
        {"hl-type", %{state | pending: nil}}

      MapSet.member?(cfg.types, lookup) ->
        {"hl-type", %{state | pending: nil}}

      cfg.capitalize_types and capitalized?(ident) ->
        {"hl-type", %{state | pending: nil}}

      cfg.function_call and String.starts_with?(rest, "(") ->
        {"hl-fn", %{state | pending: nil}}

      true ->
        {nil, %{state | pending: nil}}
    end
  end

  defp capitalized?(<<c, _::binary>>), do: c >= ?A and c <= ?Z
  defp capitalized?(_), do: false

  defp atom_token(<<?:, rest::binary>>, cfg) do
    cond do
      String.starts_with?(rest, ":") ->
        :no

      String.starts_with?(rest, "\"") ->
        {quoted, remaining} = take_string(rest, "\"")
        {:ok, ":" <> quoted, remaining}

      String.starts_with?(rest, "'") ->
        {quoted, remaining} = take_string(rest, "'")
        {:ok, ":" <> quoted, remaining}

      rest != "" and ident_start?(:binary.at(rest, 0), cfg) ->
        {ident, remaining} = take_ident(rest, cfg)
        {:ok, ":" <> ident, remaining}

      rest != "" and operator_byte?(:binary.at(rest, 0)) ->
        size = byte_size(rest)
        pos = run_end(rest, 0, &operator_byte?/1, size)
        {ops, remaining} = take_part(rest, pos)
        {:ok, ":" <> ops, remaining}

      true ->
        :no
    end
  end

  defp operator_byte?(b), do: b in ~c"+-*/<>=!&|^%~@?."

  defp rust_char(<<"'", rest::binary>> = bin) do
    scope_size = min(byte_size(rest), 12)

    case :binary.match(rest, "'", scope: {0, scope_size}) do
      {pos, 1} when pos <= 10 ->
        prefix = :binary.part(rest, 0, pos)

        if String.contains?(prefix, "\n") do
          :no
        else
          {token, remaining} = take_part(bin, 1 + pos + 1)
          {:ok, token, remaining}
        end

      _ ->
        :no
    end
  end

  # -- HTML -------------------------------------------------------------------

  defp lex_html(text), do: lex_html_loop(text, []) |> Enum.reverse()

  defp lex_html_loop(<<>>, acc), do: acc

  defp lex_html_loop(<<"<!--", _::binary>> = bin, acc) do
    case :binary.match(bin, "-->") do
      {pos, 3} ->
        {token, rest} = take_part(bin, pos + 3)
        lex_html_loop(rest, [token_chunk("hl-com", token) | acc])

      :nomatch ->
        [token_chunk("hl-com", bin) | acc]
    end
  end

  defp lex_html_loop(<<?<, _::binary>> = bin, acc) do
    {token, rest} = take_html_tag(bin)
    class = if byte_size(token) > 1, do: "hl-kw", else: nil
    lex_html_loop(rest, [token_chunk(class, token) | acc])
  end

  defp lex_html_loop(<<quote, _::binary>> = bin, acc) when quote in [?", ?'] do
    {token, rest} = take_string(bin, <<quote>>)
    lex_html_loop(rest, [token_chunk("hl-str", token) | acc])
  end

  defp lex_html_loop(bin, acc) do
    {token, rest} = take_until_html_special(bin)
    lex_html_loop(rest, [escape(token) | acc])
  end

  defp take_html_tag(<<"<", _::binary>> = bin) do
    size = byte_size(bin)
    start = if size > 1 and :binary.at(bin, 1) == ?/, do: 2, else: 1

    if start < size and html_name_start?(:binary.at(bin, start)) do
      stop = run_end(bin, start + 1, &html_name_byte?/1, size)
      take_part(bin, stop)
    else
      <<?<, rest::binary>> = bin
      {"<", rest}
    end
  end

  defp html_name_start?(b), do: (b >= ?a and b <= ?z) or (b >= ?A and b <= ?Z)

  defp html_name_byte?(b) do
    (b >= ?a and b <= ?z) or (b >= ?A and b <= ?Z) or (b >= ?0 and b <= ?9) or b == ?- or
      b == ?_ or b == ?:
  end

  defp take_until_html_special(bin) do
    size = byte_size(bin)
    pos = html_special_pos(bin, 0, size)
    take_part(bin, pos)
  end

  defp html_special_pos(_bin, pos, size) when pos >= size, do: pos

  defp html_special_pos(bin, pos, size) do
    if :binary.at(bin, pos) in [?<, ?", ?'],
      do: pos,
      else: html_special_pos(bin, pos + 1, size)
  end

  # -- Diff -------------------------------------------------------------------

  defp lex_diff(text) do
    text
    |> String.split("\n")
    |> Enum.map(fn line ->
      class =
        cond do
          String.starts_with?(line, "@@") -> "hl-kw"
          String.starts_with?(line, "+++") or String.starts_with?(line, "---") -> "hl-kw"
          String.starts_with?(line, "diff ") -> "hl-kw"
          String.starts_with?(line, "index ") -> "hl-kw"
          String.starts_with?(line, "+") -> "hl-str"
          String.starts_with?(line, "-") -> "hl-com"
          true -> nil
        end

      token_chunk(class, line)
    end)
    |> Enum.intersperse("\n")
  end

  # -- Markdown ---------------------------------------------------------------

  defp lex_markdown(text) do
    text
    |> String.split("\n")
    |> Enum.map(&markdown_line/1)
    |> Enum.intersperse("\n")
  end

  defp markdown_line(line) do
    trimmed = String.trim_leading(line)

    if String.starts_with?(trimmed, "#") do
      token_chunk("hl-kw", line)
    else
      markdown_inline(line, []) |> Enum.reverse()
    end
  end

  defp markdown_inline(<<>>, acc), do: acc

  defp markdown_inline(bin, acc) do
    case :binary.match(bin, "`") do
      :nomatch ->
        [escape(bin) | acc]

      {pos, 1} ->
        <<before::binary-size(^pos), rest::binary>> = bin

        acc =
          if before == "", do: acc, else: [escape(before) | acc]

        <<?`, after_open::binary>> = rest

        case :binary.match(after_open, "`") do
          {close_pos, 1} ->
            {token, remaining} = take_part(rest, 1 + close_pos + 1)
            markdown_inline(remaining, [token_chunk("hl-str", token) | acc])

          :nomatch ->
            [escape(rest) | acc]
        end
    end
  end
end
