defmodule CosmoHost.Chat.Diff do
  @moduledoc """
  Renders file edits and writes as safe HTML diff tables.

  `for_edit/3` takes the workspace edit arguments (1-based inclusive old line
  ranges plus a replacement) and renders either a real unified diff when the old
  lines are known, or one hunk per edit when only the edit itself is available.
  `for_write/3` renders a new file as all additions or diffs old and new content.

  Output is bounded to 2000 rows and 256 edits; malformed edits render a neutral
  message row instead of raising. All text is HTML-escaped.
  """

  @context 3
  @max_rows 2000
  @max_edits 256
  # Above this many DP cells the middle falls back to delete-all/add-all.
  @lcs_cap 250_000

  @doc "Renders an edit against optional old lines as a safe diff table."
  @spec for_edit(String.t(), [String.t()] | nil, term()) :: Phoenix.HTML.safe()
  def for_edit(path, old_lines, edits) when is_list(old_lines) do
    header = path_header(path)

    case normalize_edits(edits) do
      {:ok, edits, edits_truncated} ->
        old_lines = Enum.map(old_lines, &to_bin/1)
        ops = build_edit_ops(old_lines, edits)
        {rows, truncated} = render_hunks(ops)
        rows = maybe_truncated(rows, truncated or edits_truncated)
        {:safe, [header, table(rows)]}

      :error ->
        {:safe, [header, table([invalid_row()])]}
    end
  end

  def for_edit(path, _old_lines, edits) do
    header = path_header(path)

    case normalize_edits(edits) do
      {:ok, edits, edits_truncated} ->
        {rows, truncated} = render_nil_edits(edits)
        rows = maybe_truncated(rows, truncated or edits_truncated)
        {:safe, [header, table(rows)]}

      :error ->
        {:safe, [header, table([invalid_row()])]}
    end
  end

  @doc "Renders a file write against optional old content as a safe diff table."
  @spec for_write(String.t(), String.t() | :absent | nil, String.t()) :: Phoenix.HTML.safe()
  def for_write(path, old_content, content) when is_binary(old_content) do
    old_lines = old_content |> to_bin() |> split_lines()
    new_lines = content |> to_bin() |> split_lines()
    ops = diff_ops(old_lines, new_lines)
    {rows, truncated} = render_hunks(ops)
    {:safe, [path_header(path), table(maybe_truncated(rows, truncated))]}
  end

  def for_write(path, _old_content, content) do
    lines = content |> to_bin() |> split_lines()
    {rows, truncated} = render_absent_rows(lines)
    {:safe, [path_header(path), table(maybe_truncated(rows, truncated))]}
  end

  defp maybe_truncated(rows, true), do: rows ++ [truncated_row()]
  defp maybe_truncated(rows, false), do: rows

  # -- Edits ------------------------------------------------------------------

  defp normalize_edits(edits) when is_list(edits) do
    taken = Enum.take(edits, @max_edits + 1)

    {kept, truncated} =
      if length(taken) > @max_edits, do: Enum.split(taken, @max_edits), else: {taken, []}

    result =
      Enum.reduce_while(kept, [], fn edit, acc ->
        case normalize_edit(edit) do
          {:ok, normalized} -> {:cont, [normalized | acc]}
          :error -> {:halt, :error}
        end
      end)

    case result do
      :error -> :error
      list -> {:ok, Enum.reverse(list), truncated != []}
    end
  end

  defp normalize_edits(_edits), do: :error

  defp normalize_edit([start, stop, replacement])
       when is_integer(start) and is_integer(stop) and is_binary(replacement) do
    {:ok, {start, stop, String.replace_invalid(replacement)}}
  end

  defp normalize_edit({start, stop, replacement})
       when is_integer(start) and is_integer(stop) and is_binary(replacement) do
    {:ok, {start, stop, String.replace_invalid(replacement)}}
  end

  defp normalize_edit(_edit), do: :error

  defp plan_edits(edits, n) do
    edits
    |> Enum.sort_by(fn {start, stop, _replacement} -> {start, stop} end)
    |> Enum.reduce({[], 1}, fn {start, stop, replacement}, {acc, min_start} ->
      s = clamp(start, 1, n + 1)
      e = min(stop, n)

      cond do
        e < s ->
          if s >= min_start,
            do: {[{:insert, s, replacement} | acc], min_start},
            else: {acc, min_start}

        s >= min_start ->
          {[{:replace, s, e, replacement} | acc], e + 1}

        true ->
          {acc, min_start}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp clamp(value, low, high) do
    value |> max(low) |> min(high)
  end

  defp build_edit_ops(old_lines, edits) do
    n = length(old_lines)
    tuple = List.to_tuple(old_lines)
    planned = plan_edits(edits, n)

    {ops_rev, old_no, new_no} =
      Enum.reduce(planned, {[], 1, 1}, fn edit, {acc, old_no, new_no} ->
        case edit do
          {:insert, at, replacement} ->
            {acc, old_no, new_no} = emit_ctx(acc, tuple, old_no, at - 1, new_no)
            adds = split_lines(replacement)
            {acc, new_no} = emit_adds(acc, adds, old_no, new_no)
            {acc, old_no, new_no}

          {:replace, start, stop, replacement} ->
            {acc, _ctx_old_no, new_no} = emit_ctx(acc, tuple, old_no, start - 1, new_no)
            {acc, old_no, new_no} = emit_dels(acc, tuple, start, stop, new_no)
            adds = split_lines(replacement)
            {acc, new_no} = emit_adds(acc, adds, old_no, new_no)
            {acc, old_no, new_no}
        end
      end)

    {ops_rev, _old_no, _new_no} = emit_ctx(ops_rev, tuple, old_no, n, new_no)
    Enum.reverse(ops_rev)
  end

  defp emit_ctx(acc, _tuple, from, to, new_no) when from > to, do: {acc, from, new_no}

  defp emit_ctx(acc, tuple, from, to, new_no) do
    line = elem(tuple, from - 1)
    emit_ctx([{:ctx, from, new_no, line} | acc], tuple, from + 1, to, new_no + 1)
  end

  defp emit_dels(acc, _tuple, from, to, new_no) when from > to, do: {acc, from, new_no}

  defp emit_dels(acc, tuple, from, to, new_no) do
    line = elem(tuple, from - 1)
    emit_dels([{:del, from, new_no, line} | acc], tuple, from + 1, to, new_no)
  end

  defp emit_adds(acc, [], _old_anchor, new_no), do: {acc, new_no}

  defp emit_adds(acc, [line | rest], old_anchor, new_no) do
    emit_adds([{:add, old_anchor, new_no, line} | acc], rest, old_anchor, new_no + 1)
  end

  # -- Diff of two line lists -------------------------------------------------

  defp diff_ops(old_lines, new_lines) do
    {prefix_rev, old_rest, new_rest} = common_prefix(old_lines, new_lines, [])
    prefix = Enum.reverse(prefix_rev)
    {suffix, old_mid, new_mid} = common_suffix(old_rest, new_rest)
    prefix_len = length(prefix)

    {prefix_ops_rev, _o, _n} =
      Enum.reduce(prefix, {[], 1, 1}, fn line, {acc, o, n} ->
        {[{:ctx, o, n, line} | acc], o + 1, n + 1}
      end)

    mid_ops = lcs_ops(old_mid, new_mid)

    {mid_ops_rev, old_after, new_after} =
      Enum.reduce(mid_ops, {[], prefix_len + 1, prefix_len + 1}, fn {kind, line}, {acc, o, n} ->
        case kind do
          :ctx -> {[{:ctx, o, n, line} | acc], o + 1, n + 1}
          :del -> {[{:del, o, n, line} | acc], o + 1, n}
          :add -> {[{:add, o, n, line} | acc], o, n + 1}
        end
      end)

    {suffix_ops_rev, _o, _n} =
      suffix
      |> Enum.with_index()
      |> Enum.reduce({[], 0, 0}, fn {line, idx}, {acc, _o, _n} ->
        {[{:ctx, old_after + idx, new_after + idx, line} | acc], 0, 0}
      end)

    Enum.reverse(prefix_ops_rev) ++ Enum.reverse(mid_ops_rev) ++ Enum.reverse(suffix_ops_rev)
  end

  defp common_prefix([a | ar], [a | br], acc), do: common_prefix(ar, br, [a | acc])
  defp common_prefix(ar, br, acc), do: {acc, ar, br}

  defp common_suffix(old_lines, new_lines) do
    old_rev = Enum.reverse(old_lines)
    new_rev = Enum.reverse(new_lines)
    {suffix_rev, old_mid_rev, new_mid_rev} = common_prefix(old_rev, new_rev, [])
    {Enum.reverse(suffix_rev), Enum.reverse(old_mid_rev), Enum.reverse(new_mid_rev)}
  end

  defp lcs_ops(a, b) do
    la = length(a)
    lb = length(b)

    cond do
      la == 0 -> Enum.map(b, &{:add, &1})
      lb == 0 -> Enum.map(a, &{:del, &1})
      la * lb > @lcs_cap -> Enum.map(a, &{:del, &1}) ++ Enum.map(b, &{:add, &1})
      true -> lcs_dp(a, b, la, lb)
    end
  end

  defp lcs_dp(a, b, la, lb) do
    a_tuple = List.to_tuple(a)
    b_tuple = List.to_tuple(b)
    zero_row = :erlang.make_tuple(lb + 1, 0)
    rows_rev = build_lcs_rows(la - 1, lb, a_tuple, b_tuple, zero_row, [zero_row])
    rows = List.to_tuple(rows_rev)
    backtrack(0, 0, la, lb, a_tuple, b_tuple, rows, []) |> Enum.reverse()
  end

  defp build_lcs_rows(i, _lb, _a, _b, _next_row, acc) when i < 0, do: acc

  defp build_lcs_rows(i, lb, a, b, next_row, acc) do
    row = build_lcs_row(i, lb - 1, a, b, next_row, [0])
    build_lcs_rows(i - 1, lb, a, b, row, [row | acc])
  end

  defp build_lcs_row(_i, j, _a, _b, _next_row, acc) when j < 0, do: List.to_tuple(acc)

  defp build_lcs_row(i, j, a, b, next_row, acc) do
    value =
      if elem(a, i) == elem(b, j) do
        1 + elem(next_row, j + 1)
      else
        max(elem(next_row, j), hd(acc))
      end

    build_lcs_row(i, j - 1, a, b, next_row, [value | acc])
  end

  defp backtrack(i, j, m, n, _a, _b, _rows, acc) when i == m and j == n, do: acc

  defp backtrack(i, j, m, n, a, b, rows, acc) when i == m do
    backtrack(i, j + 1, m, n, a, b, rows, [{:add, elem(b, j)} | acc])
  end

  defp backtrack(i, j, m, n, a, b, rows, acc) when j == n do
    backtrack(i + 1, j, m, n, a, b, rows, [{:del, elem(a, i)} | acc])
  end

  defp backtrack(i, j, m, n, a, b, rows, acc) do
    cond do
      elem(a, i) == elem(b, j) ->
        backtrack(i + 1, j + 1, m, n, a, b, rows, [{:ctx, elem(a, i)} | acc])

      elem(elem(rows, i + 1), j) >= elem(elem(rows, i), j + 1) ->
        backtrack(i + 1, j, m, n, a, b, rows, [{:del, elem(a, i)} | acc])

      true ->
        backtrack(i, j + 1, m, n, a, b, rows, [{:add, elem(b, j)} | acc])
    end
  end

  # -- Hunk rendering ---------------------------------------------------------

  defp render_hunks([]), do: {[], false}

  defp render_hunks(ops) do
    ops_tuple = List.to_tuple(ops)
    size = tuple_size(ops_tuple)
    ranges = hunk_ranges(ops_tuple, size)

    {rows_rev, _count, truncated} =
      Enum.reduce_while(ranges, {[], 0, false}, fn {start, stop}, {acc, count, _trunc} ->
        case render_hunk(ops_tuple, start, stop, count, acc) do
          {:ok, acc, count} -> {:cont, {acc, count, false}}
          {:stop, acc, count} -> {:halt, {acc, count, true}}
        end
      end)

    {Enum.reverse(rows_rev), truncated}
  end

  defp hunk_ranges(_ops, 0), do: []

  defp hunk_ranges(ops, size) do
    {groups_rev, current} =
      Enum.reduce(0..(size - 1), {[], nil}, fn idx, {groups, current} ->
        {kind, _old_no, _new_no, _text} = elem(ops, idx)

        if kind == :ctx do
          {groups, current}
        else
          start = max(idx - @context, 0)
          stop = min(idx + @context, size - 1)

          case current do
            nil ->
              {groups, {start, stop}}

            {cur_start, cur_stop} ->
              if start <= cur_stop + 1 do
                {groups, {cur_start, max(cur_stop, stop)}}
              else
                {[{cur_start, cur_stop} | groups], {start, stop}}
              end
          end
        end
      end)

    case current do
      nil -> Enum.reverse(groups_rev)
      cur -> Enum.reverse([cur | groups_rev])
    end
  end

  defp render_hunk(_ops, _start, _stop, count, acc) when count >= @max_rows do
    {:stop, acc, count}
  end

  defp render_hunk(ops, start, stop, count, acc) do
    header = hunk_header(ops, start, stop)
    acc = [hunk_row(header) | acc]
    render_hunk_ops(ops, start, stop, count + 1, acc)
  end

  defp render_hunk_ops(_ops, idx, stop, count, acc) when idx > stop, do: {:ok, acc, count}

  defp render_hunk_ops(_ops, _idx, _stop, count, acc) when count >= @max_rows do
    {:stop, acc, count}
  end

  defp render_hunk_ops(ops, idx, stop, count, acc) do
    {kind, old_no, new_no, text} = elem(ops, idx)
    render_hunk_ops(ops, idx + 1, stop, count + 1, [row(kind, old_no, new_no, text) | acc])
  end

  defp hunk_header(ops, start, stop) do
    old_count = range_count(ops, start, stop, &(&1 != :add))
    new_count = range_count(ops, start, stop, &(&1 != :del))
    old_start = hunk_start(ops, start, stop, :old, old_count)
    new_start = hunk_start(ops, start, stop, :new, new_count)
    "@@ -#{old_start},#{old_count} +#{new_start},#{new_count} @@"
  end

  defp range_count(_ops, idx, stop, _fun) when idx > stop, do: 0

  defp range_count(ops, idx, stop, fun) do
    {kind, _old_no, _new_no, _text} = elem(ops, idx)
    count = if fun.(kind), do: 1, else: 0
    count + range_count(ops, idx + 1, stop, fun)
  end

  defp hunk_start(ops, start, stop, which, count) do
    {_kind, old_no, new_no, _text} = elem(ops, start)

    first =
      find_first_line_no(ops, start, stop, which) ||
        if(which == :old, do: old_no, else: new_no)

    if count == 0 do
      max(first - 1, 0)
    else
      first
    end
  end

  defp find_first_line_no(_ops, idx, stop, _which) when idx > stop, do: nil

  defp find_first_line_no(ops, idx, stop, which) do
    {kind, old_no, new_no, _text} = elem(ops, idx)

    cond do
      which == :old and kind != :add -> old_no
      which == :new and kind != :del -> new_no
      true -> find_first_line_no(ops, idx + 1, stop, which)
    end
  end

  # -- Transcript (old lines unknown) edits -----------------------------------

  defp render_nil_edits(edits) do
    {rows_rev, _count, truncated} =
      Enum.reduce_while(edits, {[], 0, false}, fn {start, stop, replacement}, {acc, count, _} ->
        if count >= @max_rows do
          {:halt, {acc, count, true}}
        else
          start = max(start, 1)
          stop = max(stop, start - 1)
          {header, adds} = nil_edit_parts(start, stop, replacement)
          acc = [hunk_row(header) | acc]
          count = count + 1

          case emit_add_rows(adds, start, count, acc) do
            {:ok, acc, count} -> {:cont, {acc, count, false}}
            {:stop, acc, count} -> {:halt, {acc, count, true}}
          end
        end
      end)

    {Enum.reverse(rows_rev), truncated}
  end

  defp nil_edit_parts(start, stop, replacement) do
    adds = split_lines(replacement)

    cond do
      stop < start ->
        {"@@ insert before #{start} @@", adds}

      replacement == "" ->
        {"@@ delete lines #{start}-#{stop} @@", []}

      true ->
        {"@@ lines #{start}-#{stop} @@", adds}
    end
  end

  defp emit_add_rows(adds, new_start, count, acc) do
    adds
    |> Enum.reduce_while({acc, count, new_start}, fn line, {acc, count, new_no} ->
      if count >= @max_rows do
        {:halt, {acc, :stop, new_no}}
      else
        {:cont, {[row(:add, 0, new_no, line) | acc], count + 1, new_no + 1}}
      end
    end)
    |> case do
      {acc, :stop, _new_no} -> {:stop, acc, @max_rows}
      {acc, count, _new_no} -> {:ok, acc, count}
    end
  end

  # -- Writes -----------------------------------------------------------------

  defp render_absent_rows(lines) do
    {rows_rev, _count, truncated} =
      Enum.reduce_while(lines, {[], 0, false}, fn line, {acc, count, _} ->
        if count >= @max_rows do
          {:halt, {acc, count, true}}
        else
          {:cont, {[row(:add, 0, count + 1, line) | acc], count + 1, false}}
        end
      end)

    {Enum.reverse(rows_rev), truncated}
  end

  # -- Markup -----------------------------------------------------------------

  defp path_header(path) do
    [~s(<div class="cc-diff-path">), escape(path), "</div>"]
  end

  defp table(rows) do
    [~s(<table class="cc-diff-body">), rows, "</table>"]
  end

  defp row(:add, _old_no, new_no, text) do
    [
      ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">),
      Integer.to_string(new_no),
      ~s(</td><td class="diff-sign">+</td><td class="diff-code">),
      escape(text),
      "</td></tr>"
    ]
  end

  defp row(:del, old_no, _new_no, text) do
    [
      ~s(<tr class="diff-row diff-del"><td class="diff-no">),
      Integer.to_string(old_no),
      ~s(</td><td class="diff-no"></td><td class="diff-sign">-</td><td class="diff-code">),
      escape(text),
      "</td></tr>"
    ]
  end

  defp row(:ctx, old_no, new_no, text) do
    [
      ~s(<tr class="diff-row diff-ctx"><td class="diff-no">),
      Integer.to_string(old_no),
      ~s(</td><td class="diff-no">),
      Integer.to_string(new_no),
      ~s(</td><td class="diff-sign"> </td><td class="diff-code">),
      escape(text),
      "</td></tr>"
    ]
  end

  defp hunk_row(text) do
    [
      ~s(<tr class="diff-row diff-hunk"><td class="diff-no" colspan="4">),
      escape(text),
      "</td></tr>"
    ]
  end

  defp truncated_row do
    [
      ~s(<tr class="diff-row diff-ctx"><td class="diff-no"></td><td class="diff-no"></td>),
      ~s(<td class="diff-sign"> </td><td class="diff-code">… truncated …</td></tr>)
    ]
  end

  defp invalid_row do
    [
      ~s(<tr class="diff-row diff-ctx"><td class="diff-no"></td><td class="diff-no"></td>),
      ~s(<td class="diff-sign"> </td><td class="diff-code">Invalid edit</td></tr>)
    ]
  end

  # -- Helpers ----------------------------------------------------------------

  defp split_lines(""), do: []
  defp split_lines(text), do: String.split(text, "\n")

  defp to_bin(text) when is_binary(text), do: String.replace_invalid(text)
  defp to_bin(_other), do: ""

  defp escape(text) do
    {:safe, escaped} = Phoenix.HTML.html_escape(to_bin(text))
    escaped
  end
end
