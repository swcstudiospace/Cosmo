defmodule CosmoHost.Agent.Provider.Usage do
  @moduledoc """
  Normalises and aggregates provider usage records.

  The canonical map keeps the existing `input` and `output` token fields and
  adds `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens` and
  `cost_usd` (`0` when a provider does not supply them). Provider maps may use
  atom or string keys, common provider aliases (`prompt_tokens`,
  `completion_tokens`, `cacheReadInputTokens`, ...), and nested reasoning
  details.
  """

  @fields [
    "input",
    "output",
    "cache_read_tokens",
    "cache_write_tokens",
    "reasoning_tokens",
    "cost_usd"
  ]

  @empty %{
    "input" => 0,
    "output" => 0,
    "cache_read_tokens" => 0,
    "cache_write_tokens" => 0,
    "reasoning_tokens" => 0,
    "cost_usd" => 0
  }

  @type t :: map()

  @spec fields() :: [String.t()]
  def fields, do: @fields

  @spec empty() :: t()
  def empty, do: @empty

  @doc "Normalise one provider usage map to the canonical token/cost fields."
  @spec normalize(map() | nil) :: t()
  def normalize(nil), do: @empty

  def normalize(usage) when is_map(usage) do
    %{
      "input" => tokens(usage, input_keys()),
      "output" => tokens(usage, output_keys()),
      "cache_read_tokens" => tokens(usage, cache_read_keys()),
      "cache_write_tokens" => tokens(usage, cache_write_keys()),
      "reasoning_tokens" => reasoning_tokens(usage),
      "cost_usd" => cost(usage)
    }
  end

  def normalize(_other), do: @empty

  @doc "Whether a provider map supplied a value for a canonical field."
  @spec provided?(map() | nil, :input | :output | String.t()) :: boolean()
  def provided?(usage, field) when is_map(usage) do
    keys =
      case to_string(field) do
        "input" -> input_keys()
        "output" -> output_keys()
        "cache_read_tokens" -> cache_read_keys()
        "cache_write_tokens" -> cache_write_keys()
        _ -> []
      end

    Enum.any?(keys, fn key ->
      case Map.fetch(usage, key) do
        {:ok, value} -> is_number(value)
        :error -> false
      end
    end)
  end

  def provided?(_usage, _field), do: false

  @doc "Add two usage maps, summing every canonical numeric field."
  @spec add(t() | map() | nil, t() | map() | nil) :: t()
  def add(left, right) do
    left = normalize(left)
    right = normalize(right)

    Map.new(@fields, fn field ->
      {field, add_value(left[field], right[field], field)}
    end)
  end

  @doc "Aggregate a list of usage maps."
  @spec aggregate([map()]) :: t()
  def aggregate(records) when is_list(records) do
    Enum.reduce(records, @empty, &add(&2, &1))
  end

  defp add_value(left, right, "cost_usd"), do: number(left) + number(right)

  defp add_value(left, right, _field),
    do: trunc_or_int(number(left) + number(right))

  defp trunc_or_int(value) when is_float(value) and value == trunc(value), do: trunc(value)
  defp trunc_or_int(value), do: value

  defp number(value) when is_number(value), do: value
  defp number(_value), do: 0

  defp tokens(usage, keys) do
    value = fetch_first(usage, keys)
    if is_number(value), do: max(round(value), 0), else: 0
  end

  defp cost(usage) do
    value =
      fetch_first(usage, [
        :cost_usd,
        "cost_usd",
        :costUsd,
        "costUsd",
        :total_cost_usd,
        "total_cost_usd",
        :cost,
        "cost"
      ])

    cond do
      is_number(value) ->
        value

      is_binary(value) ->
        case Float.parse(value) do
          {cost, _rest} when cost >= 0.0 -> cost
          _ -> 0
        end

      true ->
        0
    end
  end

  defp reasoning_tokens(usage) do
    direct =
      fetch_first(usage, [
        :reasoning_tokens,
        "reasoning_tokens",
        :reasoningTokens,
        "reasoningTokens"
      ])

    cond do
      is_number(direct) ->
        max(round(direct), 0)

      true ->
        nested =
          [
            :output_tokens_details,
            "output_tokens_details",
            :completion_tokens_details,
            "completion_tokens_details"
          ]
          |> Enum.find_value(fn key ->
            case Map.get(usage, key) do
              details when is_map(details) ->
                fetch_first(details, [
                  :reasoning_tokens,
                  "reasoning_tokens",
                  :reasoningTokens,
                  "reasoningTokens"
                ])

              _other ->
                nil
            end
          end)

        if is_number(nested), do: max(round(nested), 0), else: 0
    end
  end

  defp input_keys do
    [
      :input_tokens,
      "input_tokens",
      :prompt_tokens,
      "prompt_tokens",
      :inputTokens,
      "inputTokens",
      :input,
      "input"
    ]
  end

  defp output_keys do
    [
      :output_tokens,
      "output_tokens",
      :completion_tokens,
      "completion_tokens",
      :outputTokens,
      "outputTokens",
      :output,
      "output"
    ]
  end

  defp cache_read_keys do
    [
      :cache_read_tokens,
      "cache_read_tokens",
      :cacheReadTokens,
      "cacheReadTokens",
      :cache_read_input_tokens,
      "cache_read_input_tokens",
      :cacheReadInputTokens,
      "cacheReadInputTokens",
      :cacheRead,
      "cacheRead",
      :cache_read,
      "cache_read"
    ]
  end

  defp cache_write_keys do
    [
      :cache_write_tokens,
      "cache_write_tokens",
      :cacheWriteTokens,
      "cacheWriteTokens",
      :cache_creation_input_tokens,
      "cache_creation_input_tokens",
      :cacheCreationInputTokens,
      "cacheCreationInputTokens",
      :cacheWrite,
      "cacheWrite",
      :cache_write,
      "cache_write"
    ]
  end

  defp fetch_first(map, keys) when is_map(map) do
    Enum.find_value(keys, fn key ->
      case Map.fetch(map, key) do
        {:ok, value} when not is_nil(value) -> value
        _other -> nil
      end
    end)
  end
end
