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
    2. Every archive line must decode to a schema-valid event
       (round 3, F-17): the provenance envelope's required fields with
       their types, `kind` in the closed enum, and the kind's payload
       present with its required typed fields — the same essentials
       the Rust verifier enforces deserialising into `MarketEvent`.
    3. The manifest's `"dq"` summary against a recomputation of the
       data-quality gates over the archive's events (a missing `"dq"`
       reads as all-zero, exactly like the Rust `#[serde(default)]`;
       the gates include the round-3 rules: a missing `parent_hash`
       inside a contiguous range is a chain-link break (F-18), and
       duplicated block numbers are counted (F-19)).
    4. The completeness attestation, when present and non-empty,
       against the archive's actual per-source counts: each entry's
       `"events"` and `"received"` must match the payloads, and a
       `"complete"` entry must have `"received" == "expected"` where an
       expected count exists. Malformed entries — non-objects or
       wrongly typed fields — yield `{:error, ...}`, never a raise
       (round 3, F-21).
    5. For a manifest claiming `"verified" => true`: a non-empty,
       all-complete, archive-consistent attestation covering every
       source in the archive, over a DQ-clean event set (zero stale,
       block-gap, price-disagreement, chain-link-break and
       duplicate-block flags).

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

    with :ok <- check_manifest_shape(manifest),
         :ok <- check_count(count, length(lines)),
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

  # W7 (PR #246 F-30): Rust cannot even deserialise a manifest
  # whose typed fields carry the wrong JSON types, but the
  # mirror's verify/2 pattern-matched only event_count/sha256
  # and read the rest leniently — a non-list completeness, a
  # string `verified` flag or a non-map dq passed here as long
  # as the manifest did not claim verified. Every known field,
  # when present, must carry the type the Rust Manifest struct
  # declares. (Unknown keys are ignored, exactly like serde.)
  # PR #277 F-1/F-4: the bounds are Rust's fixed widths —
  # schema_version is u32, the window stamps are i64, counts are
  # usize (u64 here) — and completeness entries carry the
  # SourceCompleteness shape, not just a list type. A value
  # outside its Rust width fails deserialisation there, so it
  # fails here too.
  @u32_range 0..4_294_967_295
  @i64_range -9_223_372_036_854_775_808..9_223_372_036_854_775_807
  @u64_range 0..18_446_744_073_709_551_615

  defp check_manifest_shape(manifest) do
    if not Map.has_key?(manifest, "schema_version") do
      {:error, "manifest field \"schema_version\" is missing"}
    else
      check_manifest_fields(manifest)
    end
  end

  defp check_manifest_fields(manifest) do
    checks = [
      {"schema_version", fn v -> is_integer(v) and v in @u32_range end},
      {"first_event_ts", fn v -> is_nil(v) or (is_integer(v) and v in @i64_range) end},
      {"last_event_ts", fn v -> is_nil(v) or (is_integer(v) and v in @i64_range) end},
      {"verified", &is_boolean/1},
      {"completeness", fn v -> is_list(v) and Enum.all?(v, &valid_completeness_entry?/1) end},
      {"dq", fn v -> is_map(v) and valid_dq_shape?(v) end}
    ]

    Enum.reduce_while(checks, :ok, fn {key, type?}, :ok ->
      case Map.fetch(manifest, key) do
        :error ->
          {:cont, :ok}

        {:ok, value} ->
          if type?.(value) do
            {:cont, :ok}
          else
            {:halt, {:error, "manifest field #{inspect(key)} has the wrong type"}}
          end
      end
    end)
  end

  # PR #277 F-5: serde ignores unknown struct fields, so the
  # dq check constrains only the five known DqSummary counts
  # (when present) and leaves other keys alone — constraining
  # every value in the map would reject manifests Rust accepts.
  @dq_keys ~w(stale block_gap price_disagreement chain_link_break duplicate_block)

  defp valid_dq_shape?(dq) do
    Enum.all?(@dq_keys, fn key ->
      not Map.has_key?(dq, key) or (is_integer(dq[key]) and dq[key] in @u64_range)
    end)
  end

  # PR #277 F-6: serde REQUIRES every SourceCompleteness field
  # without a default — source, expected (nullable), received,
  # complete, detail must be present with the right types;
  # only `events` carries a serde default and may be absent.
  defp valid_completeness_entry?(entry) when is_map(entry) do
    int_or_nil = fn v -> is_nil(v) or (is_integer(v) and v in @u64_range) end
    count = fn v -> is_integer(v) and v in @u64_range end

    is_binary(entry["source"]) and
      is_boolean(entry["complete"]) and
      count.(entry["received"]) and
      int_or_nil.(entry["expected"]) and
      is_binary(entry["detail"]) and
      (not Map.has_key?(entry, "events") or count.(entry["events"]))
  end

  defp valid_completeness_entry?(_), do: false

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
      with {:ok, %{} = ev} <- Jason.decode(line),
           :ok <- validate_event(ev) do
        {:cont, {:ok, [ev | acc]}}
      else
        {:ok, _non_object} ->
          {:halt, {:error, "archive line #{lineno}: not a JSON object"}}

        {:error, %Jason.DecodeError{}} ->
          {:halt, {:error, "archive line #{lineno}: not a JSON object"}}

        {:error, reason} ->
          {:halt, {:error, "archive line #{lineno}: invalid event: #{reason}"}}
      end
    end)
    |> case do
      {:ok, events} -> {:ok, Enum.reverse(events)}
      error -> error
    end
  end

  # --- Event schema validation (F-17) --------------------------------
  #
  # Mirrors what the Rust verifier enforces when it deserialises each
  # archive line into `trading_core::event::MarketEvent`: the
  # provenance envelope's required fields with their types, `kind` in
  # the closed enum, and the kind's payload present with its required
  # typed fields. Before F-17 any JSON object verified — a line like
  # `{"event":1}` passed here while the Rust verifier rejected it, so
  # the two verifiers disagreed on schema-invalid archives.

  @kinds ~w(chain_block chain_tx chain_log price_tick)
  @u32_max 4_294_967_295

  defp validate_event(ev) do
    with :ok <-
           require_fields(ev, %{
             "schema_version" => &u32?/1,
             "event_id" => &is_binary/1,
             "kind" => &(&1 in @kinds),
             "source" => &is_binary/1,
             "instrument" => &is_binary/1,
             "chain" => &is_binary/1,
             "event_ts" => &i64?/1,
             "ingest_ts" => &i64?/1,
             "confidence_bps" => &u32?/1
           }),
         :ok <- validate_payload(ev),
         :ok <- validate_other_payloads(ev, payload_key(ev)) do
      :ok
    end
  end

  defp payload_key(%{"kind" => "chain_block"}), do: "block"
  defp payload_key(%{"kind" => "chain_tx"}), do: "tx"
  defp payload_key(%{"kind" => "chain_log"}), do: "log"
  defp payload_key(%{"kind" => "price_tick"}), do: "price"
  defp payload_key(_other), do: nil

  defp u32?(v), do: is_integer(v) and v >= 0 and v <= @u32_max
  # W7 (PR #246 F-29): Elixir integers are arbitrary precision,
  # so the mirror must bound them explicitly to what Rust's
  # fixed-width decoding accepts — u64? previously had no upper
  # bound at all, and event_ts/ingest_ts (Rust i64) and expo
  # (Rust i32) were checked with bare is_integer.
  @u64_max 18_446_744_073_709_551_615
  @i64_min -9_223_372_036_854_775_808
  @i64_max 9_223_372_036_854_775_807
  @i32_min -2_147_483_648
  @i32_max 2_147_483_647
  defp u64?(v), do: is_integer(v) and v >= 0 and v <= @u64_max
  defp i64?(v), do: is_integer(v) and v >= @i64_min and v <= @i64_max
  defp i32?(v), do: is_integer(v) and v >= @i32_min and v <= @i32_max

  defp require_fields(map, fields) when is_map(map) do
    Enum.reduce_while(fields, :ok, fn {key, type?}, :ok ->
      case Map.fetch(map, key) do
        {:ok, value} ->
          if type?.(value) do
            {:cont, :ok}
          else
            {:halt, {:error, "field #{inspect(key)} has the wrong type"}}
          end

        :error ->
          {:halt, {:error, "missing required field #{inspect(key)}"}}
      end
    end)
  end

  defp require_fields(_other, _fields), do: {:error, "payload is not an object"}

  # Optional fields: when present (and non-null, matching serde's
  # `Option` decoding of JSON null), they must carry the typed value.
  defp optional_field(map, key, type?) do
    case Map.get(map, key) do
      nil ->
        :ok

      value ->
        if type?.(value), do: :ok, else: {:error, "field #{inspect(key)} has the wrong type"}
    end
  end

  defp validate_payload(%{"kind" => "chain_block", "block" => block}) do
    with :ok <-
           require_fields(block, %{
             "number" => &u64?/1,
             "hash" => &is_binary/1,
             "tx_count" => &u64?/1
           }),
         :ok <- optional_field(block, "parent_hash", &is_binary/1) do
      :ok
    end
  end

  defp validate_payload(%{"kind" => "chain_tx", "tx" => tx}) do
    with :ok <- require_fields(tx, %{"hash" => &is_binary/1, "block_number" => &u64?/1}),
         :ok <- optional_field(tx, "from", &is_binary/1),
         :ok <- optional_field(tx, "to", &is_binary/1),
         :ok <- optional_field(tx, "value", &is_binary/1) do
      :ok
    end
  end

  defp validate_payload(%{"kind" => "chain_log", "log" => log}) do
    with :ok <-
           require_fields(log, %{
             "block_number" => &u64?/1,
             "tx_hash" => &is_binary/1,
             "log_index" => &u64?/1,
             "address" => &is_binary/1
           }),
         :ok <- optional_field(log, "topic0", &is_binary/1) do
      :ok
    end
  end

  defp validate_payload(%{"kind" => "price_tick", "price" => price}) do
    with :ok <- require_fields(price, %{"price" => &is_binary/1, "quote" => &is_binary/1}),
         :ok <- optional_field(price, "expo", &i32?/1),
         :ok <- optional_field(price, "volume_24h", &is_binary/1) do
      :ok
    end
  end

  defp validate_payload(%{"kind" => kind}) do
    {:error, "kind #{inspect(kind)} is missing its payload object"}
  end

  # W7 (PR #246 F-28): Rust deserialisation into MarketEvent
  # validates EVERY present payload field — the struct carries
  # block/tx/log/price as optional fields and serde decodes (and
  # type-checks) whichever are present, whatever `kind` says.
  # The mirror previously validated only the payload matching
  # kind, so a price_tick line carrying a malformed `block`
  # object passed here and failed in Rust. After the kind's own
  # payload validates, any other present payload object must
  # validate too.
  defp validate_other_payloads(ev, own_key) do
    Enum.reduce_while(
      [
        {"block", "chain_block"},
        {"tx", "chain_tx"},
        {"log", "chain_log"},
        {"price", "price_tick"}
      ],
      :ok,
      fn
        {^own_key, _kind}, :ok ->
          {:cont, :ok}

        {key, kind}, :ok ->
          # PR #277 F-2: a present-but-null other payload is
          # how serde writes an empty Option — Rust reads it as
          # None and accepts; only a non-null payload validates.
          if Map.has_key?(ev, key) and not is_nil(ev[key]) do
            case validate_payload(Map.put(ev, "kind", kind)) do
              :ok -> {:cont, :ok}
              {:error, _} = err -> {:halt, err}
            end
          else
            {:cont, :ok}
          end
      end
    )
  end

  # --- Data-quality recomputation (mirrors `summarise_dq`) -----------

  defp dq_summary(events) do
    now = events |> Enum.map(&Map.get(&1, "ingest_ts", 0)) |> Enum.max(fn -> 0 end)

    %{
      "stale" => count_stale(events, now),
      "block_gap" => count_block_gaps(events),
      "price_disagreement" => count_disagreements(events),
      "chain_link_break" => count_link_breaks(events),
      "duplicate_block" => count_duplicate_blocks(events)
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
        # F-18 parity: since round 3 the Rust gate treats a *missing*
        # parent_hash on a block inside a contiguous range as a break,
        # not a skip — the mirror must count it the same way.
        block_number(b) == block_number(a) + 1 and
          get_in(b, ["block", "parent_hash"]) != get_in(a, ["block", "hash"])
      end)
    end)
    |> length()
  end

  # F-19 parity: one flag per (chain, block number) recorded more
  # than once — mirrors `quality::check_duplicate_blocks`.
  defp count_duplicate_blocks(events) do
    events
    |> Enum.filter(&(&1["kind"] == "chain_block"))
    |> Enum.group_by(&{&1["chain"], block_number(&1)})
    |> Enum.count(fn {_key, dupes} -> length(dupes) > 1 end)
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
    # PR #277 F-3 (mirror of quality.rs): a compared pair where
    # either price is unusable (unparseable, non-finite, or
    # non-positive) counts as a disagreement — agreement cannot
    # be verified for the pair, so it must not read as clean.
    with {:ok, pa} <- price_value(a),
         {:ok, pb} <- price_value(b),
         true <- pa > 0 and pb > 0 do
      lo = min(pa, pb)
      hi = max(pa, pb)
      round((hi - lo) / lo * 10_000) > @price_tolerance_bps
    else
      _ -> true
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
            "chain_link_break" => Map.get(dq, "chain_link_break", 0),
            # Pre-F-19 manifests carry no duplicate_block key; the
            # Rust `#[serde(default)]` reads it as 0, and so does this.
            "duplicate_block" => Map.get(dq, "duplicate_block", 0)
          }

        _ ->
          %{
            "stale" => 0,
            "block_gap" => 0,
            "price_disagreement" => 0,
            "chain_link_break" => 0,
            "duplicate_block" => 0
          }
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
    # F-19 parity: distinct block numbers, exactly like the Rust
    # `archive::received_units` — a duplicated block line counts once.
    events
    |> Enum.filter(&(&1["source"] == "sqd_portal" and &1["kind"] == "chain_block"))
    |> Enum.map(&{&1["chain"], block_number(&1)})
    |> MapSet.new()
    |> MapSet.size()
  end

  defp received_units(events, source) do
    Enum.count(events, &(&1["source"] == source))
  end

  defp check_attestation(events, %{"completeness" => completeness})
       when is_list(completeness) and completeness != [] do
    Enum.reduce_while(completeness, :ok, fn entry, :ok ->
      # Shape first (F-21): a malformed entry — not an object, or its
      # fields wrongly typed — is a verdict, never a raise. Before the
      # fix a non-map entry crashed `entry["source"]` (Access on a
      # non-map) instead of returning {:error, ...}.
      case validate_attestation_entry(entry) do
        {:error, reason} ->
          {:halt, {:error, reason}}

        :ok ->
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
      end
    end)
  end

  defp check_attestation(_events, _manifest), do: :ok

  # A completeness entry mirrors the Rust `SourceCompleteness` struct:
  # an object with a string `source`, a non-negative integer
  # `received`, a boolean `complete`, and — when present — a
  # non-negative integer `events` (serde-defaulted to 0 in Rust) and a
  # null-or-non-negative-integer `expected`.
  defp validate_attestation_entry(entry) when is_map(entry) do
    cond do
      not is_binary(entry["source"]) ->
        {:error, "completeness entry has no string source: #{inspect(entry)}"}

      not (is_integer(entry["received"]) and entry["received"] >= 0) ->
        {:error,
         "completeness entry for #{entry["source"]} has a malformed received count: #{inspect(entry["received"])}"}

      not is_boolean(entry["complete"]) ->
        {:error,
         "completeness entry for #{entry["source"]} has a malformed complete flag: #{inspect(entry["complete"])}"}

      not (is_nil(entry["events"]) or
               (is_integer(entry["events"]) and entry["events"] >= 0)) ->
        {:error,
         "completeness entry for #{entry["source"]} has a malformed events count: #{inspect(entry["events"])}"}

      not (is_nil(entry["expected"]) or
               (is_integer(entry["expected"]) and entry["expected"] >= 0)) ->
        {:error,
         "completeness entry for #{entry["source"]} has a malformed expected count: #{inspect(entry["expected"])}"}

      true ->
        :ok
    end
  end

  defp validate_attestation_entry(entry) do
    {:error, "completeness entry is not an object: #{inspect(entry)}"}
  end

  # --- The `verified` claim (F-6/F-7/F-9/F-12/F-14) ------------------

  defp check_verified_claim(%{"verified" => true} = manifest, events) do
    completeness = manifest["completeness"]

    cond do
      not is_list(completeness) or completeness == [] or
          Enum.any?(completeness, &(not is_map(&1) or &1["complete"] != true)) ->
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
