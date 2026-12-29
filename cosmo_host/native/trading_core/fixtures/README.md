# Fixtures

Recorded source payloads; the crate's tests run on these so CI is
deterministic and keyless.

- `sqd_batch.jsonl` — real SQD Portal stream batches, Plume blocks
  114380000–114380002, recorded 2026-12-24.
- `sqd_head.json` — real SQD Portal `/head` response, recorded
  2026-12-30 during the Trading Revival A2 probe. The body is
  `{number, hash}` only: no block batches, so a head-only warm-up
  yields 0 events by construction (the A2 zero-event answer).
- `dia_plume.json` — real DIA `/v1/quotation/PLUME` response, recorded
  2026-12-24 (11:29:59Z quotation).
- `cmc_plume.json` — real CoinMarketCap keyless public-route response for
  PLUME (id 35364), recorded 2026-12-24, trimmed to identity + `quote`
  fields (the full response carries unrelated listing metadata).
- `cmc_plume_data_api.json` — real CoinMarketCap website data-api detail
  response for PLUME (id 35364), recorded 2026-12-29 during the C1
  probe, trimmed to identity + `latestUpdateTime` + `statistics`
  fields. This is the route the fetchers use since that probe.
- `pyth_latest.json` — **synthetic**, in Hermes
  `v2/updates/price/latest` shape. On 2026-12-24 the live Hermes
  price-updates route answered HTTP 401 (`unauthorized`) to keyless
  requests from both the estate server and elsewhere, while the feed
  catalogue (`v2/price_feeds`) stayed public — the feed ids and the
  PLUME/USD listing in this fixture are the real catalogue values; the
  price values are illustrative. See the W1 receipt
  (`.planning/phases/cosmo-trading-component/W1-RECEIPT.md`).
