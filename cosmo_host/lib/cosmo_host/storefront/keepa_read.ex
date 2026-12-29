defmodule CosmoHost.Storefront.KeepaRead do
  @moduledoc """
  The Keepa read (`store_keepa_get`, DESIGN §7): serves the cached
  snapshot for an ASIN, fetching through the token bucket when the
  cache is stale. Absence degrades, never fails: the result carries
  `history_signal: "absent"` so callers score without history
  rather than guessing. When a `candidate_id` is given, a fresh
  snapshot is recorded as a candidate enrichment (§1.1).
  """

  alias CosmoHost.Connections.Keepa
  alias CosmoHost.Storefront.Scope

  def get(args) do
    asin = args["asin"]

    if not (is_binary(asin) and asin != "") do
      {:error, "asin must be a non-empty string"}
    else
      marketplace = args["marketplace"] || "amazon.com.au"

      case Keepa.get_product(asin, marketplace) do
        {:ok, snapshot} ->
          enrichment = maybe_enrich(args["candidate_id"], snapshot)

          {:ok,
           %{
             "tool" => "store_keepa_get",
             "ok" => true,
             "asin" => asin,
             "marketplace" => marketplace,
             "history_signal" => "present",
             "cached" => snapshot["cached"],
             "fetched_at" => snapshot["fetched_at"],
             "tokens_spent" => if(snapshot["cached"], do: 0, else: snapshot["tokens_spent"]),
             "summary" => snapshot["summary"],
             "enrichment" => enrichment
           }}

        {:error, :absent} ->
          {:ok, absent_result(asin, marketplace, "no Keepa subscription/transport configured")}

        {:error, :rate_limited, retry_after_ms} ->
          {:ok,
           absent_result(asin, marketplace, "Keepa token bucket exhausted")
           |> Map.put("retry_after_ms", retry_after_ms)}

        {:error, reason} ->
          {:ok, absent_result(asin, marketplace, "Keepa fetch failed: #{inspect(reason)}")}
      end
    end
  end

  defp absent_result(asin, marketplace, why) do
    %{
      "tool" => "store_keepa_get",
      "ok" => true,
      "asin" => asin,
      "marketplace" => marketplace,
      "history_signal" => "absent",
      "summary" => nil,
      "note" =>
        "Keepa is an enrichment, never a gate (DESIGN §7): #{why}. Candidates still scope and evaluate; forecasts that need rank steadiness are estimate-unavailable."
    }
  end

  defp maybe_enrich(nil, _snapshot), do: nil

  defp maybe_enrich(candidate_id, snapshot) do
    case Scope.record_enrichment(candidate_id, snapshot["summary"]) do
      {:ok, _} -> "recorded"
      {:error, error} -> error
    end
  end
end
