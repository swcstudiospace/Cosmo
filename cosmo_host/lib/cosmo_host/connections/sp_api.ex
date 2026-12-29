defmodule CosmoHost.Connections.SpApi do
  @moduledoc """
  The SP-API boundary (DESIGN §6): a private-developer, self-
  authorised app for Ove's own seller account, requesting exactly
  five roles — Product Listing, Pricing, Amazon Fulfillment,
  Inventory and Order Tracking, Finance and Accounting. No
  restricted/PII role is requested by default (§3.4.8).

  Credentials are a placeholder until Ove's W4 Decision: config
  keys exist from day one (`client_id`, `client_secret`,
  `refresh_token`, `marketplace`, sourced only from the server-side
  environment in `config/runtime.exs`, never committed, never
  passed as tool arguments, never logged). While any value is nil
  the toolset is in `paper` mode: this module reports
  `:not_configured`, `store_listing_submit` refuses naming the
  Decision, and every operation runs against fixtures through the
  injectable transport.

  The transport is injectable (the continuum node's test-seam
  precedent): `Application.get_env(:cosmo_host, :spapi_transport)`
  holds a fun of `(operation, params) -> {:ok, map} | {:error, _}`.
  With no transport and no credentials there is no fetch — the
  boundary says so rather than faking one.
  """

  @roles [
    "Product Listing",
    "Pricing",
    "Amazon Fulfillment",
    "Inventory and Order Tracking",
    "Finance and Accounting"
  ]

  @doc "The five SP-API roles this app requests — minimum-role as a compliance feature."
  def roles, do: @roles

  # The raw configuration NEVER leaves this module (it carries the
  # credential placeholders); the public surface is presence
  # booleans and the marketplace only.
  defp config do
    Application.get_env(:cosmo_host, __MODULE__, [])
  end

  # Presence means a non-empty value: an env var set to "" is an
  # absent credential, not a configured one.
  defp present?(value), do: is_binary(value) and value != ""

  @doc "True when every credential placeholder value is present (non-empty)."
  def configured? do
    cfg = config()
    present?(cfg[:client_id]) and present?(cfg[:client_secret]) and present?(cfg[:refresh_token])
  end

  @doc "Credential presence by key (booleans only, for `store_status`)."
  def credential_presence do
    cfg = config()

    %{
      "client_id" => present?(cfg[:client_id]),
      "client_secret" => present?(cfg[:client_secret]),
      "refresh_token" => present?(cfg[:refresh_token])
    }
  end

  @doc "The marketplace this app is bound to."
  def marketplace, do: config()[:marketplace] || "amazon.com.au"

  @doc "Toolset mode: paper until the credential placeholder is filled (the W4 Decision)."
  def mode, do: if(configured?(), do: "live", else: "paper")

  defp transport do
    Application.get_env(:cosmo_host, :spapi_transport)
  end

  defp call(operation, params) do
    case transport() do
      fun when is_function(fun, 2) ->
        fun.(operation, params)

      _ ->
        {:error, :not_configured}
    end
  end

  @doc "Catalog Items lookup by UPC/EAN/ISBN (fixture-shaped in paper mode)."
  def catalog_items_by_code(code) when is_binary(code) do
    call(:catalog_items, %{"code" => code, "marketplace" => marketplace()})
  end

  @doc "Product Fees estimate for a price/category (post-Decision live; fixture in paper mode)."
  def fees_estimate(params) when is_map(params) do
    call(:fees_estimate, Map.put(params, "marketplace", marketplace()))
  end

  @doc "Listings Restrictions for an ASIN — the live gating query (§3.2)."
  def listings_restrictions(asin) when is_binary(asin) do
    call(:listings_restrictions, %{"asin" => asin, "marketplace" => marketplace()})
  end

  @doc "Competitive pricing for an ASIN."
  def competitive_pricing(asin) when is_binary(asin) do
    call(:competitive_pricing, %{"asin" => asin, "marketplace" => marketplace()})
  end

  @doc "Submit a listing via Listings Items (post-Decision only; the caller enforces mode)."
  def submit_listing(payload) when is_map(payload) do
    call(:submit_listing, Map.put(payload, "marketplace", marketplace()))
  end
end
