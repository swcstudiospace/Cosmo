# trading_core

The Cosmo Trading Component's market-data foundation (build plan W1):
normalised market-event schema, source adapters (SQD Portal, DIA, Pyth
Hermes, CoinMarketCap) behind one trait, data-quality gates, and a
deterministic archive + replay layer.

This crate is the **normative source** of the market-event schema; the
Elixir struct `CosmoHost.Trading.MarketEvent` mirrors it for host-side
use.

Paper only. No keys, no credentials, no network IO outside the
`build_sample` binary's data-read fetches against the W0 egress
allowlist.

```sh
cargo test                                   # fixture-based, keyless
cargo run --bin build_sample -- fetch <dir>  # live sample (bounded)
cargo run --bin build_sample -- build <dir> <out>
cargo run --bin build_sample -- verify <out>
```
