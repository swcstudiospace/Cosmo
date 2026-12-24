defmodule CosmoHost.SafeText do
  @moduledoc """
  The one shared sanitizer for text crossing to JSON/XML clients:
  invalid UTF-8 is replaced, error reasons are bounded to 500
  characters, and tuple/list reasons are only rendered when their
  parts are plain binaries/atoms/integers within a bounded depth
  and element count — anything else collapses to `"tool error"`.
  """

  require Logger

  @max_len 500
  @max_depth 10
  @max_parts 100

  @doc "Replace invalid UTF-8 sequences so `Jason.encode!/1` never raises."
  def sanitize_binary(value) when is_binary(value) do
    if String.valid?(value), do: value, else: String.replace_invalid(value, "?")
  end

  @doc """
  Bounded, UTF-8-safe rendering of an error `reason`: binaries are
  sanitized and truncated, atoms/exceptions keep their text, and
  safe tuples/lists (bounded depth/parts) are inspected within the
  limit. Unsafe shapes return `"tool error"`.
  """
  def reason(reason) when is_binary(reason),
    do: reason |> sanitize_binary() |> String.slice(0, @max_len)

  def reason(reason) when is_atom(reason),
    do: reason |> Atom.to_string() |> sanitize_binary() |> String.slice(0, @max_len)

  def reason(%_{} = reason) do
    if match?(%{__exception__: true}, reason) do
      reason |> Exception.message() |> sanitize_binary() |> String.slice(0, @max_len)
    else
      unsafe(reason)
    end
  end

  # Plain maps keep bounded diagnostic text (e.g. a served tool's
  # %{"detail" => ...}) when keys are plain scalars and values
  # pass the same safe_parts/3 walk as tuple/list reasons;
  # anything else collapses to "tool error" as before.
  def reason(reason) when is_map(reason) do
    # Thread one cumulative budget through every entry (key + value),
    # halting as soon as it is exhausted, so a huge all-safe map is
    # not fully walked before bounded_inspect/1 truncates it.
    safe_map? =
      match?(
        {:ok, _},
        Enum.reduce_while(reason, {:ok, @max_parts}, fn {k, v}, {:ok, budget} ->
          cond do
            not (is_binary(k) or is_atom(k) or is_integer(k)) -> {:halt, :error}
            budget <= 0 -> {:halt, :error}
            true ->
              case safe_parts(v, 0, budget - 1) do
                {:ok, remaining} -> {:cont, {:ok, remaining}}
                :error -> {:halt, :error}
              end
          end
        end)
      )

    if safe_map?, do: reason |> bounded_inspect() |> String.slice(0, @max_len), else: unsafe(reason)
  end

  def reason(reason) when is_tuple(reason) or is_list(reason) do
    case safe_parts(reason, 0, @max_parts) do
      {:ok, _remaining} -> reason |> bounded_inspect() |> String.slice(0, @max_len)
      :error -> unsafe(reason)
    end
  end

  def reason(reason), do: unsafe(reason)

  @doc "`inspect/1` bounded in materialised size, then sanitized and sliced."
  def bounded_inspect(term, max \\ @max_len) do
    term
    |> inspect(limit: @max_parts, printable_limit: @max_len)
    |> sanitize_binary()
    |> String.slice(0, max)
  rescue
    _ -> "tool error"
  end

  defp unsafe(reason) do
    Logger.warning("error (sanitized for clients): #{bounded_inspect(reason)}")
    "tool error"
  end

  # Bounded replacement for the old unbounded recursion: depth and
  # total leaf count are both capped before recursing further.
  defp safe_parts(_value, depth, _budget) when depth > @max_depth, do: :error

  defp safe_parts(value, _depth, budget)
       when (is_binary(value) or is_atom(value) or is_integer(value)) and budget > 0,
       do: {:ok, budget - 1}

  defp safe_parts(value, _depth, budget)
       when is_binary(value) or is_atom(value) or is_integer(value) or budget <= 0,
       do: :error

  defp safe_parts(value, depth, budget) when is_tuple(value) do
    safe_list(Tuple.to_list(value), depth, budget)
  end

  defp safe_parts(value, depth, budget) when is_list(value) do
    safe_list(value, depth, budget)
  end

  defp safe_parts(_value, _depth, _budget), do: :error

  defp safe_list([], _depth, budget), do: {:ok, budget}

  defp safe_list([head | tail], depth, budget) do
    case safe_parts(head, depth + 1, budget) do
      {:ok, remaining} -> safe_list(tail, depth, remaining)
      :error -> :error
    end
  end

  defp safe_list(improper_tail, depth, budget), do: safe_parts(improper_tail, depth + 1, budget)
end
