defmodule CosmoHost.Trading.MarketEvent do
  @moduledoc """
  Host-side mirror of the normalised market-event schema.

  The **Rust crate `trading_core` (`cosmo_host/native/trading_core`) is the
  normative schema source**; this struct mirrors its fields for host-side
  use (supervision, status surfaces, later waves). Where the two disagree,
  the Rust crate governs. This module deliberately carries no business
  logic beyond manifest verification (see `CosmoHost.Trading.Manifest` in
  this file) — normalisation, data-quality gates and archiving live in
  the Rust crate.

  Field parity with `trading_core::event::MarketEvent` (schema version 1):

    * `schema_version` — schema version (1).
    * `event_id` — deterministic id: `<source>:<scope>:<key>`.
    * `kind` — `"chain_block" | "chain_tx" | "chain_log" | "price_tick"`.
    * `source` — `sqd_portal | dia | pyth_hermes | coinmarketcap`.
    * `instrument` — asset symbol (`PLUME`, `BTC`, …).
    * `chain` — network the event describes.
    * `event_ts` — when the event happened at the source, unix seconds.
    * `ingest_ts` — when the component ingested it, unix seconds.
    * `confidence_bps` — confidence/quality, basis points 0–10_000.
    * `block` / `tx` / `log` / `price` — the kind's payload map, or nil.
  """

  @enforce_keys [
    :event_id,
    :kind,
    :source,
    :instrument,
    :chain,
    :event_ts,
    :ingest_ts,
    :confidence_bps
  ]
  defstruct schema_version: 1,
            event_id: nil,
            kind: nil,
            source: nil,
            instrument: nil,
            chain: nil,
            event_ts: nil,
            ingest_ts: nil,
            confidence_bps: nil,
            block: nil,
            tx: nil,
            log: nil,
            price: nil

  @type t :: %__MODULE__{
          schema_version: pos_integer(),
          event_id: String.t(),
          kind: String.t(),
          source: String.t(),
          instrument: String.t(),
          chain: String.t(),
          event_ts: integer(),
          ingest_ts: integer(),
          confidence_bps: non_neg_integer(),
          block: map() | nil,
          tx: map() | nil,
          log: map() | nil,
          price: map() | nil
        }
end

defmodule CosmoHost.Trading.Manifest do
  @moduledoc """
  Manifest verification for trading archives, in pure Elixir.

  A manifest (produced by the Rust crate's archive layer) carries the
  archive's `event_count` and the hex `sha256` of its canonical bytes.
  Verification recounts the non-empty lines and rehashes the exact bytes;
  both must match. This is the host-side check that an archive on disk is
  the archive its manifest claims — no other logic is duplicated here.
  """

  @doc """
  Verify `archive_bytes` (the exact JSONL content) against a manifest map
  with `"event_count"` and `"sha256"` keys (string keys, as decoded from
  the manifest JSON). Returns `:ok` or `{:error, reason}`.
  """
  @spec verify(binary(), map()) :: :ok | {:error, String.t()}
  def verify(archive_bytes, %{"event_count" => count, "sha256" => sha})
      when is_binary(archive_bytes) and is_integer(count) and is_binary(sha) do
    actual_count =
      archive_bytes
      |> String.split("\n")
      |> Enum.count(&(String.trim(&1) != ""))

    actual_sha =
      :crypto.hash(:sha256, archive_bytes)
      |> Base.encode16(case: :lower)

    cond do
      actual_count != count ->
        {:error, "event count mismatch: manifest #{count}, archive #{actual_count}"}

      actual_sha != sha ->
        {:error, "sha256 mismatch: manifest #{sha}, archive #{actual_sha}"}

      true ->
        :ok
    end
  end

  def verify(_archive_bytes, _manifest) do
    {:error, "manifest must carry integer event_count and string sha256"}
  end
end
