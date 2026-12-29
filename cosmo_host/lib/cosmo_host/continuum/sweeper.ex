defmodule CosmoHost.Continuum.Sweeper do
  @moduledoc """
  The supervised sweep that makes the lease and the reaper real
  (continuum edge-case fixes W1, EC-1 / EC-9): every
  `:continuum_sweep_ms` (default 60 s) it runs
  `CosmoHost.Continuum.Lease.sweep/1` — a lapsed lease fires EXPIRE
  and the node reads `orphaned` on every surface — and
  `CosmoHost.Continuum.Reaper.sweep/1` — a record past its 7-day
  terminal TTL is closed cross-scope by STOP, with the evidence in
  the ledger.

  Without this process the mechanics would be advice: the census
  that motivated the wave existed because no mechanism noticed a
  dead executor. The sweeper is that mechanism, running inside the
  continuum tree, so a phantom becomes an orphaned node within one
  sweep of its lease lapsing — no human runs a census to find it.

  When the ledger plane is disabled (the test env) the sweeps have
  no nodes to enumerate and every tick is a no-op. Outcomes are
  logged, never silent: an expiry or a reaper close is exactly the
  kind of event the record exists to make visible.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum.{Lease, Reaper}

  @default_interval_ms 60_000

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @doc "Run one sweep now (the same work a tick does) and return both outcome lists."
  @spec sweep_now(keyword()) ::
          {:ok, %{expired: [tuple()], reaped: [tuple()]}} | {:error, term()}
  def sweep_now(opts \\ []) do
    opts = Keyword.put_new(opts, :prefix, sweep_prefix())

    # The two sweeps run independently: one failing must not discard
    # the other's already-recorded outcomes (review F-46 on
    # PR #418). Only when both fail does the caller see an error.
    case {Lease.sweep(opts), Reaper.sweep(opts)} do
      {{:ok, expired}, {:ok, reaped}} ->
        {:ok, %{expired: expired, reaped: reaped}}

      {{:ok, expired}, {:error, reason}} ->
        Logger.warning("continuum sweeper: reaper sweep failed: #{inspect(reason)}")
        {:ok, %{expired: expired, reaped: []}}

      {{:error, reason}, {:ok, reaped}} ->
        Logger.warning("continuum sweeper: lease sweep failed: #{inspect(reason)}")
        {:ok, %{expired: [], reaped: reaped}}

      {{:error, lease_reason}, {:error, reaper_reason}} ->
        {:error, {:sweeps_failed, lease_reason, reaper_reason}}
    end
  end

  # The enumeration scope: `:continuum_sweep_prefix` (default "" — the
  # whole ledger). A deployment (or a proof boot sharing the plane)
  # can scope the sweeper to one graph prefix without code changes.
  defp sweep_prefix do
    case Application.get_env(:cosmo_host, :continuum_sweep_prefix, "") do
      prefix when is_binary(prefix) -> prefix
      _ -> ""
    end
  end

  @impl true
  def init(_arg) do
    {:ok, %{interval_ms: interval_ms(), offset: 0}, {:continue, :schedule}}
  end

  @impl true
  def handle_continue(:schedule, state) do
    Process.send_after(self(), :sweep, state.interval_ms)
    {:noreply, state}
  end

  @impl true
  def handle_info(:sweep, state) do
    case sweep_now(offset: state.offset) do
      {:ok, %{expired: expired, reaped: reaped}} ->
        log_outcomes("lease expiry", expired)
        log_outcomes("reaper close", reaped)

      {:error, reason} ->
        Logger.warning("continuum sweeper: sweep failed: #{inspect(reason)}")
    end

    Process.send_after(self(), :sweep, state.interval_ms)
    # The enumeration window advances each tick so the bounded
    # sweep reaches every node over time (review F-43 on PR #418).
    {:noreply, %{state | offset: state.offset + sweep_max_nodes()}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp sweep_max_nodes do
    case Application.get_env(:cosmo_host, :continuum_sweep_max_nodes, 500) do
      n when is_integer(n) and n > 0 -> n
      _ -> 500
    end
  end

  defp interval_ms do
    case Application.get_env(:cosmo_host, :continuum_sweep_ms, @default_interval_ms) do
      ms when is_integer(ms) and ms > 0 -> ms
      _ -> @default_interval_ms
    end
  end

  defp log_outcomes(_kind, []), do: :ok

  defp log_outcomes(kind, outcomes) do
    Enum.each(outcomes, fn
      {:error, node_id, reason} ->
        Logger.warning("continuum sweeper: #{kind} failed for #{node_id}: #{inspect(reason)}")

      {_done, node_id, _record} ->
        Logger.info("continuum sweeper: #{kind}: #{node_id}")
    end)
  end
end
