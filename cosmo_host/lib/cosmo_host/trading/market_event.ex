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

  This mirror applies the **same verdict rules** as the Rust verifier
  (`trading_core::archive::verify_archive`) — PR #246 findings F-9 and
  F-12: the two implementations must agree on every manifest, so an
  archive the Rust verifier rejects can never be laundered through the
  host-side check. In order:

    1. `event_count` and the hex `sha256` of the canonical bytes.
    2. The manifest's `"dq"` summary against a recomputation of the
       data-quality gates over the archive's events (a missing `"dq"`
       reads as all-zero, exactly like the Rust `#[serde(default)]`).
    3. The completeness attestation, when present and non-empty,
       against the archive's actual per-source counts: each entry's
       `"events"` and `"received"` must match the payloads, and a
       `"complete"` entry must have `"received" == "expected"` where an
       expected count exists.
    4. For a manifest claiming `"verified" => true`: a non-empty,
       all-complete, archive-consistent attestation covering every
       source in the archive, over a DQ-clean event set (zero stale,
       block-gap, price-disagreement and chain-link-break flags).

  Trust boundary (F-13): verification proves the archive's internal
  consistency against its payloads, not the authenticity of the
  payloads' origin — nothing here is signed. Origin trust rests on
  per-source provenance plus these DQ gates.
  """

  # Per-feed freshness bounds in seconds, mirroring
  # `trading_core::quality::freshness_bound_secs`.
  @freshness_bounds %{"pyth_hermes" => 120, "dia" => 900, "coinmarketcap" => 1_800}
  # Mirrors `DEFAULT_PRICE_TOLERANCE_BPS` / `DEFAULT_PRICE_WINDOW_SECS`.
  @price_tolerance_bps 500
  @price_window_secs 300

  @doc """
  Verify `archive_bytes` (the exact JSONL content) against a manifest map
  (string keys, as decoded from the manifest JSON). Returns `:ok` or
  `{:error, reason}`.
  """
  @spec verify(binary(), map()) :: :ok | {:error, String.t()}
  def verify(archive_bytes, %{"event_count" => count, "sha256" => sha} = manifest)
      when is_binary(archive_bytes) and is_integer(count) and is_binary(sha) do
    lines =
      archive_bytes
      |> String.split("\n")
      |> Enum.reject(&(String.trim(&1) == ""))

    actual_sha =
      :crypto.hash(:sha256, archive_bytes)
      |> Base.encode16(case: :lower)

    with :ok <- check_count(count, length(lines)),
         :ok <- check_sha(sha, actual_sha),
         {:ok, events} <- decode_events(lines),
         :ok <- check_dq(manifest, events),
         :ok <- check_attestation(events, manifest),
         :ok <- check_verified_claim(manifest, events) do
      :ok
    end
  end

  def verify(_archive_bytes, _manifest) do
    {:error, "manifest must carry integer event_count and string sha256"}
  end

  defp check_count(count, actual) do
    if count == actual do
      :ok
    else
      {:error, "event count mismatch: manifest #{count}, archive #{actual}"}
    end
  end

  defp check_sha(sha, actual) do
    if sha == actual do
      :ok
    else
      {:error, "sha256 mismatch: manifest #{sha}, archive #{actual}"}
    end
  end

  defp decode_events(lines) do
    lines
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {line, lineno}, {:ok, acc} ->
      case Jason.decode(line) do
        {:ok, %{} = ev} -> {:cont, {:ok, [ev | acc]}}
        _ -> {:halt, {:error, "archive line #{lineno}: not a JSON object"}}
      end
    end)
    |> case do
      {:ok, events} -> {:ok, Enum.reverse(events)}
      error -> error
    end
  end

  # --- Data-quality recomputation (mirrors `summarise_dq`) -----------

  defp dq_summary(events) do
    now = events |> Enum.map(&Map.get(&1, "ingest_ts", 0)) |> Enum.max(fn -> 0 end)

    %{
      "stale" => count_stale(events, now),
      "block_gap" => count_block_gaps(events),
      "price_disagreement" => count_disagreements(events),
      "chain_link_break" => count_link_breaks(events)
    }
  end

  defp count_stale(events, now) do
    Enum.count(events, fn ev ->
      ev["kind"] == "price_tick" and
        case @freshness_bounds[ev["source"]] do
          nil -> false
          bound -> now - Map.get(ev, "event_ts", 0) > bound
        end
    end)
  end

  defp blocks_by_chain(events) do
    events
    |> Enum.filter(&(&1["kind"] == "chain_block"))
    |> Enum.group_by(& &1["chain"])
    |> Map.values()
    |> Enum.map(fn blocks ->
      Enum.sort_by(blocks, &block_number/1)
    end)
  end

  defp block_number(ev), do: get_in(ev, ["block", "number"]) || 0

  defp count_block_gaps(events) do
    events
    |> blocks_by_chain()
    |> Enum.flat_map(fn blocks ->
      blocks
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.filter(fn [a, b] -> block_number(b) > block_number(a) + 1 end)
    end)
    |> length()
  end

  defp count_link_breaks(events) do
    events
    |> blocks_by_chain()
    |> Enum.flat_map(fn blocks ->
      blocks
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.filter(fn [a, b] ->
        block_number(b) == block_number(a) + 1 and
          not is_nil(get_in(b, ["block", "parent_hash"])) and
          get_in(b, ["block", "parent_hash"]) != get_in(a, ["block", "hash"])
      end)
    end)
    |> length()
  end

  defp count_disagreements(events) do
    events
    |> Enum.filter(&(&1["kind"] == "price_tick"))
    |> Enum.group_by(& &1["instrument"])
    |> Map.values()
    |> Enum.flat_map(fn ticks ->
      for {a, i} <- Enum.with_index(ticks),
          b <- Enum.drop(ticks, i + 1),
          a["source"] != b["source"],
          abs(Map.get(a, "event_ts", 0) - Map.get(b, "event_ts", 0)) <=
            @price_window_secs,
          disagreement?(a, b) do
        1
      end
    end)
    |> length()
  end

  defp disagreement?(a, b) do
    with {:ok, pa} <- price_value(a),
         {:ok, pb} <- price_value(b),
         true <- pa > 0 and pb > 0 do
      lo = min(pa, pb)
      hi = max(pa, pb)
      round((hi - lo) / lo * 10_000) > @price_tolerance_bps
    else
      _ -> false
    end
  end

  defp price_value(ev) do
    case get_in(ev, ["price", "price"]) do
      s when is_binary(s) ->
        case Float.parse(s) do
          {f, ""} -> {:ok, f}
          _ -> :error
        end

      n when is_number(n) ->
        {:ok, n * 1.0}

      _ ->
        :error
    end
  end

  defp check_dq(manifest, events) do
    recorded =
      case manifest["dq"] do
        %{} = dq ->
          %{
            "stale" => Map.get(dq, "stale", 0),
            "block_gap" => Map.get(dq, "block_gap", 0),
            "price_disagreement" => Map.get(dq, "price_disagreement", 0),
            "chain_link_break" => Map.get(dq, "chain_link_break", 0)
          }

        _ ->
          %{"stale" => 0, "block_gap" => 0, "price_disagreement" => 0, "chain_link_break" => 0}
      end

    recomputed = dq_summary(events)

    if recorded == recomputed do
      :ok
    else
      {:error,
       "dq summary mismatch: manifest #{inspect(recorded)}, archive recomputed #{inspect(recomputed)}"}
    end
  end

  # --- Completeness attestation cross-checks (F-7) -------------------

  defp received_units(events, "sqd_portal") do
    Enum.count(events, &(&1["source"] == "sqd_portal" and &1["kind"] == "chain_block"))
  end

  defp received_units(events, source) do
    Enum.count(events, &(&1["source"] == source))
  end

  defp check_attestation(events, %{"completeness" => completeness})
       when is_list(completeness) and completeness != [] do
    Enum.reduce_while(completeness, :ok, fn entry, :ok ->
      source = entry["source"]
      actual_events = Enum.count(events, &(&1["source"] == source))
      units = received_units(events, source)

      cond do
        Map.get(entry, "events", 0) != actual_events ->
          {:halt,
           {:error,
            "completeness attestation inconsistent with archive: source #{source} claims #{Map.get(entry, "events", 0)} events, archive holds #{actual_events}"}}

        entry["received"] != units ->
          {:halt,
           {:error,
            "completeness attestation inconsistent with archive: source #{source} claims received #{entry["received"]}, archive holds #{units}"}}

        entry["complete"] == true and not is_nil(entry["expected"]) and
            entry["expected"] != entry["received"] ->
          {:halt,
           {:error,
            "completeness attestation inconsistent: source #{source} is marked complete but expected #{entry["expected"]} != received #{entry["received"]}"}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp check_attestation(_events, _manifest), do: :ok

  # --- The `verified` claim (F-6/F-7/F-9/F-12/F-14) ------------------

  defp check_verified_claim(%{"verified" => true} = manifest, events) do
    completeness = manifest["completeness"]

    cond do
      not is_list(completeness) or completeness == [] or
          Enum.any?(completeness, &(&1["complete"] != true)) ->
        {:error,
         "manifest claims verified but its completeness attestation is missing or incomplete"}

      not covered?(events, completeness) ->
        {:error,
         "manifest claims verified but its completeness attestation does not cover every source in the archive"}

      not dq_clean?(events) ->
        {:error,
         "manifest claims verified but the archive fails data-quality gates: #{inspect(dq_summary(events))}"}

      true ->
        :ok
    end
  end

  defp check_verified_claim(_manifest, _events), do: :ok

  defp covered?(events, completeness) do
    attested = MapSet.new(Enum.map(completeness, & &1["source"]))

    events
    |> Enum.map(& &1["source"])
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
    |> MapSet.subset?(attested)
  end

  defp dq_clean?(events) do
    events |> dq_summary() |> Map.values() |> Enum.all?(&(&1 == 0))
  end
end
