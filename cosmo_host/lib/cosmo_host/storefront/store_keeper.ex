defmodule CosmoHost.Storefront.StoreKeeper do
  @moduledoc """
  Owns the ETS tables behind `CosmoHost.Storefront.Ledger`'s local
  store. The keeper holds no data of its own — it exists so the
  tables outlive any single caller. One table per §8 ledger table,
  created empty at boot; records are string-keyed maps, the same
  shape the Databend backend reads and writes.

  The local store is the runtime backend whenever the continuum
  ledger is disabled (the unit suite, a ledger-less dev host). With
  the ledger enabled, `CosmoHost.Storefront.Ledger` writes through
  to the `storefront_*` Databend tables instead (DESIGN §8).
  """

  use GenServer

  @tables [
    :storefront_candidates,
    :storefront_candidate_events,
    :storefront_margin_evaluations,
    :storefront_provenance_records,
    :storefront_gate_checks,
    :storefront_compliance_checks,
    :storefront_listings,
    :storefront_listing_events,
    :storefront_tag_assignments,
    :storefront_tag_vocabulary,
    :storefront_upsell_plans,
    :storefront_keepa_snapshots,
    :storefront_config,
    :storefront_node_history
  ]

  @doc "The ETS table names this keeper owns."
  def tables, do: @tables

  def start_link(_arg) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @doc "Drop every record in every table (test isolation)."
  def reset do
    Enum.each(@tables, fn table ->
      if :ets.whereis(table) != :undefined, do: :ets.delete_all_objects(table)
    end)

    :ok
  end

  @impl true
  def init(:ok) do
    Enum.each(@tables, fn table ->
      :ets.new(table, [:named_table, :public, :set, read_concurrency: true])
    end)

    {:ok, :ok}
  end
end
