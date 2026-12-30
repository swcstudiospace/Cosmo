defmodule CosmoHost.EventCurrents.Activation do
  @moduledoc """
  The Event Currents activation worker (50 logic upgrades, L-15).

  Until this worker, the currents layer was inert in the running
  host: its registry tables were never created in production
  (A8 row-presence verification, L-14: all three
  `continuum_current_*` tables absent while the kernel's four
  tables stand populated), and nothing created streams,
  subscriptions or epochs — the only live touchpoint was the
  Driver's LAND pre-check consulting `EventCurrents.Checkpoint`
  for epoch nodes nothing could create.

  This worker is the layer's caller and supervision. It sits in
  the continuum tree beside `Flow`, `Reconciler` and `Sweeper`,
  and on start (and on a slow retry while held) it:

    1. ensures the registry tables exist (`Registry.ensure_tables/0`
       — additive, idempotent DDL, the layer's own path);
    2. defines the host's own lifecycle stream if absent — stream
       `continuum`, subject pattern `continuum.machine.>`, the
       subjects the Driver already publishes every continuum
       lifecycle transition to (design §3's (a)/(b) split: this
       layer describes that stream; the payload traffic itself
       stays on JetStream and is never written here);
    3. drives the host's own subscription node
       (`event-currents/continuum/sub-host`) to `ACTIVATE` if it
       is not already active, so a live subscription exists for
       epochs to be opened against.

  ## Failure surface (named first, per the programme's rule)

    * **Ledger disabled / plane unreachable** — the pass holds
      (`{:held, reason}`), logs, and retries on a timer. The
      worker never crashes the tree for a plane fault: every
      step's error is a value, and the GenServer only ever
      schedules its next attempt.
    * **Stream already defined** — `fetch_stream/1` finds the
      row; definition is skipped. Boots are idempotent.
    * **Subscription already active** — the node's state is read
      first; `ACTIVATE` is driven only from `proposed`.
    * **Definition refused** (owner/pattern validation in
      `define_stream/2`) — surfaced as the pass's error, held and
      retried like any other fault; the attrs are static, so a
      refusal here is a code defect, not a runtime condition, and
      it stays loud in the log until fixed.

  Enablement follows the host's config-flag pattern
  (`config :cosmo_host, CosmoHost.EventCurrents.Activation,
  enabled: …`). The default is **enabled**: L-15 is the
  activation, not a readiness sketch. The flag is the hold
  switch — set it `false` to keep the layer inert on a given
  deployment without a code change.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum.{Ledger, Machine, Node}
  alias CosmoHost.EventCurrents
  alias CosmoHost.EventCurrents.Registry

  @stream_id "continuum"
  @subject_pattern "continuum.machine.>"
  @retention "limits"
  @owner "cosmo-host"
  @consumer "host"
  @retry_ms 30_000

  # ------------------------------------------------------------------
  # Supervision

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, restart: :permanent}
  end

  # ------------------------------------------------------------------
  # Enablement + the activation pass (pure of process state; the
  # GenServer below is only its supervised, retrying caller)

  @doc "Whether the host config enables currents activation (default: true — see the moduledoc)."
  @spec enabled?() :: boolean()
  def enabled? do
    :cosmo_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:enabled, true)
  end

  @doc """
  One activation pass: ensure the registry tables, the host
  lifecycle stream, and the host subscription, in that order.
  Returns `:ok`, `{:held, reason}` (a condition a later retry may
  clear: disabled, plane down), or `{:error, reason}` (a refusal
  from the layer itself). Never raises for a plane fault.
  """
  @spec activate() :: :ok | {:held, term()} | {:error, term()}
  def activate do
    cond do
      not enabled?() -> {:held, :activation_disabled}
      not Ledger.enabled?() -> {:held, :ledger_disabled}
      true -> do_activate()
    end
  end

  defp do_activate do
    with :ok <- Registry.ensure_tables(),
         :ok <- ensure_stream(),
         :ok <- ensure_subscription() do
      :ok
    else
      {:error, _} = error -> error
      other -> {:error, other}
    end
  rescue
    e -> {:error, {:raised, e.__struct__}}
  end

  defp ensure_stream do
    case Registry.fetch_stream(@stream_id) do
      {:ok, _row} ->
        :ok

      :none ->
        case EventCurrents.define_stream(%{
               "stream_id" => @stream_id,
               "subject_pattern" => @subject_pattern,
               "retention" => @retention,
               "owner" => @owner
             }) do
          {:ok, _row} -> :ok
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp ensure_subscription do
    node_id = EventCurrents.subscription_node(@stream_id, @consumer)

    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        case Node.read(node_id) do
          {:ok, machine} ->
            if Machine.state(machine) == "active",
              do: :ok,
              else: drive_activate(node_id)

          _ ->
            drive_activate(node_id)
        end

      nil ->
        drive_activate(node_id)
    end
  end

  defp drive_activate(node_id) do
    case EventCurrents.transition(node_id, %{"type" => "ACTIVATE"}) do
      {:ok, _record} -> :ok
      {:refused, _why} -> {:error, {:subscription_not_activated, node_id}}
      {:error, _} = error -> error
      other -> {:error, other}
    end
  end

  # ------------------------------------------------------------------
  # GenServer: run the pass on start; while held, retry slowly.
  # A landed pass is terminal-quiet — activation is a boot act,
  # not a loop (continuums, not loops: the pass re-runs only when
  # the tree restarts this worker).

  @impl true
  def init(_opts), do: {:ok, %{attempts: 0}, {:continue, :activate}}

  @impl true
  def handle_continue(:activate, state), do: run_pass(state)

  @impl true
  def handle_info(:activate, state), do: run_pass(state)

  def handle_info(_other, state), do: {:noreply, state}

  defp run_pass(state) do
    case activate() do
      :ok ->
        if state.attempts > 0 do
          Logger.info("event currents activation landed after #{state.attempts} held attempt(s)")
        end

        {:noreply, %{state | attempts: 0}}

      {tag, reason} when tag in [:held, :error] ->
        Logger.warning(
          "event currents activation #{tag}: #{inspect(reason)} (attempt #{state.attempts + 1}); retrying in #{div(@retry_ms, 1000)}s"
        )

        Process.send_after(self(), :activate, @retry_ms)
        {:noreply, %{state | attempts: state.attempts + 1}}
    end
  end
end
