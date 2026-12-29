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

  # Compile-time test-build flag, following the host's data-mesh
  # precedent for test seams (`@test_build Mix.env() == :test`).
  @test_build Mix.env() == :test

  @doc """
  Drop every record in every table (test isolation). **Test-only
  (F-96):** in a non-test build this raises — a public, unguarded
  wipe of every storefront ETS table must not be reachable from
  production code or a future tool wiring mistake.
  """
  def reset do
    # Function.identity/1 keeps dialyzer from constant-folding the
    # compile-time flag (the data-mesh precedent, certifier.ex) —
    # without it the dev-build dialyzer run proves the raise branch
    # is the only branch and flags reset/0 as no_return.
    if Function.identity(@test_build) do
      Enum.each(@tables, fn table ->
        if :ets.whereis(table) != :undefined, do: :ets.delete_all_objects(table)
      end)

      :ok
    else
      raise RuntimeError,
            "StoreKeeper.reset/0 is a test-only seam (F-96) and is disabled in non-test builds"
    end
  end

  @impl true
  def init(:ok) do
    Enum.each(@tables, fn table ->
      :ets.new(table, [:named_table, :public, :set, read_concurrency: true])
    end)

    # With the Databend backend selected, create the §8 tables at
    # boot (idempotent DDL) — without this, ensure_tables/0 was
    # dead code and SQL-backed reads/writes had no tables to land
    # in. Best-effort: a ledger outage must not take the host down
    # with it; the SQL paths surface their own errors.
    if CosmoHost.Storefront.Ledger.sql_backend?() do
      _ = CosmoHost.Storefront.Ledger.ensure_tables()
    end

    {:ok, :ok}
  end
end
