defmodule CosmoHost.DataMesh.Activation do
  @moduledoc """
  The Data Mesh activation worker (50 logic upgrades, L-16).

  Until this worker, the mesh layer was inert in the running
  host: its registry tables were never created in production
  (A8 row-presence verification, L-14: both `continuum_data_*`
  tables absent while the kernel's four tables stand populated),
  and every non-test caller count was zero — products, contracts
  and releases existed only where a suite registered them against
  a seam.

  This worker is the layer's caller and supervision. It sits in
  the continuum tree beside `Flow`, `Reconciler` and `Sweeper`,
  and on start (and on a slow retry while held) it:

    1. ensures the registry tables exist (`Registry.ensure_tables/0`
       — additive, idempotent DDL, the layer's own path);
    2. registers the host's own first data product — the
       continuum ledger itself, product `continuum-ledger`,
       owner `cosmo-host` — the one product the host can name
       without inventing a domain: every other layer's evidence
       already lives in it.

  ## The registrar-token gate (named, not worked around)

  Live registration is credential-gated by the layer's own design
  (F-4/F-22): it requires the operator registrar token (app env
  `:data_mesh_registrar_token`, sourced from the server-side
  `DATA_MESH_REGISTRAR_TOKEN` environment variable in
  `config/runtime.exs` — never defaulted, never logged). While
  no token is configured, step 2 **holds**
  (`{:held, :registrar_token_unconfigured}`): the tables stand
  ensured, registration waits for the operator to provision the
  token, and the worker retries slowly so a later provisioning
  is picked up without a code change. The worker reads the
  configured token from app env and presents it in-process; the
  value never leaves the process.

  ## Failure surface (named first, per the programme's rule)

    * **Ledger disabled / plane unreachable** — the pass holds,
      logs, retries on a timer; the worker never crashes the
      tree for a plane fault.
    * **Product already registered** — `fetch_product/1` finds
      the row; registration is skipped. Boots are idempotent.
    * **Registration refused** (validation or authorization) —
      surfaced as the pass's error with the layer's own reason;
      held and retried like any other fault.

  Enablement follows the host's config-flag pattern
  (`config :cosmo_host, CosmoHost.DataMesh.Activation,
  enabled: …`), default **enabled** — L-16 is the activation.
  The flag is the hold switch for a deployment that must keep
  the mesh inert.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.DataMesh
  alias CosmoHost.DataMesh.Registry

  @product_id "continuum-ledger"
  @owner "cosmo-host"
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
  # Enablement + the activation pass

  @doc "Whether the host config enables mesh activation (default: true — see the moduledoc)."
  @spec enabled?() :: boolean()
  def enabled? do
    :cosmo_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:enabled, true)
  end

  @doc """
  One activation pass: ensure the registry tables, then the
  host's own product. Returns `:ok`, `{:held, reason}` (a
  condition a later retry may clear: disabled, plane down,
  registrar token not yet provisioned), or `{:error, reason}`
  (a refusal from the layer itself). Never raises for a plane
  fault.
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
         :ok <- ensure_product() do
      :ok
    else
      {:held, _} = held -> held
      {:error, _} = error -> error
      other -> {:error, other}
    end
  rescue
    e -> {:error, {:raised, e.__struct__}}
  end

  defp ensure_product do
    case Registry.fetch_product(@product_id) do
      {:ok, _row} ->
        :ok

      :none ->
        register_product()

      {:error, _} = error ->
        error
    end
  end

  defp register_product do
    case Application.get_env(:cosmo_host, :data_mesh_registrar_token) do
      token when is_binary(token) and token != "" ->
        case DataMesh.register_product(
               %{"product_id" => @product_id, "owner" => @owner},
               registrar_token: token
             ) do
          {:ok, _row} -> :ok
          {:error, _} = error -> error
        end

      _ ->
        {:held, :registrar_token_unconfigured}
    end
  end

  # ------------------------------------------------------------------
  # GenServer: run the pass on start; while held, retry slowly.
  # A landed pass is terminal-quiet — activation is a boot act,
  # not a loop.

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
          Logger.info("data mesh activation landed after #{state.attempts} held attempt(s)")
        end

        {:noreply, %{state | attempts: 0}}

      {:held, reason} ->
        Logger.warning(
          "data mesh activation held: #{inspect(reason)} (attempt #{state.attempts + 1}); retrying in #{div(@retry_ms, 1000)}s"
        )

        Process.send_after(self(), :activate, @retry_ms)
        {:noreply, %{state | attempts: state.attempts + 1}}

      {:error, reason} ->
        Logger.warning(
          "data mesh activation error: #{inspect(reason)} (attempt #{state.attempts + 1}); retrying in #{div(@retry_ms, 1000)}s"
        )

        Process.send_after(self(), :activate, @retry_ms)
        {:noreply, %{state | attempts: state.attempts + 1}}
    end
  end
end
