# Cosmo Trading Component — Charter & Safety Spec (W0, normative)

**Status:** Normative for the Cosmo Trading Component programme. Ratified at W0, 2026-12-24.
**Source plan:** `COSMO-TRADING-COMPONENT-BUILD-PLAN.md` §§1, 2, 5, 6, 12.
**Machine-readable form:** `cosmo_host/priv/trading/risk_limits.json` and `cosmo_host/priv/trading/egress_allowlist.json` carry the values fixed here; where prose and JSON disagree, this spec governs and the JSON is a defect.

## 1. Purpose

A paper-first trading component inside Cosmo: market data in, signals computed, trades simulated against a hard risk governor, every outcome ledgered — and the learning continuum examined on whether it can record, recall and apply lessons from the run, with receipts. The component is both the foundation of a rebuilt trading stack and a bounded, measurable learning-continuum examination.

## 2. Paper-only law

- **Paper trading only.** No live trading and no real funds anywhere in this component. Live execution is a separate, future owner decision and is out of scope here.
- All capital, positions, fills and PnL are paper (simulated) quantities against the fixed paper book in §3.
- No token. No public mainnet chain. Any chain witness lane is devnet/testnet only.
- No TypeScript or Python in the Cosmo host proper: bulk logic in Rust crates, Phoenix/Elixir/OTP for the eternal shell, Rattle where it fits.

## 3. Risk limits — fixed normative values (plan §6)

These values are FIXED by this spec. The W3 risk governor loads them from `cosmo_host/priv/trading/risk_limits.json`; changing a value requires amending this spec.

| Limit | Normative value |
| --- | --- |
| Paper book | **100,000 paper USD** (fixed notional book) |
| Max position | **2% of paper book** per position |
| Daily-loss halt | Book down **−2%** on the day ⇒ all strategies halt until owner or next-day reset rule fires |
| Max drawdown halt | **−10% from peak** ⇒ component halts; **owner decision required to resume** |
| Liquidity floor | **No fill** where modelled slippage exceeds the strategy's stated tolerance |
| Stale-data halt | Any required feed older than its **per-feed freshness bound** ⇒ affected instruments halt automatically |
| Source-disagreement halt | Reference sources disagree beyond tolerance ⇒ instrument halts; the disagreement itself becomes a lesson candidate |
| Kill switches | **Global**, **per-strategy**, and **stale-data** kill switches, built in from W3 |

**Halt reporting law:** every halt writes a continuum receipt and a status entry. **A halt is a report, never a silent stop.**

## 4. Egress allowlist (data-read only)

Network egress in paper mode is restricted to data reads from the allowlisted sources below, and nothing else. The machine-readable form is `cosmo_host/priv/trading/egress_allowlist.json`.

| Source | Purpose |
| --- | --- |
| SQD Portal | Plume archive data (full history, decoded) for replay |
| DIA | Live PLUME price + RWA oracles |
| Pyth Hermes | Live prices (free tier, sub-second) |
| CoinMarketCap API | Reference price (Basic tier) |
| CoinGecko | Reference-price cross-check |
| DexScreener | DEX discovery only (thin history) |
| GeckoTerminal | DEX discovery only (thin history) |
| Helius | Solana chain data (later waves) |
| Jupiter | Solana price/swap reference (later waves) |

Escalation rule: paid data tiers only when a measured limit bites, recorded as a decision with evidence — and paid tiers are an owner-reserved decision (§7).

## 5. No-keys attestation

- The component **holds no wallet keys and no exchange credentials**. Paper mode needs none.
- **No key material may be committed** to this repository — no private keys, seed phrases, API secrets, or exchange credentials, in any file, fixture, or test data.
- W0 verification: `qua_secret_scan` run against the Cosmo repo at charter time returned `ok: true` with zero findings (see the W0 PR record).

## 6. Initial universe

- **PLUME** — primary test asset.
- **BTC / ETH / SOL** — liquid sanity references.
- **Plume RWA tokens** — observational only in the MVP; liquidity is too sparse for honest paper fills.
- **No memecoins** in the MVP.

## 7. Defaults adopted and owner-reserved decisions (plan §12)

**Adopted by default:**

- Reference price = **CoinMarketCap Basic** (CoinGecko as cross-check).
- SOON pilot DA = **EigenDA test**.
- Universe = PLUME + BTC/ETH/SOL (per §6).
- **Clean-room build**: PumpDesk lessons enter as requirements only; no PumpDesk code reuse without a later audit explicitly admitting a piece. PumpDesk stays down.

**Reserved for the owner** (out of scope for this programme; HITL decision when reached):

- Any live-trading step.
- Paid data tiers.
- SOON production / RaaS choice.
- Any token design.
