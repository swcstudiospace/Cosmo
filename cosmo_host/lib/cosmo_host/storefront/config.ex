defmodule CosmoHost.Storefront.Config do
  @moduledoc """
  Storefront configuration (DESIGN §8 `storefront_config`): kill-rule
  thresholds, per-gate configurables, freshness windows — versioned
  rows in the ledger, never code constants that silently change.
  The shipped defaults below are the DESIGN's defaults; a `set/4`
  appends a new versioned row recording who set it and why, and the
  latest row for a key wins.

  Provenance of the defaults: kill-rule thresholds are DESIGN §2.4's
  shipped defaults; gate configurables (invoice age 180/365 days,
  10-unit minimum, account-health 200) are secondary-sourced and
  stay labelled as such until the W4.2 in-account verification
  replaces them (DESIGN §11).
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.Ledger

  @defaults %{
    "kill_thresholds" => %{
      "min_net_cents" => 500,
      "min_per_kg_cents" => 800,
      "margin_floor_bp" => 1000,
      "shape_price_cents" => 6000,
      "shape_gap_bp" => 2500,
      "stress_bp" => 500,
      "freight_near_zero_cents" => 100
    },
    "gate_defaults" => %{
      "invoice_max_age_days" => 180,
      "appeal_max_age_days" => 365,
      "invoice_min_units" => 10,
      "account_health_min" => 200
    },
    "gate_ttl_hours" => 24,
    "keepa_freshness_hours" => %{"price_rank" => 24, "history" => 168},
    "keepa_tokens_per_minute" => 20
  }

  @default_source %{
    "kill_thresholds" => "DESIGN §2.4 shipped defaults",
    "gate_defaults" => "secondary-sourced (DESIGN §3.2/§7.1) — verify in Seller Central at W4.2",
    "gate_ttl_hours" => "DESIGN §3.2 default TTL 24h",
    "keepa_freshness_hours" => "DESIGN §7 freshness windows",
    "keepa_tokens_per_minute" => "Keepa API Starter plan, 20 tokens/min (DESIGN §7)"
  }

  @doc "The shipped defaults (before any ledger row)."
  def defaults, do: @defaults

  @doc "The current value for a config key: latest ledger row, else the shipped default."
  def get(key) do
    case Ledger.filter("storefront_config", fn row -> row["key"] == key end) do
      [] ->
        @defaults[key]

      rows ->
        rows
        |> Enum.max_by(fn row -> row["config_version"] || 0 end)
        |> Map.get("value")
    end
  end

  @doc "The provenance note for a key's current value."
  def source_note(key) do
    case Ledger.filter("storefront_config", fn row -> row["key"] == key end) do
      [] ->
        @default_source[key]

      rows ->
        rows |> Enum.max_by(fn row -> row["config_version"] || 0 end) |> Map.get("source_note")
    end
  end

  @doc """
  Append a new versioned config row. Changing a threshold is a
  config change recorded in the ledger (DESIGN §2.4), not a code
  change.
  """
  def set(key, value, set_by, source_note) do
    version =
      Ledger.all("storefront_config")
      |> Enum.map(fn row -> row["config_version"] || 0 end)
      |> Enum.max(fn -> 0 end)
      |> Kernel.+(1)

    Ledger.insert("storefront_config", %{
      "config_version" => version,
      "key" => key,
      "value" => value,
      "set_by" => set_by,
      "set_at" => Continuum.iso_now(),
      "source_note" => source_note
    })
  end
end
