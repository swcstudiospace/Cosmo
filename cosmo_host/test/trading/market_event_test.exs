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

  test "manifest verification accepts a well-formed archive" do
    archive = "{\"event\":1}\n{\"event\":2}\n"

    manifest = %{
      "event_count" => 2,
      "sha256" => :crypto.hash(:sha256, archive) |> Base.encode16(case: :lower)
    }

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
               "event_count" => 2,
               "sha256" => sha
             })

    assert msg =~ "sha256 mismatch"

    assert {:error, msg} =
             Manifest.verify(archive, %{"event_count" => 3, "sha256" => sha})

    assert msg =~ "event count mismatch"

    assert {:error, _} = Manifest.verify(archive, %{"event_count" => 2})
  end
end
