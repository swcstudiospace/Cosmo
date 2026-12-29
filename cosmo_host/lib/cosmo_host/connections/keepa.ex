defmodule CosmoHost.Connections.Keepa do
  @moduledoc """
  The Keepa boundary (DESIGN §7): the only programmatic price /
  sales-rank / Buy Box / offer-count history feed, AU marketplace
  included. Plan tier at build: API Starter (20 tokens/min).

  Keepa is an **enrichment, never a gate**. Without it — no
  subscription, outage, tokens exhausted — candidates still scope,
  margin still evaluates and provenance/compliance still gate;
  scope scores carry `history_signal: "absent"` and forecasts that
  would have used rank steadiness are marked estimate-unavailable.
  This module therefore reports absence (`{:error, :absent}` /
  `{:error, :rate_limited, ms}`) instead of failing the caller.

  Raw responses are cached as immutable snapshot records
  (`storefront_keepa_snapshots`) with `fetched_at`, token cost and
  request fingerprint; reads inside the freshness window (default
  24 h for price/rank) are served from the cache and spend nothing.

  The API key is a server-side credential (runtime env only, never
  a tool argument, never logged). The transport is injectable —
  `Application.get_env(:cosmo_host, :keepa_transport)` holds a fun
  of `(asin, marketplace) -> {:ok, payload} | {:error, _}` — and
  with no transport configured the boundary reports absence rather
  than faking a fetch. Stock figures in a summary are a floor/probe,
  never exact inventory; sales are rank-inferred, never Amazon
  actuals (§7 caveat, carried into every summary).
  """

  alias CosmoHost.Connections.Keepa.TokenBucket
  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Config, Ledger}

  @doc "True when a transport is injected or an API key is configured."
  def available? do
    transport = Application.get_env(:cosmo_host, :keepa_transport)
    key = Application.get_env(:cosmo_host, __MODULE__, [])[:api_key]
    is_function(transport, 2) or (is_binary(key) and key != "")
  end

  defp transport, do: Application.get_env(:cosmo_host, :keepa_transport)

  @doc """
  The product snapshot for an ASIN: the fresh cache when inside
  the freshness window, else a paced fetch through the bucket.
  Returns `{:ok, snapshot}` where the snapshot is the ledger row
  (its `summary` carries the extracted fields), or a degradation
  error.
  """
  def get_product(asin, marketplace \\ "amazon.com.au") do
    case fresh_snapshot(asin, marketplace) do
      nil -> fetch(asin, marketplace)
      snapshot -> {:ok, Map.put(snapshot, "cached", true)}
    end
  end

  defp fresh_snapshot(asin, marketplace) do
    freshness_hours = Config.get("keepa_freshness_hours")["price_rank"] || 24

    cutoff =
      DateTime.utc_now()
      |> DateTime.add(-freshness_hours * 3600, :second)
      |> DateTime.to_iso8601()

    Ledger.filter("storefront_keepa_snapshots", fn s ->
      s["asin"] == asin and s["marketplace"] == marketplace and s["fetched_at"] > cutoff
    end)
    |> Enum.max_by(fn s -> s["fetched_at"] end, fn -> nil end)
  end

  defp fetch(asin, marketplace) do
    cond do
      # No transport means no fetch is possible in this build —
      # answer :absent BEFORE spending a bucket token (a key alone
      # cannot fetch; spending for an impossible fetch drains the
      # bucket and eventually misreports :rate_limited).
      not is_function(transport(), 2) ->
        {:error, :absent}

      true ->
        case TokenBucket.take(1) do
          {:ok, _balance} -> do_fetch(asin, marketplace)
          {:error, :rate_limited, retry_after_ms} -> {:error, :rate_limited, retry_after_ms}
        end
    end
  end

  defp do_fetch(asin, marketplace) do
    case transport() do
      fun when is_function(fun, 2) ->
        case fun.(asin, marketplace) do
          {:ok, payload} when is_map(payload) ->
            snapshot = %{
              "snapshot_id" =>
                "keepa-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower),
              "asin" => asin,
              "marketplace" => marketplace,
              "fetched_at" => Continuum.iso_now(),
              "tokens_spent" => 1,
              "request_fingerprint" =>
                :crypto.hash(:sha256, asin <> "|" <> marketplace) |> Base.encode16(case: :lower),
              "payload_ref" =>
                "sha256:" <>
                  (:crypto.hash(:sha256, Jason.encode!(payload)) |> Base.encode16(case: :lower)),
              "summary" => summarise(payload)
            }

            {:ok, _} = Ledger.insert("storefront_keepa_snapshots", snapshot)
            {:ok, Map.put(snapshot, "cached", false)}

          {:error, reason} ->
            {:error, reason}

          _other ->
            {:error, :absent}
        end

      _ ->
        # A key without an injected transport cannot fetch in this
        # build; report absence rather than pretending otherwise.
        {:error, :absent}
    end
  end

  @doc """
  Extract the summary fields a Keepa-shaped payload carries. The
  raw payload rides along under `payload` so the snapshot record
  holds what was actually returned.
  """
  def summarise(payload) do
    %{
      "current_price_cents" => payload["price_cents"] || payload["current_price_cents"],
      "buy_box_price_cents" => payload["buy_box_price_cents"],
      "sales_rank" => payload["sales_rank"],
      "offer_count" => payload["offer_count"],
      "history_points" => payload["history_points"] || [],
      "caveat" =>
        "stock figures are a floor/probe, never exact inventory; sales are rank-inferred, never Amazon actuals (DESIGN §7)",
      "payload" => payload
    }
  end

  @doc "Cache health for `store_status`: snapshot count and the newest fetch."
  def cache_health do
    snapshots = Ledger.all("storefront_keepa_snapshots")

    %{
      "snapshots" => length(snapshots),
      "newest_fetched_at" =>
        snapshots |> Enum.map(fn s -> s["fetched_at"] end) |> Enum.max(fn -> nil end),
      "token_balance" => TokenBucket.balance(),
      "tokens_per_minute" => TokenBucket.rate_per_minute()
    }
  end
end
