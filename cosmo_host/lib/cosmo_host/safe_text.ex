defmodule CosmoHost.SafeText do
  @moduledoc """
  The one shared sanitizer for text crossing to JSON/XML clients:
  invalid UTF-8 is replaced, error reasons are bounded to 500
  characters *before* any rendering materialises them. Plain
  binary/atom/exception reasons render directly; a tuple/list
  composite renders only when every leaf is itself such a safe
  reason (binary/atom/integer/exception, plus `{:error, _}` /
  `{:refused, _}` unwrapping) within depth/size bounds — so
  pre-W4 diagnostics like `{:error, "dispatch: …"}` or keyword
  lists stay legible instead of collapsing to `"tool error"`.
  A plain map error renders only its diagnostic field
  (`detail`/`error`/`message`/`reason`, string or atom key)
  when that field is a safe binary/atom — map-shaped errors
  from internal/forged/harness ops keep their detail instead
  of collapsing indistinguishably. A diagnostic field that
  looks secret- or path-bearing (credential assignment or
  scheme, known token shapes, URL credentials, absolute
  filesystem paths, stack locations, long opaque tokens)
  collapses closed instead of echoing: forged/internal HTTP,
  NIF and DB errors routinely embed such text in that field.
  All other maps, non-exception
  structs, a map whose diagnostic field is present but unsafe
  or empty, and any composite containing an unsafe leaf
  (pid/port/ref/function/map/struct) still collapse: those log
  by shape only, never by content, and render as `"tool error"`.
  """

  require Logger

  @max_len 500
  @max_bytes @max_len * 4
  @max_depth 5
  @max_parts 100

  @doc """
  Replace invalid UTF-8 sequences so `Jason.encode!/1` never raises.
  CESU-8 lone surrogates (U+D800-U+DFFF, e.g. `<<0xED, 0xA0, 0x80>>`)
  pass `String.valid?/1` in Erlang but are refused by `<<_::utf8>>`
  matches and by Jason, so each surrogate sequence is also replaced
  with `"?"` (one per surrogate codepoint).
  """
  def sanitize_binary(value) when is_binary(value) do
    replace_surrogates(value)
  end

  @doc """
  True only when `value` ships verbatim through Jason: valid
  UTF-8 with no CESU-8 lone surrogates. `String.valid?/1` accepts
  surrogates (e.g. `<<0xED, 0xA0, 0x80>>`) that Jason rejects, so
  envelope predicates must compare against the sanitized form.
  """
  def json_safe_binary?(value) when is_binary(value), do: sanitize_binary(value) == value
  def json_safe_binary?(_value), do: false

  @doc """
  Bounded, UTF-8-safe rendering of an identifier (tool name,
  correlation id): byte-bounded before sanitizing and sliced to
  `#{@max_len}` chars, with no sensitive-diagnostic filter and no
  warning log — identifiers legitimately look like long opaque
  tokens, unlike error text.
  """
  def bounded_binary(value) when is_binary(value) do
    value |> bounded_prefix() |> String.slice(0, @max_len)
  end

  # Byte-wise scan of an arbitrary binary, decoding each codepoint
  # by arithmetic — never `<<o::utf8>>`, which refuses surrogates.
  # Valid sequences are copied verbatim; a CESU-8 surrogate
  # sequence is rewritten as a single "?" (String.replace_invalid/2
  # cannot be the first pass: it replaces per byte, shredding a
  # 3-byte surrogate sequence into "???"), and any other invalid
  # byte becomes "?". Returns the original binary untouched when
  # nothing needed replacing.
  # Scan without accumulating: valid codepoints only advance the
  # segment start, so clean input returns the original binary with
  # no per-codepoint chunks allocated. Only a replaced sequence
  # emits the preceding valid segment (one chunk per replacement).
  defp replace_surrogates(binary), do: replace_surrogates(binary, binary, 0, nil)

  defp replace_surrogates(<<>>, original, _seg_start, nil), do: original

  defp replace_surrogates(<<>>, original, seg_start, acc) do
    final = binary_part(original, seg_start, byte_size(original) - seg_start)
    [final | acc] |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp replace_surrogates(rest, original, seg_start, acc) do
    pos = byte_size(original) - byte_size(rest)

    case decode_utf8(rest) do
      {:ok, cp, len, tail} ->
        if cp >= 0xD800 and cp <= 0xDFFF do
          segment = binary_part(original, seg_start, pos - seg_start)
          replace_surrogates(tail, original, pos + len, ["?", segment | acc || []])
        else
          replace_surrogates(tail, original, seg_start, acc)
        end

      {:invalid, len, tail} ->
        segment = binary_part(original, seg_start, pos - seg_start)
        replace_surrogates(tail, original, pos + len, ["?", segment | acc || []])

      :error ->
        <<_byte, tail::binary>> = rest
        segment = binary_part(original, seg_start, pos - seg_start)
        replace_surrogates(tail, original, pos + 1, ["?", segment | acc || []])
    end
  end

  @doc """
  Replace every codepoint outside the XML 1.0 Char production
  (#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] |
  [#x10000-#x10FFFF]) — including surrogates, overlong encodings
  and codepoints above U+10FFFF — with a single `"?"` per
  sequence, so a fallback note/attribute is itself renderable.
  Shares `decode_utf8/1` with `sanitize_binary/1` (one decode,
  so the JSON and XML sanitizers cannot diverge per-byte).
  """
  def xml_safe_text(value) when is_binary(value), do: xml_safe_text_chars(value, value, 0, nil)

  # Segment-based like replace_surrogates/4 (F-34): valid
  # codepoints only advance the segment start, so clean input
  # returns the original binary with no per-codepoint chunks
  # allocated, and replaced input copies one chunk per
  # replacement — never acc <> repl per codepoint (O(n^2)).
  defp xml_safe_text_chars(<<>>, original, _seg_start, nil), do: original

  defp xml_safe_text_chars(<<>>, original, seg_start, acc) do
    final = binary_part(original, seg_start, byte_size(original) - seg_start)
    [final | acc] |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp xml_safe_text_chars(rest, original, seg_start, acc) do
    pos = byte_size(original) - byte_size(rest)

    case decode_utf8(rest) do
      {:ok, cp, len, tail} ->
        if xml10_char?(cp) do
          xml_safe_text_chars(tail, original, seg_start, acc)
        else
          segment = binary_part(original, seg_start, pos - seg_start)
          xml_safe_text_chars(tail, original, pos + len, ["?", segment | acc || []])
        end

      {:invalid, len, tail} ->
        segment = binary_part(original, seg_start, pos - seg_start)
        xml_safe_text_chars(tail, original, pos + len, ["?", segment | acc || []])

      :error ->
        <<_byte, tail::binary>> = rest
        segment = binary_part(original, seg_start, pos - seg_start)
        xml_safe_text_chars(tail, original, pos + 1, ["?", segment | acc || []])
    end
  end

  defp xml10_char?(o) do
    o in [0x9, 0xA, 0xD] or (o >= 0x20 and o <= 0xD7FF) or
      (o >= 0xE000 and o <= 0xFFFD) or (o >= 0x10000 and o <= 0x10FFFF)
  end

  # Strict UTF-8 decode by arithmetic: lead-byte ranges and
  # `10xxxxxx` continuations required. Returns
  # `{:ok, codepoint, byte_len, rest}` for a well-formed sequence
  # (surrogates included, for callers to reject), `{:invalid,
  # byte_len, rest}` for a structurally complete but overlong or
  # above-U+10FFFF sequence (consumed whole as one replacement),
  # or `:error` for a truncated/malformed lead byte.
  defp decode_utf8(<<c, rest::binary>>) when c < 0x80, do: {:ok, c, 1, rest}

  defp decode_utf8(<<c1, c2, rest::binary>>)
       when c1 in 0xC2..0xDF and c2 in 0x80..0xBF,
       do: {:ok, Bitwise.bsl(c1 - 0xC0, 6) + (c2 - 0x80), 2, rest}

  defp decode_utf8(<<c1, c2, c3, rest::binary>>)
       when c1 in 0xE0..0xEF and c2 in 0x80..0xBF and c3 in 0x80..0xBF do
    cp = Bitwise.bsl(c1 - 0xE0, 12) + Bitwise.bsl(c2 - 0x80, 6) + (c3 - 0x80)
    if cp < 0x800, do: {:invalid, 3, rest}, else: {:ok, cp, 3, rest}
  end

  defp decode_utf8(<<c1, c2, c3, c4, rest::binary>>)
       when c1 in 0xF0..0xF4 and c2 in 0x80..0xBF and c3 in 0x80..0xBF and c4 in 0x80..0xBF do
    cp =
      Bitwise.bsl(c1 - 0xF0, 18) + Bitwise.bsl(c2 - 0x80, 12) + Bitwise.bsl(c3 - 0x80, 6) +
        (c4 - 0x80)

    if cp < 0x10000 or cp > 0x10FFFF, do: {:invalid, 4, rest}, else: {:ok, cp, 4, rest}
  end

  defp decode_utf8(_other), do: :error

  defp bounded_text(value) when is_binary(value) do
    value |> bounded_prefix() |> String.slice(0, @max_len)
  end

  # Byte-bounded (<= @max_bytes) but not yet char-sliced: the
  # sensitive filter runs on this wider text (F-29) so a secret
  # token straddling the 500-char slice bound is seen whole
  # instead of evading the filter as a <32-char visible prefix.
  defp bounded_prefix(value) when is_binary(value) do
    value
    |> binary_part(0, min(byte_size(value), @max_bytes))
    |> sanitize_binary()
  end

  # Boundary-consistent (F-11): check exactly what renders (the
  # first @max_len chars) extended only to the end of a token
  # straddling that cut — a secret wholly after the truncation
  # point is not shipped and must not collapse benign text, and
  # a straddling token is judged whole (not by its <32-char
  # visible prefix, nor by a mid-token byte slice at @max_bytes).
  # The wide prefix reaches past @max_bytes so a token crossing
  # the 500-char bound that also crosses the byte bound is still
  # seen (a truncated benign dsp-/uuid token still matches its
  # benign pattern; a truncated secret still trips opaque).
  defp sensitive_bounded?(value) when is_binary(value) do
    wide =
      value
      |> binary_part(0, min(byte_size(value), @max_bytes + 4096))
      |> sanitize_binary()

    {rendered, rest} = String.split_at(wide, @max_len)

    check =
      if rest == "",
        do: wide,
        else: rendered <> (rest |> String.split(~r/\s/, parts: 2) |> hd())

    pathological_token?(check) or sensitive_diagnostic?(check)
  rescue
    _ -> true
  catch
    _, _ -> true
  end

  # An unbroken (whitespace-free) run beyond this bound cannot be
  # judged whole by the filter within its working window — the
  # slash-segment match-limit exhaustion shape (F-7). Benign
  # tokens (ids, hashes, paths) are far shorter.
  @max_token_bytes 2048

  defp pathological_token?(text) do
    text
    |> String.split()
    |> Enum.any?(fn token ->
      # Only slash-segmented runs exhaust the path patterns; a
      # single long segment (a huge seat/id token) is judged by
      # the ordinary patterns and renders bounded (F-11).
      byte_size(token) > @max_token_bytes and
        length(:binary.matches(token, "/")) > 100
    end)
  end

  @doc """
  Bounded, UTF-8-safe rendering of an error `reason`: binaries,
  atoms and exceptions keep their (truncated) text, as do
  tuple/list composites whose leaves are all such safe values
  (`{:error, inner}`/`{:refused, inner}` unwrap to `inner`).
  A plain map renders only a safe `detail`/`error`/`message`/
  `reason` field (string or atom key, binary/atom value);
  other maps, non-exception structs, and composites with any
  unsafe leaf collapse to `"tool error"` without rendering
  content. Every rendered shape — binary, atom, exception
  message, composite, map diagnostic — passes the F-2
  sensitive-diagnostic filter (F-1): text that looks secret/
  path/stack bearing collapses to `"tool error"` whatever
  shape carried it, so wrapping alone cannot bypass the filter.
  """
  # Every rendered shape passes the sensitive-diagnostic filter
  # (F-49): wrapping a secret/path/stack-bearing text as a bare
  # binary, atom, exception or composite must not bypass it.
  def reason(reason) when is_binary(reason) do
    if sensitive_bounded?(reason), do: unsafe(reason), else: bounded_text(reason)
  end

  def reason(reason) when is_atom(reason) do
    source = Atom.to_string(reason)
    if sensitive_bounded?(source), do: unsafe(reason), else: bounded_text(source)
  end

  def reason(%_{} = reason) do
    # A forged non-atom __struct__ never matches %_{} — it is a
    # plain map and renders via the map clause below (F-7).
    if match?(%{__exception__: true}, reason) do
      case exception_message(reason) do
        {:ok, message} ->
          if sensitive_bounded?(message), do: unsafe(reason), else: bounded_text(message)

        :error ->
          unsafe(reason)
      end
    else
      unsafe(reason)
    end
  end

  def reason(reason) when is_tuple(reason) or is_list(reason) do
    case render_safe(reason, 0, @max_bytes) do
      {:ok, text, _remaining} ->
        rendered = text |> sanitize_binary() |> String.slice(0, @max_len)
        # Judge the full unsliced rendered text (F-13): a secret
        # straddling the 500-char slice must not evade as a short
        # visible prefix via {:error, text} wrapping.
        if sensitive_diagnostic?(text |> sanitize_binary()), do: unsafe(reason), else: rendered

      :unsafe ->
        unsafe(reason)
    end
  end

  # Plain maps (structs handled above): render a safe diagnostic
  # field only. A present-but-unsafe/empty diagnostic field, or
  # no diagnostic field at all, collapses closed — other fields
  # are never cherry-picked by content.
  def reason(%{} = reason) do
    case map_diagnostic(reason) do
      {:ok, text} -> text
      :unsafe -> unsafe(reason)
    end
  end

  def reason(reason), do: unsafe(reason)

  # Exception.message/1 is caller code: a custom exception may
  # raise/exit/throw from message/1 or return a non-binary. Never
  # propagate that out of reason/1 — degrade to the bounded
  # "tool error" string instead.
  defp exception_message(term) do
    # Dispatch to the exception module's own message/1 directly:
    # Exception.message/1 formats a raising message/1 into a
    # descriptive string instead of propagating, which would leak
    # the wrapped raise (and its stacktrace) into the client text.
    case term.__struct__.message(term) do
      message when is_binary(message) -> {:ok, message}
      _other -> :error
    end
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  @diagnostic_keys ["detail", :detail, "error", :error, "message", :message, "reason", :reason]

  defp map_diagnostic(map) do
    Enum.find_value(@diagnostic_keys, :unsafe, fn key ->
      case map do
        %{^key => value} when is_binary(value) or is_atom(value) ->
          # Atom.to_string(nil) is "nil" and "" renders empty;
          # both are non-diagnostics, so fall through to :unsafe
          # via the empty check in bounded_diagnostic/1.
          bounded_diagnostic(value)

        %{^key => _value} ->
          :unsafe

        _ ->
          nil
      end
    end)
  end

  # Sensitive filtering applies to every rendered shape (F-49):
  # bare/composite/exception leaves via bounded_leaf/2 and the
  # final rendered text, map fields via bounded_diagnostic/1.

  defp bounded_diagnostic(value)
       when is_atom(value) and not is_nil(value) and not is_boolean(value) do
    source = Atom.to_string(value)

    case bounded_text(source) do
      "" -> :unsafe
      text -> if sensitive_bounded?(source), do: :unsafe, else: {:ok, text}
    end
  end

  defp bounded_diagnostic(value) when is_binary(value) do
    case bounded_text(value) do
      "" -> :unsafe
      text -> if sensitive_bounded?(value), do: :unsafe, else: {:ok, text}
    end
  end

  defp bounded_diagnostic(_value), do: :unsafe

  # Fail closed on a diagnostic field that looks secret/path/stack
  # bearing (F-2): the field is attacker/internal-error controlled
  # and reaches unauthenticated-ish connector clients at 422, so
  # credential assignments/schemes, known token shapes, URL
  # credentials, absolute paths, source locations and long opaque
  # tokens collapse to "tool error" rather than echoing. Checked
  # on the already-bounded (<=500 char) text, so cost is trivial.
  # Fail closed on any Regex error (e.g. match-limit SystemLimitError
  # from quadratic backtracking in the source-location pattern on
  # crafted slash-segment text): reason/1 must return "tool error",
  # never raise into callers outside safe_invoke/1 (F-7).
  defp sensitive_diagnostic?(text) do
    sensitive_diagnostic_inner?(text)
  rescue
    _ -> true
  catch
    _, _ -> true
  end

  defp sensitive_diagnostic_inner?(text) do
    down = String.downcase(text)

    # Leading anchor is (?:^|[^a-z0-9]), not \b: "_" is a word char, so
    # \b let snake_case labels (db_password=, my_api_key=) evade (F-39).
    # CamelCase-prefixed keys (F-5): downcasing loses the boundary
    # (dbPassword, myApiKey, accessToken), so also match a keyword
    # immediately preceded by a letter/digit in the original case.
    # Narrowed (F-26/F-5): only absolute paths under a sensitive
    # filesystem root, terminated at a path boundary — not any
    # /a/b/c string, so benign routes (/connector/tools/run),
    # host:port-adjacent and version paths render verbatim.
    # Sensitive segments/files elsewhere are caught below.
    # Relative sensitive paths/filenames (F-6): secret/credentials
    # segments, credential files, dot-env anywhere in a path.
    # Source locations only (F-16): a path-like prefix or a
    # bare source filename with a source extension — host:port
    # and version:port diagnostics (example.com:8080) render.
    Regex.match?(
      ~r/(?:^|[^a-z0-9])(password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key|client[_\-]?secret|authorization|cookie|session[_\-]?id)["']?\s*(?:[:=]\s*\S+|[\s;,\|]+\S+)/,
      down
    ) or
      Regex.match?(
        ~r/[a-zA-Z0-9](password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key|client[_\-]?secret|authorization|cookie|session[_\-]?id)["']?\s*(?:[:=]\s*\S+|[\s;,\|]+\S+)/i,
        text
      ) or
      Regex.match?(~r/\b(bearer|basic)\s+\S+/, down) or
      Regex.match?(
        ~r/\b(sk-[a-z0-9_\-]{8,}|ghp_[a-z0-9_]{8,}|github_pat_[a-z0-9_]{8,}|akia[a-z0-9]{12,}|xox[baprs]-[a-z0-9\-]{8,}|eyj[a-z0-9_\-]{8,}\.[a-z0-9_\-]{8,}|-----begin)/,
        down
      ) or
      Regex.match?(~r/[a-z][a-z0-9+.\-]*:\/\/[^\/\s:@]+:[^\/\s@]+@/, down) or
      Regex.match?(~r/(^|[\s"'\(\[=:])([a-z]:\\|\\\\)/, down) or
      Regex.match?(
        ~r/(?:^|[\s"'\(\[=:])\/(?:etc|home|root|var|opt|srv|data|private|usr|mnt|media|tmp|proc|sys|dev)(?:\/[^\/\s"'\(\],;]+)+(?=[\s"'\)\]\},;:]|$)/,
        down
      ) or
      Regex.match?(
        ~r/\/(?:[^\/\s]*\.(?:pem|key)|id_rsa|passwd|shadow|\.env)(?:[\s"'\)\]]|$)/,
        down
      ) or
      Regex.match?(
        ~r/(?:\/|\.{1,2}\/)(?:[a-z0-9_.\-]+\/)*(?:secret|credentials?|passwd|shadow|id_rsa|\.env)(?:[^a-z0-9_\/\-]|$)/,
        down
      ) or
      Regex.match?(~r/(?:^|[\s"'\(\[=:\/])[^\/\s"'\(\]]*\.(?:pem|key|env)(?:[\s"'\)\]]|$)/, down) or
      Regex.match?(
        ~r/(?:\b[a-z0-9_\-][a-z0-9_\-\.\/]*\/[a-z0-9_\-\.]+\.(?:ex|exs|erl|hrl|py|jsx?|tsx?|java|go|rb|c|h|cc|cpp|rs|swift|kt|scala|php|pl|sh):\d+(?::\d+)?\b|\b[a-z0-9_\-][a-z0-9_\-]*\.(?:ex|exs|erl|hrl|py|jsx?|tsx?|java|go|rb|c|h|cc|cpp|rs|swift|kt|scala|php|pl|sh):\d+(?::\d+)?\b)/,
        down
      ) or
      Regex.match?(~r/\b(stacktrace|traceback)\b/, down) or
      long_opaque_token?(down)
  end

  # Long opaque tokens (F-21): a bare 32+ char token (hex session
  # id, mixed alphanumeric/base64 secret) with no assignment,
  # scheme or known prefix. Low-entropy runs (one repeated char,
  # e.g. 40 "a"s) are not opaque and keep rendering.
  defp long_opaque_token?(down) do
    # Whitespace-token pass first (F-7): punctuation inside a secret
    # (p@ss.w0rd!, ab-cd!ef...) must not shatter it below 32 chars.
    whitespace_opaque?(down) or
      long_opaque_split?(down)
  end

  defp whitespace_opaque?(down) do
    down
    |> String.split(~r/\s+/, trim: true)
    |> Enum.any?(fn token ->
      t =
        token
        |> String.replace(~r/\A["'\(\[\{=:]+/, "")
        |> String.replace(~r/[\)\]\}\.,;:"']+\z/, "")

      byte_size(t) >= 32 and not benign_identifier_token?(t) and
        (distinct_count(t) >= 8 or (Regex.match?(~r/\d/, t) and Regex.match?(~r/[a-z]/, t)))
    end)
  end

  defp distinct_count(token), do: token |> String.codepoints() |> MapSet.new() |> MapSet.size()

  defp long_opaque_split?(down) do
    down
    |> String.split(~r/[^a-z0-9_\-+=\/]+/, trim: true)
    |> Enum.any?(fn token ->
      if byte_size(token) < 32 or benign_identifier_token?(token) do
        false
      else
        distinct = token |> String.codepoints() |> MapSet.new() |> MapSet.size()
        has_digit = Regex.match?(~r/\d/, token)
        has_letter = Regex.match?(~r/[a-z]/, token)
        hex_like = Regex.match?(~r/\A[0-9a-f]+\z/, token) and distinct >= 4

        hex_like or (has_digit and has_letter) or distinct >= 8
      end
    end)
  end

  # Host-generated identifiers are not secrets (F-27): dispatch /
  # correlation / tool ids and UUIDs in an error reason keep
  # rendering so operators retain the id they need to investigate.
  defp benign_identifier_token?(token) do
    Regex.match?(~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, token) or
      Regex.match?(~r/\A(?:dsp|corr|tool)-[0-9a-f]{8,32}\z/, token) or
      Regex.match?(~r/\Acorr-omega-host-[0-9a-f]{8,32}\z/, token)
  end

  # A composite is renderable only if every leaf is a safe reason
  # (bounded, shallow, small); one unsafe leaf fails the whole
  # composite closed — individual leaves are never cherry-picked.
  # `budget` is the cumulative remaining byte budget for rendered
  # text (mirroring bounded_inspect/2's truncate_value/3): every
  # leaf, separator and keyword key deducts from it, and exceeding
  # it fails the whole composite closed (:unsafe) instead of
  # materialising up to per-level/per-leaf maxima multiplied
  # together (e.g. 100 x 100 x 100 leaves of 500 chars).
  defp render_safe(_term, depth, _budget) when depth > 3, do: :unsafe

  defp render_safe(term, _depth, budget) when is_binary(term),
    do: bounded_leaf_from_source(term, budget)

  defp render_safe(term, _depth, budget) when is_atom(term),
    do: bounded_leaf_from_source(Atom.to_string(term), budget)

  # Reject by magnitude (digits > budget) before converting:
  # Integer.to_string/1 on a huge bigint materialises megabytes
  # of decimal text before bounded_leaf/2 could refuse it.
  defp render_safe(term, _depth, budget) when is_integer(term) do
    if integer_over_budget?(term, budget) do
      :unsafe
    else
      bounded_leaf(Integer.to_string(term), budget)
    end
  end

  defp render_safe(term, _depth, budget) when is_float(term) do
    <<_sign::1, exp::11, _frac::52>> = <<term::float>>
    if exp == 2047, do: :unsafe, else: bounded_leaf(inspect(term), budget)
  end

  defp render_safe(%_{} = term, _depth, budget) do
    if match?(%{__exception__: true}, term) do
      case exception_message(term) do
        {:ok, message} -> bounded_leaf_from_source(message, budget)
        :error -> :unsafe
      end
    else
      :unsafe
    end
  end

  defp render_safe(%{} = term, _depth, budget) do
    case map_diagnostic(term) do
      {:ok, text} -> bounded_leaf(text, budget)
      :unsafe -> :unsafe
    end
  end

  defp render_safe({:error, inner}, depth, budget), do: render_safe(inner, depth + 1, budget)
  defp render_safe({:refused, inner}, depth, budget), do: render_safe(inner, depth + 1, budget)

  defp render_safe(term, depth, budget) when is_tuple(term) do
    case Tuple.to_list(term) do
      [] -> :unsafe
      _elems when tuple_size(term) > @max_parts -> :unsafe
      elems -> render_all(elems, depth, ": ", budget)
    end
  end

  defp render_safe(term, depth, budget) when is_list(term) do
    case proper_length(term, 0) do
      :unsafe ->
        :unsafe

      {:ok, 0} ->
        :unsafe

      {:ok, _n} ->
        if Keyword.keyword?(term),
          do: render_keyword(term, depth, budget),
          else: render_all(term, depth, "; ", budget)
    end
  end

  defp render_safe(_term, _depth, _budget), do: :unsafe

  defp bounded_leaf(text, budget) do
    size = byte_size(text)
    if size > budget or sensitive_diagnostic?(text), do: :unsafe, else: {:ok, text, budget - size}
  end

  # Like bounded_leaf/2 but the sensitive filter sees the wider
  # byte-bounded prefix, not only the 500-char slice (F-29).
  defp bounded_leaf_from_source(source, budget) do
    prefix = bounded_prefix(source)
    text = String.slice(prefix, 0, @max_len)
    size = byte_size(text)
    if size > budget or sensitive_bounded?(source), do: :unsafe, else: {:ok, text, budget - size}
  end

  # Decimal digits are ~bits * log10(2): reject by that estimate
  # (one digit of slack, so a passing value materialises at most
  # budget+1 digits) instead of computing Integer.pow(10, budget)
  # per leaf.
  defp integer_over_budget?(term, budget) do
    budget <= 0 or div(integer_bit_length(abs(term)) * 30103, 100_000) > budget
  end

  # O(size): one C-level binary_encode_unsigned pass, then the
  # leading byte — never repeated 20-bit bsr copies of a huge bignum.
  defp integer_bit_length(0), do: 1

  defp integer_bit_length(n) do
    bin = :binary.encode_unsigned(n)
    <<first::8, _rest::binary>> = bin
    (byte_size(bin) - 1) * 8 + small_bit_length(first)
  end

  defp small_bit_length(0), do: 1
  defp small_bit_length(n), do: small_bit_length(n, 0)
  defp small_bit_length(0, acc), do: acc
  defp small_bit_length(n, acc), do: small_bit_length(Bitwise.bsr(n, 1), acc + 1)

  defp render_all(elems, depth, sep, budget) do
    elems
    |> Enum.reduce_while({:ok, [], budget, true}, fn elem, {:ok, acc, remaining, first?} ->
      sep_cost = if first?, do: 0, else: byte_size(sep)

      if sep_cost > remaining do
        {:halt, :unsafe}
      else
        case render_safe(elem, depth + 1, remaining - sep_cost) do
          {:ok, text, rem} -> {:cont, {:ok, [text | acc], rem, false}}
          :unsafe -> {:halt, :unsafe}
        end
      end
    end)
    |> case do
      {:ok, texts, remaining, _first?} ->
        {:ok, texts |> Enum.reverse() |> Enum.join(sep), remaining}

      :unsafe ->
        :unsafe
    end
  end

  defp render_keyword(pairs, depth, budget) do
    sep = "; "

    pairs
    |> Enum.reduce_while({:ok, [], budget, true}, fn {k, v}, {:ok, acc, remaining, first?} ->
      key_text = "#{k}: "
      cost = byte_size(key_text) + if(first?, do: 0, else: byte_size(sep))

      if cost > remaining do
        {:halt, :unsafe}
      else
        case render_safe(v, depth + 1, remaining - cost) do
          {:ok, text, rem} -> {:cont, {:ok, [key_text <> text | acc], rem, false}}
          :unsafe -> {:halt, :unsafe}
        end
      end
    end)
    |> case do
      {:ok, texts, remaining, _first?} ->
        {:ok, texts |> Enum.reverse() |> Enum.join(sep), remaining}

      :unsafe ->
        :unsafe
    end
  end

  defp proper_length([], n), do: {:ok, n}

  defp proper_length([_ | tail], n) when is_list(tail) and n < @max_parts,
    do: proper_length(tail, n + 1)

  defp proper_length(_other, _n), do: :unsafe

  @doc "`inspect/1` bounded in materialised size, then sanitized and sliced."
  def bounded_inspect(term, max \\ @max_len) do
    {truncated, _remaining} = truncate_value(term, 0, max)

    truncated
    |> inspect(limit: @max_parts, printable_limit: max)
    |> sanitize_binary()
    |> String.slice(0, max)
  rescue
    _ -> "tool error"
  catch
    _, _ -> "tool error"
  end

  defp unsafe(reason) do
    Logger.warning("error (sanitized for clients): #{shape_of(reason)}")
    "tool error"
  end

  defp shape_of(reason) when is_map(reason) and not is_struct(reason),
    do: "map(size=#{map_size(reason)})"

  # Bound the module value: a forged plain map matching %_{} can
  # carry a huge non-atom __struct__ (huge int/binary), and bare
  # inspect/1 would materialise megabytes into the log line.
  defp shape_of(%mod{}), do: "struct(#{bounded_inspect(mod)})"
  defp shape_of(reason) when is_tuple(reason), do: "tuple(size=#{tuple_size(reason)})"
  defp shape_of(reason) when is_list(reason), do: "list(length=#{bounded_length(reason, 0)})"
  defp shape_of(reason) when is_pid(reason), do: "pid"
  defp shape_of(reason) when is_port(reason), do: "port"
  defp shape_of(reason) when is_reference(reason), do: "reference"
  defp shape_of(reason) when is_function(reason), do: "function"
  defp shape_of(reason) when is_float(reason), do: "float"
  defp shape_of(_reason), do: "other"

  defp bounded_length([], n), do: n
  defp bounded_length([_ | tail], n) when n < @max_parts, do: bounded_length(tail, n + 1)
  defp bounded_length(_, n), do: n

  # Slice binaries to the remaining byte budget before inspect/1
  # sees the term, so inspect materialises at most ~budget bytes
  # plus bounded per-element overhead — not 100 x printable_limit.
  defp truncate_value(value, _depth, budget) when is_binary(value) do
    if budget <= 0 do
      {"...", 0}
    else
      kept = binary_part(value, 0, min(byte_size(value), budget))
      # Charge at least 1 so zero-cost leaves ("" included) still
      # drain the budget when a shared DAG repeats them.
      {kept, budget - max(byte_size(kept), 1)}
    end
  end

  # Integers: refuse by magnitude (digits > remaining budget)
  # instead of returning the leaf unchanged — inspect/1 downstream
  # would materialise its full decimal text before any slice.
  defp truncate_value(value, _depth, budget) when is_integer(value) do
    cond do
      budget <= 0 -> {"...", 0}
      integer_over_budget?(value, budget) -> {"...", 0}
      true -> {value, budget - byte_size(Integer.to_string(value))}
    end
  end

  defp truncate_value(value, _depth, budget) when is_atom(value) do
    if budget <= 0 do
      {"...", 0}
    else
      name = Atom.to_string(value)

      if byte_size(name) > budget do
        # Sanitize after byte-slicing (F-42): a mid-codepoint slice
        # must not yield invalid UTF-8.
        {name |> binary_part(0, budget) |> sanitize_binary(), 0}
      else
        {value, budget - byte_size(name) - 1}
      end
    end
  end

  defp truncate_value(value, _depth, budget) when is_float(value) do
    if budget <= 0 do
      {"...", 0}
    else
      cost = byte_size(inspect(value))
      if cost > budget, do: {"...", 0}, else: {value, budget - cost}
    end
  end

  # Budget exhausted: stop descending (shared/DAG terms must not
  # multiply traversal by re-expanding every shared subterm).
  defp truncate_value(_value, _depth, budget) when budget <= 0, do: {"...", 0}

  defp truncate_value(_value, depth, budget) when depth > @max_depth, do: {"...", budget}

  defp truncate_value(value, depth, budget) when is_list(value),
    do: truncate_list(value, depth, budget, [])

  defp truncate_value(value, depth, budget) when is_tuple(value) do
    {items, remaining} = value |> Tuple.to_list() |> truncate_list(depth, budget, [])
    {List.to_tuple(items), remaining}
  end

  defp truncate_value(%_{} = value, depth, budget) do
    # Map.delete/2 (not Map.from_struct/1): a forged non-atom
    # __struct__ must not raise/materialise via from_struct/1.
    {fields, remaining} = truncate_map(Map.delete(value, :__struct__), depth, budget)
    {mod, remaining} = truncate_value(value.__struct__, depth + 1, remaining)
    {Map.put(fields, :__struct__, mod), remaining}
  end

  defp truncate_value(value, depth, budget) when is_map(value),
    do: truncate_map(value, depth, budget)

  defp truncate_value(value, _depth, budget)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value),
       do: {inspect(value, limit: 1), budget}

  defp truncate_value(_value, _depth, budget), do: {"...", budget}

  defp truncate_list([], _depth, budget, acc), do: {Enum.reverse(acc), budget}

  defp truncate_list([head | tail], depth, budget, acc) when length(acc) < @max_parts do
    # Charge 1 per element before descending: containers and
    # zero-cost leaves (empty list/tuple/map/binary) must drain
    # budget too, or a shared DAG re-expands exponentially.
    # At budget 0 truncate_value/3 prunes without descending.
    {truncated, remaining} = truncate_value(head, depth + 1, max(budget - 1, 0))
    truncate_list(tail, depth, remaining, [truncated | acc])
  end

  defp truncate_list(_rest, _depth, budget, acc),
    do: {Enum.reverse(acc) ++ ["..."], budget}

  defp truncate_map(map, depth, budget) do
    {acc, remaining, _n} =
      Enum.reduce(map, {%{}, budget, 0}, fn {k, v}, {acc, budget, n} ->
        if n >= @max_parts do
          {acc, budget, n}
        else
          # Charge 1 per entry (see truncate_list/4) so shared
          # map DAGs with zero-cost values also drain budget.
          {tk, b1} = truncate_value(key_text(k), depth + 1, max(budget - 1, 0))
          {tv, b2} = truncate_value(v, depth + 1, b1)
          {Map.put(acc, tk, tv), b2, n + 1}
        end
      end)

    {acc, remaining}
  end

  defp key_text(k) when is_binary(k), do: k
  defp key_text(k) when is_atom(k), do: to_string(k)

  defp key_text(k) when is_integer(k) do
    if integer_over_budget?(k, @max_len), do: "...", else: Integer.to_string(k)
  end

  defp key_text(_k), do: "..."
end
