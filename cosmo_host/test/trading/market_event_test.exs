defmodule CosmoHost.Trading.MarketEventTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Trading.{Manifest, MarketEvent}

  test "struct mirrors the Rust schema fields at version 1" do
    ev = %MarketEvent{
      event_id: "dia:ethereum:PLUME:price:1798111799:0.008846748264270335",
      kind: "price_tick",
      source: "dia",
      instrument: "PLUME",
      chain: "ethereum",
      event_ts: 1_798_111_799,
      ingest_ts: 1_798_111_800,
      confidence_bps: 8_000,
      price: %{"price" => "0.008846748264270335", "quote" => "USD"}
    }

    assert ev.schema_version == 1
    assert ev.block == nil and ev.tx == nil and ev.log == nil
    assert ev.price["price"] == "0.008846748264270335"
  end

  # --- PR #277 round-2 parity (F-1/F-2/F-3/F-4) -------------------

  test "w7 manifest fixed-width bounds match Rust (F-1/F-4)" do
    archive = archive_bytes([tick("dia", "0.0088", 1_798_111_799)])

    # schema_version is u32 in Rust: 2^32 fails deserialisation there.
    manifest = manifest_for(archive, %{"schema_version" => 4_294_967_296})
    assert {:error, msg} = Manifest.verify(archive, manifest)
    assert msg =~ "schema_version"

    # first_event_ts is i64: 2^63 fails there too.
    manifest = manifest_for(archive, %{"first_event_ts" => 9_223_372_036_854_775_808})
    assert {:error, msg} = Manifest.verify(archive, manifest)
    assert msg =~ "first_event_ts"

    # Completeness entries carry the SourceCompleteness shape:
    # a stringly-typed received count is not a count.
    bad_entry = %{
      "source" => "dia",
      "expected" => 1,
      "received" => "1",
      "complete" => true,
      "detail" => "x",
      "events" => 1
    }

    manifest = manifest_for(archive, %{"completeness" => [bad_entry]})
    assert {:error, msg} = Manifest.verify(archive, manifest)
    assert msg =~ "completeness"
  end

  test "w7 present-but-null other payload is serde's None (F-2)" do
    ev = tick("dia", "0.0088", 1_798_111_799) |> Map.put("block", nil)
    archive = archive_bytes([ev])
    manifest = manifest_for(archive, %{})
    assert Manifest.verify(archive, manifest) == :ok
  end

  test "w7 unusable price in a compared pair counts as disagreement (F-3)" do
    archive =
      archive_bytes([
        tick("dia", "inf", 1_798_111_799),
        tick("coinmarketcap", "0.0088", 1_798_111_799)
      ])

    # Claiming a clean DQ summary is a mismatch: the pair's
    # agreement is unverifiable, so the recomputation counts 1.
    manifest = manifest_for(archive, %{})
    assert {:error, msg} = Manifest.verify(archive, manifest)
    assert msg =~ "dq summary mismatch"
  end

  test "manifest verification accepts a well-formed archive" do
    archive =
      archive_bytes([
        tick("dia", "0.0088", 1_798_111_799),
        tick("coinmarketcap", "0.00881", 1_798_111_798)
      ])

    manifest = manifest_for(archive, %{})

    assert Manifest.verify(archive, manifest) == :ok
  end

  # --- Round-2 parity tests (F-9/F-12): the Elixir mirror must apply
  # the same verdict rules as `trading_core::archive::verify_archive`.

  @ingest 1_798_111_800

  defp tick(source, price, event_ts) do
    %{
      "schema_version" => 1,
      "event_id" => "#{source}:reference:PLUME:price:#{event_ts}:#{price}",
      "kind" => "price_tick",
      "source" => source,
      "instrument" => "PLUME",
      "chain" => "reference",
      "event_ts" => event_ts,
      "ingest_ts" => @ingest,
      "confidence_bps" => 8_000,
      "price" => %{"price" => price, "quote" => "USD"}
    }
  end

  defp block(number, hash, parent_hash) do
    %{
      "schema_version" => 1,
      "event_id" => "sqd_portal:plume-mainnet:block:#{number}",
      "kind" => "chain_block",
      "source" => "sqd_portal",
      "instrument" => "PLUME",
      "chain" => "plume-mainnet",
      "event_ts" => @ingest - 800,
      "ingest_ts" => @ingest,
      "confidence_bps" => 10_000,
      "block" => %{
        "number" => number,
        "hash" => hash,
        "parent_hash" => parent_hash,
        "tx_count" => 0
      }
    }
  end

  defp archive_bytes(events) do
    Enum.map_join(events, "", &(Jason.encode!(&1) <> "\n"))
  end

  defp manifest_for(bytes, extra) do
    Map.merge(
      %{
        # Model a real Rust manifest: schema_version is a
        # required field there (no serde default).
        "schema_version" => 1,
        "event_count" => bytes |> String.split("\n") |> Enum.count(&(String.trim(&1) != "")),
        "sha256" => :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
      },
      extra
    )
  end

  defp entry(source, expected, received, complete, events) do
    %{
      "source" => source,
      "expected" => expected,
      "received" => received,
      "complete" => complete,
      "detail" => "test",
      "events" => events
    }
  end

  test "f9_manifest_claiming_verified_without_attestation_is_rejected" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 1)])
    manifest = manifest_for(bytes, %{"verified" => true})

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "claims verified"
  end

  test "f12_falsely_verified_manifest_is_rejected_like_rust" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 1)])

    # The F-7 flip: the fetch fell short (expected 4, received 0) but
    # the flags claim complete + verified.
    manifest =
      manifest_for(bytes, %{
        "verified" => true,
        "completeness" => [entry("dia", 4, 0, true, 1)]
      })

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "inconsistent"
  end

  test "f12_verified_claim_over_block_gap_is_rejected" do
    bytes = archive_bytes([block(7, "0xaaa", nil), block(9, "0xdef", "0xaaa")])

    manifest =
      manifest_for(bytes, %{
        "verified" => true,
        "dq" => %{
          "stale" => 0,
          "block_gap" => 1,
          "price_disagreement" => 0,
          "chain_link_break" => 0
        },
        "completeness" => [entry("sqd_portal", 2, 2, true, 2)]
      })

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "data-quality"
  end

  test "f12_doctored_dq_summary_is_rejected" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 100_000)])

    manifest =
      manifest_for(bytes, %{
        "verified" => false,
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 0,
          "chain_link_break" => 0
        }
      })

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "dq summary mismatch"
  end

  test "f12_honest_verified_and_unverified_manifests_pass" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 1), block(7, "0xaaa", nil)])

    verified =
      manifest_for(bytes, %{
        "verified" => true,
        "completeness" => [
          entry("dia", 1, 1, true, 1),
          entry("sqd_portal", 1, 1, true, 1)
        ]
      })

    assert Manifest.verify(bytes, verified) == :ok

    # The live-sample shape: Pyth incomplete, archive honestly
    # unverified — count + hash + consistent attestation suffice.
    unverified =
      manifest_for(bytes, %{
        "verified" => false,
        "completeness" => [
          entry("dia", 1, 1, true, 1),
          entry("sqd_portal", 1, 1, true, 1),
          entry("pyth_hermes", 4, 0, false, 0)
        ]
      })

    assert Manifest.verify(bytes, unverified) == :ok
  end

  test "manifest verification rejects tampered bytes and wrong counts" do
    archive = "{\"event\":1}\n{\"event\":2}\n"
    sha = :crypto.hash(:sha256, archive) |> Base.encode16(case: :lower)

    assert {:error, msg} =
             Manifest.verify("{\"event\":1}\n{\"event\":3}\n", %{
               "schema_version" => 1,
               "event_count" => 2,
               "sha256" => sha
             })

    assert msg =~ "sha256 mismatch"

    assert {:error, msg} =
             Manifest.verify(archive, %{
               "schema_version" => 1,
               "event_count" => 3,
               "sha256" => sha
             })

    assert msg =~ "event count mismatch"

    assert {:error, _} = Manifest.verify(archive, %{"event_count" => 2})
  end

  # --- Round-3 parity tests (F-17/F-18/F-19/F-21) --------------------

  test "f17_schema_invalid_event_lines_are_rejected_like_rust" do
    # The pre-fix acceptance case: a bare JSON object is not an event.
    archive = "{\"event\":1}\n{\"event\":2}\n"
    manifest = manifest_for(archive, %{})
    assert {:error, msg} = Manifest.verify(archive, manifest)
    assert msg =~ "invalid event"

    # A line that is not a JSON object at all.
    archive = "[1,2]\n"
    assert {:error, msg} = Manifest.verify(archive, manifest_for(archive, %{}))
    assert msg =~ "not a JSON object"

    # Envelope field with the wrong type.
    bad = Map.put(tick("dia", "0.0088", @ingest - 1), "event_ts", "soon")
    archive = archive_bytes([bad])
    assert {:error, msg} = Manifest.verify(archive, manifest_for(archive, %{}))
    assert msg =~ "event_ts"

    # Unknown kind.
    bad = Map.put(tick("dia", "0.0088", @ingest - 1), "kind", "order_book")
    archive = archive_bytes([bad])
    assert {:error, msg} = Manifest.verify(archive, manifest_for(archive, %{}))
    assert msg =~ "invalid event"

    # Kind/payload mismatch: a price_tick without its price payload,
    # and a chain_block whose block payload is missing a field.
    bad = Map.delete(tick("dia", "0.0088", @ingest - 1), "price")
    archive = archive_bytes([bad])
    assert {:error, msg} = Manifest.verify(archive, manifest_for(archive, %{}))
    assert msg =~ "invalid event"

    bad_block = block(7, "0xaaa", nil) |> Map.update!("block", &Map.delete(&1, "hash"))
    archive = archive_bytes([bad_block])
    assert {:error, msg} = Manifest.verify(archive, manifest_for(archive, %{}))
    assert msg =~ "invalid event"

    # The well-formed forms still pass.
    archive = archive_bytes([tick("dia", "0.0088", @ingest - 1), block(7, "0xaaa", nil)])
    assert Manifest.verify(archive, manifest_for(archive, %{})) == :ok
  end

  test "f18_missing_parent_hash_inside_contiguous_range_is_a_link_break" do
    # Blocks 7,8 contiguous; block 8 records no parent_hash. The Rust
    # gate counts one chain_link_break, so a manifest claiming a clean
    # DQ summary must mismatch here too.
    bytes = archive_bytes([block(7, "0xaaa", nil), block(8, "0xbbb", nil)])

    clean_claim =
      manifest_for(bytes, %{
        "verified" => false,
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 0,
          "chain_link_break" => 0
        }
      })

    assert {:error, msg} = Manifest.verify(bytes, clean_claim)
    assert msg =~ "dq summary mismatch"

    honest =
      manifest_for(bytes, %{
        "verified" => false,
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 0,
          "chain_link_break" => 1
        }
      })

    assert Manifest.verify(bytes, honest) == :ok
  end

  test "f19_duplicate_block_numbers_count_in_dq_summary" do
    bytes =
      archive_bytes([
        block(7, "0xaaa", nil),
        block(8, "0xbbb", "0xaaa"),
        block(8, "0xbbb", "0xaaa")
      ])

    # Received units dedupe by block number (2, not 3) and the
    # duplicate surfaces as duplicate_block: 1.
    honest =
      manifest_for(bytes, %{
        "verified" => false,
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 0,
          "chain_link_break" => 0,
          "duplicate_block" => 1
        },
        "completeness" => [entry("sqd_portal", 2, 2, true, 3)]
      })

    assert Manifest.verify(bytes, honest) == :ok

    doctored = put_in(honest, ["dq", "duplicate_block"], 0)
    assert {:error, msg} = Manifest.verify(bytes, doctored)
    assert msg =~ "dq summary mismatch"
  end

  test "f21_malformed_completeness_entries_yield_errors_not_raises" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 1)])

    for completeness <- [
          ["bogus"],
          [42],
          [%{"source" => "dia"}],
          [%{"source" => "dia", "received" => "one", "complete" => true}],
          [%{"source" => "dia", "received" => 1, "complete" => "yes"}]
        ] do
      manifest =
        manifest_for(bytes, %{"verified" => false, "completeness" => completeness})

      assert {:error, _msg} = Manifest.verify(bytes, manifest),
             "entry #{inspect(completeness)} must yield an error verdict"
    end

    # A non-map entry under a verified claim likewise errors (via the
    # attestation check, which runs before the claim check).
    manifest =
      manifest_for(bytes, %{"verified" => true, "completeness" => ["bogus"]})

    assert {:error, _msg} = Manifest.verify(bytes, manifest)
  end

  # --- W7 parity tests (PR #246 F-28/F-29/F-30/F-31/F-36) ----------

  test "w7_f29_integer_fields_are_bounded_like_rust_fixed_width" do
    # A block number above u64::MAX cannot deserialise in Rust.
    big_block = block(18_446_744_073_709_551_616, "0xa", "0xb")
    bytes = archive_bytes([big_block])
    manifest = manifest_for(bytes, %{})

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "wrong type"

    # An event_ts above i64::MAX likewise.
    big_ts = tick("dia", "0.0088", 9_223_372_036_854_775_808)
    bytes = archive_bytes([big_ts])
    manifest = manifest_for(bytes, %{})

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "wrong type"
  end

  test "w7_f28_every_present_payload_is_validated_not_only_the_kinds_own" do
    # A price_tick carrying a malformed block object: Rust's
    # deserialisation type-checks the present block field, so
    # the mirror must refuse it too.
    ev =
      tick("dia", "0.0088", @ingest - 1)
      |> Map.put("block", %{"number" => "not-a-number", "hash" => "0xa", "tx_count" => 0})

    bytes = archive_bytes([ev])
    manifest = manifest_for(bytes, %{})

    assert {:error, msg} = Manifest.verify(bytes, manifest)
    assert msg =~ "wrong type"
  end

  test "w7_f30_manifest_field_types_are_checked_even_without_a_verified_claim" do
    bytes = archive_bytes([tick("dia", "0.0088", @ingest - 1)])

    for extra <- [
          %{"verified" => "yes"},
          %{"completeness" => %{"source" => "dia"}},
          %{"dq" => []},
          %{"schema_version" => "1"}
        ] do
      manifest = manifest_for(bytes, extra)

      assert {:error, msg} = Manifest.verify(bytes, manifest),
             "manifest #{inspect(extra)} must yield an error verdict"

      assert msg =~ "wrong type"
    end
  end

  test "w7_f31_non_finite_prices_flag_unusable_in_compared_pairs" do
    # Semantics settled by PR #277 F-3, identical in Rust and
    # the mirror: "inf" / "1e999" prices never produce a numeric
    # spread (filtered before comparison), but a compared pair
    # carrying one has unverifiable agreement and counts as ONE
    # disagreement — so a dq manifest recording 1 verifies, and
    # one claiming a clean 0 mismatches (see the F-3 test).
    bytes =
      archive_bytes([
        tick("dia", "inf", @ingest - 1),
        tick("coinmarketcap", "0.0088", @ingest - 1)
      ])

    manifest =
      manifest_for(bytes, %{
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 1,
          "chain_link_break" => 0,
          "duplicate_block" => 0
        }
      })

    assert Manifest.verify(bytes, manifest) == :ok

    bytes =
      archive_bytes([
        tick("dia", "1e999", @ingest - 1),
        tick("coinmarketcap", "0.0088", @ingest - 1)
      ])

    manifest =
      manifest_for(bytes, %{
        "dq" => %{
          "stale" => 0,
          "block_gap" => 0,
          "price_disagreement" => 1,
          "chain_link_break" => 0,
          "duplicate_block" => 0
        }
      })

    assert Manifest.verify(bytes, manifest) == :ok
  end
end
