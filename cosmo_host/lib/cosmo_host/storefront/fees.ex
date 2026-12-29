defmodule CosmoHost.Storefront.Fees do
  @moduledoc """
  Fee estimates (`store_fees_estimate`, DESIGN §4.2): an SP-API
  Product Fees estimate when credentials exist, superseding the
  table for that SKU with the delta recorded; otherwise the
  versioned AU fee-table estimate from the margin crate. The
  result always says which source produced it — a table estimate
  is never presented as a live one.
  """

  alias CosmoHost.Connections.SpApi
  alias CosmoHost.Storefront.Native

  defp req(args, name) do
    case args[name] do
      nil -> {:error, "#{name} is required"}
      value -> {:ok, value}
    end
  end

  @doc "Estimate referral + FBA fees for a category/price/weight/tier."
  def estimate(args) do
    with {:ok, category} <- req(args, "category"),
         {:ok, price} <- req(args, "price_cents"),
         {:ok, weight} <- req(args, "weight_grams"),
         {:ok, tier} <- req(args, "size_tier") do
      if SpApi.configured?() do
        spapi_estimate(args, category, price)
      else
        table_estimate(category, price, weight, tier, args)
      end
    end
  end

  defp spapi_estimate(args, category, price) do
    case SpApi.fees_estimate(%{
           "asin" => args["asin"],
           "category" => category,
           "price_cents" => price
         }) do
      {:ok, %{"referral_cents" => referral, "fba_cents" => fba} = response} ->
        {:ok,
         %{
           "tool" => "store_fees_estimate",
           "ok" => true,
           "source" => "spapi_estimate",
           "fees" => %{
             "referral_cents" => referral,
             "fba_cents" => fba,
             "total_fees_cents" => referral + fba
           },
           "spapi" => response
         }}

      {:ok, _other} ->
        {:error, "SP-API fees response carried no referral/FBA figures"}

      {:error, error} ->
        {:error, "SP-API fees estimate failed: #{inspect(error)}"}
    end
  end

  defp table_estimate(category, price, weight, tier, args) do
    case Native.call(&Native.Margin.fees_estimate/1, %{
           "category" => category,
           "price_cents" => price,
           "delivery_cents" => args["delivery_cents"] || 0,
           "size_tier" => tier,
           "weight_grams" => weight
         }) do
      {:ok, result} ->
        {:ok,
         %{
           "tool" => "store_fees_estimate",
           "ok" => true,
           "source" => "fee_table",
           "fee_table_version" => result["fee_table_version"],
           "fees" => %{
             "referral_cents" => result["referral_cents"],
             "fba_cents" => result["fba_cents"],
             "total_fees_cents" => result["total_fees_cents"]
           }
         }}

      {:error, error} ->
        {:error, error}
    end
  end
end
