defmodule CosmoHost.Connections.Keepa.TokenBucket do
  @moduledoc """
  The Keepa token bucket (DESIGN §7): a single rate-limited queue
  for the whole toolset. Keepa tokens refill at the plan rate
  (API Starter: 20/min) and unused tokens expire after 60 minutes —
  there is no hoarding logic, just pacing: `take/1` either spends
  from the current balance or reports the wait, and callers treat
  exhaustion as degradation (history signal absent), never as a
  reason to bypass the bucket.
  """

  use GenServer

  @capacity_cap 1_200

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "The configured refill rate (tokens per minute)."
  def rate_per_minute do
    case Application.get_env(:cosmo_host, CosmoHost.Connections.Keepa, [])[:tokens_per_minute] do
      rate when is_integer(rate) and rate > 0 -> rate
      _ -> CosmoHost.Storefront.Config.get("keepa_tokens_per_minute") || 20
    end
  end

  @doc """
  Spend `n` tokens. `{:ok, balance}` or
  `{:error, :rate_limited, retry_after_ms}` when the bucket cannot
  cover the spend yet.
  """
  def take(n \\ 1) do
    GenServer.call(__MODULE__, {:take, n})
  end

  @doc "The current balance (after refill to now)."
  def balance do
    GenServer.call(__MODULE__, :balance)
  end

  @doc "Reset the bucket to full (tests)."
  def reset do
    GenServer.call(__MODULE__, :reset)
  end

  @impl true
  def init(_opts) do
    {:ok, %{tokens: rate_per_minute() * 1.0, last_refill: System.monotonic_time(:millisecond)}}
  end

  @impl true
  def handle_call({:take, n}, _from, state) do
    state = refill(state)

    if state.tokens >= n do
      {:reply, {:ok, floor(state.tokens - n)}, %{state | tokens: state.tokens - n}}
    else
      deficit = n - state.tokens
      retry_after_ms = ceil(deficit / (rate_per_minute() / 60_000))
      {:reply, {:error, :rate_limited, retry_after_ms}, state}
    end
  end

  def handle_call(:balance, _from, state) do
    state = refill(state)
    {:reply, floor(state.tokens), state}
  end

  def handle_call(:reset, _from, _state) do
    {:reply, :ok,
     %{tokens: rate_per_minute() * 1.0, last_refill: System.monotonic_time(:millisecond)}}
  end

  defp refill(state) do
    now = System.monotonic_time(:millisecond)
    elapsed_ms = now - state.last_refill
    # Tokens expire after 60 minutes: a bucket idle longer than the
    # expiry window refills only to one minute's rate, not an hour's.
    elapsed_ms = min(elapsed_ms, 60 * 60 * 1000)
    gained = elapsed_ms * (rate_per_minute() / 60_000)
    cap = min(rate_per_minute() * 60, @capacity_cap) * 1.0
    %{state | tokens: min(state.tokens + gained, cap), last_refill: now}
  end
end
