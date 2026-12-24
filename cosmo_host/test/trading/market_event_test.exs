defmodule CosmoHost.Trading.MarketEventTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Trading.{Manifest, MarketEvent}

  test "struct mirrors the Rust schema fields at version 1" do
    ev = %MarketEvent{
      event_id: "dia:PLUME:price:1798111799",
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
