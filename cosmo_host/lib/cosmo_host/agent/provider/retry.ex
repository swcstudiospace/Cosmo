defmodule CosmoHost.Agent.Provider.Retry do
  @moduledoc """
  Pure retry math for provider failures: bounded attempts, exponential backoff
  with configurable jitter (deterministic when jitter is 0), a maximum delay
  cap, and the provider's `Retry-After` floor when present.

  `decide/3` combines this with `CosmoHost.Agent.Provider.Failure`: permanent
  failures are never retried, context overflow routes to compaction, quota
  parks, and only transient failures are retried while attempts remain.
  """

  alias CosmoHost.Agent.Provider.Failure

  @default_base_ms 500
  @default_max_ms 30_000
  @default_max_attempts 5
  @default_jitter 0.5

  @type option ::
          {:base_ms, non_neg_integer()}
          | {:max_ms, non_neg_integer()}
          | {:max_attempts, non_neg_integer() | :infinity}
          | {:jitter, number()}
          | {:retry_after_ms, non_neg_integer() | nil}

  @spec defaults() :: map()
  def defaults do
    %{
      base_ms: @default_base_ms,
      max_ms: @default_max_ms,
      max_attempts: @default_max_attempts,
      jitter: @default_jitter
    }
  end

  @doc """
  The wait before retry number `attempt` (0-based), in milliseconds.

  The exponential ceiling is `base_ms * 2^attempt`, capped at `max_ms`. A
  fraction `jitter` of the ceiling (default half) is spread uniformly; with
  `jitter: 0` the result is exactly the ceiling. A positive `retry_after_ms`
  raises the wait to at least that value.
  """
  @spec delay(non_neg_integer(), keyword() | map()) :: non_neg_integer()
  def delay(attempt, opts \\ []) when is_integer(attempt) do
    attempt = max(attempt, 0)
    base = max(opt(opts, :base_ms, @default_base_ms), 0)
    max_ms = max(opt(opts, :max_ms, @default_max_ms), 0)
    ceiling = ceiling(base, max_ms, attempt)
    jitter = jitter(opt(opts, :jitter, @default_jitter))
    spread = trunc(ceiling * jitter)
    low = ceiling - spread

    computed =
      if spread <= 0,
        do: ceiling,
        else: low + :rand.uniform(spread + 1) - 1

    floor = opt(opts, :retry_after_ms, nil)

    if is_integer(floor) and floor > computed, do: floor, else: computed
  end

  @doc "Whether `attempt` (0-based) still has retries left under `max_attempts`."
  @spec within_attempts?(non_neg_integer(), keyword() | map()) :: boolean()
  def within_attempts?(attempt, opts \\ []) when is_integer(attempt) do
    case opt(opts, :max_attempts, @default_max_attempts) do
      :infinity -> true
      max when is_integer(max) and max >= 0 -> attempt < max
      nil -> attempt < @default_max_attempts
      _other -> attempt < @default_max_attempts
    end
  end

  @spec exhausted?(non_neg_integer(), keyword() | map()) :: boolean()
  def exhausted?(attempt, opts \\ []), do: not within_attempts?(attempt, opts)

  @doc "Plan a retry: `{:retry, wait_ms}` or `:exhausted`."
  @spec plan(non_neg_integer(), keyword() | map()) :: {:retry, non_neg_integer()} | :exhausted
  def plan(attempt, opts \\ []) do
    if within_attempts?(attempt, opts), do: {:retry, delay(attempt, opts)}, else: :exhausted
  end

  @doc """
  Route a provider reason with the retry policy.

  Returns `{:park, failure}` for quota, `{:compact, failure}` for context
  overflow, `{:fail, failure}` for permanent errors or exhausted attempts, and
  `{:retry, wait_ms}` for a transient failure that may be retried.
  """
  @spec decide(term(), non_neg_integer(), keyword() | map()) ::
          {:retry, non_neg_integer()} | {:park, map()} | {:compact, map()} | {:fail, map()}
  def decide(reason, attempt, opts \\ []) do
    failure = Failure.classify(reason)

    cond do
      failure.kind == :quota ->
        {:park, failure}

      failure.kind == :overflow ->
        {:compact, failure}

      not failure.retryable? ->
        {:fail, failure}

      true ->
        opts = put_opt(opts, :retry_after_ms, failure.retry_after_ms)

        case plan(attempt, opts) do
          {:retry, wait} -> {:retry, wait}
          :exhausted -> {:fail, failure}
        end
    end
  end

  defp ceiling(_base, 0, _attempt), do: 0
  defp ceiling(0, _max_ms, _attempt), do: 0

  defp ceiling(base, max_ms, attempt) do
    min(base * Integer.pow(2, min(attempt, 30)), max_ms)
  end

  defp jitter(value) when is_number(value), do: (value |> max(0) |> min(1)) * 1.0
  defp jitter(_value), do: @default_jitter

  defp opt(opts, key, default) when is_list(opts), do: Keyword.get(opts, key, default)

  defp opt(opts, key, default) when is_map(opts) do
    case Map.fetch(opts, key) do
      {:ok, value} -> value
      :error -> Map.get(opts, Atom.to_string(key), default)
    end
  end

  defp put_opt(opts, _key, nil), do: opts
  defp put_opt(opts, key, value) when is_list(opts), do: Keyword.put(opts, key, value)
  defp put_opt(opts, key, value) when is_map(opts), do: Map.put(opts, key, value)
end
