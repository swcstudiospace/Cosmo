defmodule CosmoHost.Storefront.Status do
  @moduledoc """
  Toolset status (`store_status`, DESIGN §4.2): the mode
  (paper/live), credential placeholder state as present/absent
  only — never a value — Keepa plan/cache health, the fee-table
  version, and headline counts.
  """

  alias CosmoHost.Connections.{Keepa, SpApi}
  alias CosmoHost.Storefront.{Ledger, Native}

  def status(_args) do
    fee_tables =
      case Native.decode(Native.Margin.fee_tables()) do
        {:ok, tables} -> tables
        {:error, _} -> %{}
      end

    {:ok,
     %{
       "tool" => "store_status",
       "ok" => true,
       "mode" => SpApi.mode(),
       "spapi" => %{
         "configured" => SpApi.configured?(),
         "credential_presence" => SpApi.credential_presence(),
         "marketplace" => SpApi.marketplace(),
         "roles_requested" => SpApi.roles()
       },
       "keepa" => Map.put(Keepa.cache_health(), "available", Keepa.available?()),
       "fee_table_version" => fee_tables["fee_table_version"],
       "fee_table_source" => fee_tables["source"],
       "counts" => %{
         "candidates" => length(Ledger.all("storefront_candidates")),
         "evaluations" => length(Ledger.all("storefront_margin_evaluations")),
         "listings" => length(Ledger.all("storefront_listings")),
         "upsell_plans" => length(Ledger.all("storefront_upsell_plans"))
       },
       "note" =>
         "mode is paper until Ove's W4 SP-API credential Decision fills the placeholder (DESIGN §6); credential values are never reported, only presence"
     }}
  end
end
