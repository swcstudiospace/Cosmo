defmodule CosmoHost.SafeText do
  @moduledoc """
  The one shared sanitizer for text crossing to JSON/XML clients:
  invalid UTF-8 is replaced, error reasons are bounded to 500
  characters *before* any rendering materialises them, and only
  plain binary/atom/exception reasons are rendered at all.
  Composite reasons (maps, tuples, lists, non-exception structs)
  collapse to `"tool error"` — an allowlist of parts cannot prove
  their content non-sensitive (paths, SQL, tokens), so they are
  logged by shape only, never by content.
  """

  require Logger

  @max_len 500
  @max_bytes @max_len * 4
  @max_depth 5
  @max_parts 100

  @doc "Replace invalid UTF-8 sequences so `Jason.encode!/1` never raises."
  def sanitize_binary(value) when is_binary(value) do
    if String.valid?(value), do: value, else: String.replace_invalid(value, "?")
  end

  defp bounded_text(value) when is_binary(value) do
    value
    |> binary_part(0, min(byte_size(value), @max_bytes))
    |> sanitize_binary()
    |> String.slice(0, @max_len)
  end

  @doc """
  Bounded, UTF-8-safe rendering of an error `reason`: binaries,
  atoms and exceptions keep their (truncated) text; every other
  shape collapses to `"tool error"` without rendering its content.
  """
  def reason(reason) when is_binary(reason), do: bounded_text(reason)

  def reason(reason) when is_atom(reason),
    do: reason |> Atom.to_string() |> bounded_text()

  def reason(%_{} = reason) do
    if match?(%{__exception__: true}, reason) do
      reason |> Exception.message() |> bounded_text()
    else
      unsafe(reason)
    end
  end

  def reason(reason), do: unsafe(reason)

  @doc "`inspect/1` bounded in materialised size, then sanitized and sliced."
  def bounded_inspect(term, max \\ @max_len) do
    {truncated, _remaining} = truncate_value(term, 0, @max_len)

    truncated
    |> inspect(limit: @max_parts, printable_limit: max)
    |> sanitize_binary()
    |> String.slice(0, max)
  rescue
    _ -> "tool error"
  end

  defp unsafe(reason) do
    Logger.warning("error (sanitized for clients): #{shape_of(reason)}")
    "tool error"
  end

  defp shape_of(reason) when is_map(reason) and not is_struct(reason),
    do: "map(size=#{map_size(reason)})"

  defp shape_of(%mod{}), do: "struct(#{inspect(mod)})"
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
      {kept, budget - byte_size(kept)}
    end
  end

  defp truncate_value(value, _depth, budget)
       when is_atom(value) or is_integer(value) or is_float(value),
       do: {value, budget}

  defp truncate_value(_value, depth, budget) when depth > @max_depth, do: {"...", budget}

  defp truncate_value(value, depth, budget) when is_list(value),
    do: truncate_list(value, depth, budget, [])

  defp truncate_value(value, depth, budget) when is_tuple(value) do
    {items, remaining} = value |> Tuple.to_list() |> truncate_list(depth, budget, [])
    {List.to_tuple(items), remaining}
  end

  defp truncate_value(%_{} = value, depth, budget) do
    {fields, remaining} = truncate_map(Map.from_struct(value), depth, budget)
    {Map.put(fields, :__struct__, value.__struct__), remaining}
  end

  defp truncate_value(value, depth, budget) when is_map(value),
    do: truncate_map(value, depth, budget)

  defp truncate_value(value, _depth, budget)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value),
       do: {inspect(value, limit: 1), budget}

  defp truncate_value(_value, _depth, budget), do: {"...", budget}

  defp truncate_list([], _depth, budget, acc), do: {Enum.reverse(acc), budget}

  defp truncate_list([head | tail], depth, budget, acc) when length(acc) < @max_parts do
    {truncated, remaining} = truncate_value(head, depth + 1, budget)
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
          {tk, b1} = truncate_value(key_text(k), depth + 1, budget)
          {tv, b2} = truncate_value(v, depth + 1, b1)
          {Map.put(acc, tk, tv), b2, n + 1}
        end
      end)

    {acc, remaining}
  end

  defp key_text(k) when is_binary(k), do: k
  defp key_text(k) when is_atom(k) or is_integer(k), do: to_string(k)
  defp key_text(_k), do: "..."
end
