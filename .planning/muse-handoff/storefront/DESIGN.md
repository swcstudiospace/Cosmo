# DESIGN.md — Cosmo Storefront Toolset (W2)

**Programme:** Cosmo Storefront Toolset, commissioned 2026-12-29 (Ove) · **Seat:** W2 Design
**Traces to:** `RESEARCH.md` (W1) — cited throughout as **[R:Seat §]** (Exec = executive summary; A = sourcing/arbitrage seat; B = Amazon-rules seat; C = tooling/upsell seat) — and `PLAN.md` (W1–W7 wave shape).
**Host evidence (read-only, Texas checkout `/home/administrator/src/repos/Cosmo`, 2026-12-29):** `cosmo_host/lib/cosmo_host/kept_tools.ex` (served-tool registry, prefixes `qua_*`/`lead_*`/`ult_*`/`sys_*`/`infra_*`/`cron_*`/`substrate_*`, approval-required tools refuse without `"approved" => true` in args), `continuum/machine.ex` + `continuum/node.ex` + `continuum/ledger.ex` (five phases `proposed/active/gated/held/landed`, nine events, Databend tables `continuum_graphs/transitions/snapshots/receipts`), `skills.ex` + `priv/skills/<pack>/<name>/SKILL.json` (skills as data: `schema_version`, `id` = `pack/name`, XML-tagged `body.content`, sha256 provenance, manifest), `native.ex` (Rustler NIF over `native/cosmo_kernel`), `native/` crates (`cosmo_kernel`, `cosmo_native`, `cosmo_executor`, `cosmo_redact`, `trading_core`, `cosmo_witness_log`), `connections/*.ex` (one module per external surface, credentials never enter the process as arguments), and the Trading precedent (`CosmoHost.Trading.*` Elixir read surfaces + `trading_core` Rust crate + `trading_*` tool names + owner-ruled `paper_only` mode). **Note on the brief's path:** there is no `cosmo_native/kernel` directory in the current tree; Rust crates live under `cosmo_host/native/`. This design follows the tree as it stands.

**Design law applied throughout** (PLAN.md; MEMORY standing rules): bulk logic in Rust crates, Phoenix/Elixir host logic thin, no TypeScript/Python in the host proper, SKILL.json XML-tagged, every output structured JSON with its XML-tagged twin via `CosmoHost.Dispatch` envelope, continuums not loops, Databend = ledger, JetStream = flow.

---

## 0. Naming and global posture

- **Domain prefix: `store_`** for every new tool — following the host's domain-prefix convention (`qua_`, `lead_`, `ult_`, `sys_`, and the full-word precedent `trading_`). Elixir namespace `CosmoHost.Storefront.*`; Rust workspace crate family `storefront_*` under `cosmo_host/native/` (precedent: `trading_core`).
- **Mode is `paper` until Ove's W4 Decision.** Mirroring Trading's owner-ruled `paper_only` default: every storefront surface reports `"mode" => "paper"` while the SP-API credential placeholder (§6) is empty, and every write-class tool that would touch Amazon refuses in paper mode with a structured refusal naming the missing Decision — never a silent no-op, never a fallback to Seller Central automation [R:B §4.5, §6.7].
- **No live selling in this programme** [R:Exec §hard-lines; PLAN W6]. W6 dry-runs on paper data only.
- **"Storefront" means Seller Central selling on amazon.com.au.** A Brand Store page is deliverable only for Ove's *own* future Brand-Registry-enrolled brand; the toolset never presents listing other brands' goods as creating a Store [R:Exec §4; R:B §4.2–4.3].

---

## 1. Domain map

Five domains, one shared provenance/compliance gate that all of them pass through. Each domain is an Elixir context module family under `CosmoHost.Storefront.*` delegating all arithmetic/rules bulk to its Rust crate (§5).

### 1.1 Scope / Candidate Pipeline — `CosmoHost.Storefront.Scope`

- **Responsibility:** find, normalise, score and shortlist candidate products from three source lanes: (a) Alibaba/1688 supplier lines, (b) Amazon US retail/wholesale offers (arbitrage lane), (c) wholesale/supplier spreadsheets matched UPC/EAN→ASIN in batches of 20 via SP-API Catalog Items [R:C §1.10–1.11]. It owns candidate identity (source, source SKU/URL, landed-cost inputs as *claims*), Keepa history enrichment (§7), and the pipeline continuum (§1.6). It does **not** decide margin (that's §1.2) and never contacts a supplier or places an order.
- **Inputs:** source-lane records (supplier line: MOQ per SKU/colour/size, unit price, Trade Assurance availability [R:A §1.1–1.2]; US offer: buy price, weight, batch size; spreadsheet rows: UPC/EAN, cost), Keepa snapshots, SP-API Catalog attributes.
- **Outputs:** candidate records in the ledger (§8), each carrying source lane, MOQ reality check (per-colour/size multiplication flagged [R:A §1.1, §1.7.5]), supplier-verification checklist state for Alibaba lanes (licence/USCC, name-match licence = store = invoice = bank beneficiary, factory-vs-trader [R:A §1.3]), and a *scope score* (demand signal + gap signal) that is explicitly **not** a buy decision.
- **Explicit non-goals:** no retailer crawler fleet (1,400-site adapters are a company, not a feature) [R:C §1.12.13]; Tactical Arbitrage via Seller 365 may be *subscribed by a human* later, never integrated [R:C §1.12.11].

### 1.2 Margin Engine — `CosmoHost.Storefront.Margin` (spec in §2)

- **Responsibility:** the programme's core value — honest per-unit economics that kill bad candidates early [R:Exec §1]. Pure, deterministic, fully fixture-testable arithmetic in Rust (`storefront_margin`); Elixir assembles inputs and persists evaluations.
- **Inputs:** candidate + a complete cost-stack parameter set (§2.1) + fee tables (SP-API Product Fees live estimate when credentials exist; versioned AU fee-schedule tables as the paper-mode source [R:C §1.11.2]).
- **Outputs:** a margin evaluation record (§8) with cash landed, economic landed, net margin A$/unit, margin %, margin per kg, ROI on landed, stress-test result, and a verdict: `pass` / `kill` + which kill-rule fired (§2.4). An evaluation is immutable once written; re-evaluation is a new record.

### 1.3 Provenance & Compliance — `CosmoHost.Storefront.Provenance` (model in §3)

- **Responsibility:** per-ASIN invoice-grade provenance tracking, live restriction/gating queries, and the AU mandatory-standards checklist. It is a **gate, not an advisor**: its refusals (§3.4) block transitions in every other domain's continuum.
- **Inputs:** provenance documents metadata (never document fabrication — §3.4.1), SP-API Listings Restrictions results, Product Safety Australia mandatory-standard/ban/recall checklist state per product class.
- **Outputs:** a provenance tier per ASIN (`invoice_grade` / `receipt_only` / `none`), gate states per (account, ASIN, gate-kind), compliance checklist verdicts. All three are ledger records (§8), each stamped with when/how verified, because gating is dynamic and per-account — a cached "gated brands list" is expressly not a thing this design builds [R:B §2.3, §6.9].

### 1.4 Listing Composer — `CosmoHost.Storefront.Listing`

- **Responsibility:** compose offers/listings for ASINs the account is already approved to sell: offer on existing catalogue ASIN (the normal arbitrage case — the detail page is Amazon's shared catalogue page, not ours to rewrite [R:B §4.2]), new-ASIN drafts only where catalogue rules allow, variation-family construction/validation, A+ Content drafts (own brand only), and the Seller Central manual-execution checklists for surfaces Amazon gives no API (virtual bundles [R:C §2.1]).
- **Inputs:** a candidate that is `landed` in the pipeline continuum (§1.6) — i.e. margin-passed **and** provenance/compliance-passed — plus catalogue data, fee estimate, tag assignments (§1.5).
- **Outputs:** listing drafts (structured, diff-able, never auto-submitted in paper mode), variation-family validation verdicts (theme valid for category *today*, checked against the current category definition — themes were deprecated in bulk in 2025 [R:C §2.2]), bundle-content validation (title contains "Bundle", first bullet names contents, main image shows every component and nothing else [R:C §2.1]), and — post-Decision only — SP-API Listings/Feeds submissions (§6).
- **Hard content rules baked into the composer:** never copy a brand's images/copy/logo/A+ into a listing [R:B §3.3, §6.4]; never map "bought at retail" → condition `New` automatically (factory-new, unopened, undamaged only) [R:B §1.5]; parallel-import listings carry the seller's own ACL guarantee responsibility and must not imply an AU manufacturer warranty that does not apply [R:B §3.4, §6.6].

### 1.5 Tag Taxonomy — `CosmoHost.Storefront.Tags` (design in §9)

- **Responsibility:** the greenfield join key no incumbent offers [R:C §1.11.4]: controlled-vocabulary tags over candidates/listings that encode *upsell intent and operational state* (replenishable, bundle-able, S&S-eligible, variation-gap…), driving the upsell planner (§1.6/§10).
- **Inputs:** catalogue attributes, Keepa signals, margin/provenance state, human curation.
- **Outputs:** tag assignments (ledger records with provenance: `auto:<rule-id>` or `human:<actor>`), facet queries for the planner.

### 1.6 Upsell Planner — `CosmoHost.Storefront.Upsell` (mechanics in §10)

- **Responsibility:** propose ranked, margin-forecast upsell plans (Subscribe & Save, A+ comparison cross-sell, virtual bundles, variations, promotions) over tagged, listed ASINs. **It outputs plans, never applied changes** [Task §10; R:C §1.11.5].
- **Inputs:** listings + tags + margin engine scenario mode + the promotion-overlap guard.
- **Outputs:** upsell plan records (§8): mechanic, target ASINs, forecast net contribution, eligibility evidence, and the exact Seller Central execution checklist where Amazon provides no API.

### 1.7 The continuum — candidates and listings as continuum nodes

Every candidate and every listing is a continuum node driven through the host's existing machine (`CosmoHost.Continuum.Machine`: `proposed → active → gated/held → landed`, `LAND` requires an `evidenceRef`, `REPROPOSE` is the only backward edge). Domain-specific *stages* live in node context, not as new machine states — the five phases are the host's invariant [Host: `continuum/machine.ex`].

**Candidate node** (id `store/candidate/<id>`):

| Phase | Meaning here | Entry evidence / exit condition |
|---|---|---|
| `proposed` | Scoped from a source lane; identity + source claims recorded | — |
| `active` | Under evaluation: Keepa enrichment, margin evaluation, provenance & compliance checks run in any order | `ACTIVATE` on scope |
| `gated` | Waiting on a named question only a human/Ove can answer: an UNSOURCED cost input (§2.3), a compliance-cost "not yet checked" (§3.3), supplier-verification evidence | `GATE` with the exact question; `GATE_APPROVE` resumes |
| `held` | Killed or blocked with reason: a kill-rule fired (§2.4), receipt-only provenance on a gated brand, mandatory-standard failure, DDP undervaluation red flag [R:A §1.4] | `HOLD`/`BLOCK` with reason + origin phase |
| `landed` | Evaluation complete and passed: margin `pass`, provenance tier sufficient for its gates, compliance checklist clear. **This is the only state from which a listing draft may be composed** | `LAND` with `evidenceRef` = margin-evaluation id + provenance record id |

A killed candidate is `held`, not deleted: `REPROPOSE` with a changed approach (new price, new freight quote, invoice-grade provenance obtained) is the recorded retry path.

**Listing node** (id `store/listing/<id>`), spawned from a `landed` candidate:

| Phase | Meaning here |
|---|---|
| `proposed` | Draft composed (offer on existing ASIN, or new-ASIN draft) |
| `active` | Validations running: variation-theme validity, bundle-content rules, fee re-estimate, promotion-overlap check if any offer mechanic attaches |
| `gated` | Post-Decision era only: awaiting Ove's approval to submit this listing via SP-API (write tools are approval-required, §4) |
| `held` | Validation failed or Amazon-side restriction appeared on re-query (§3.2 — gates are re-queried, never assumed) |
| `landed` | In paper mode: dry-run packet complete and fixture-verified (§11, W6). Post-Decision: SP-API submission accepted **and** restriction re-query still clear — a successful API call alone is never the landing evidence [R:B §4.5] |

**Upsell plan node** (id `store/upsell/<id>`): `proposed` (planner emitted) → `active` (forecast + eligibility validated) → `gated` (awaiting human execution/approval — plans are never auto-applied) → `landed` (human confirms execution in Seller Central / via API where one exists, with the resulting ASIN/settings as evidence) or `held` (margin guard or overlap guard fired).

---

## 2. Margin engine spec (`storefront_margin`, Rust)

### 2.1 The full AU cost stack — every line is a named input

All money AUD ex-GST unless a line says otherwise; Amazon AU fees are published ex-GST [R:A §2.2; R:B §5.3]. The engine computes **two landed costs and never mixes them**: cash landed (incl. import GST) and economic landed (ex creditable GST) [R:A §1.5].

**Buy side**

| # | Line | Source / rule |
|---|---|---|
| B1 | Goods price (FOB for China lane; retail/wholesale buy price for US lane), in source currency | User/source record |
| B2 | FX conversion at mid-market **minus rail allowance**: Wise-type rail ≈0.4–0.5%; Amazon currency converter ≈4% — the rail is a parameter, never assumed [R:A §2.4] | Parameter `fx_rail ∈ {wise_type, amazon_converter, bank_card, custom}` + `fx_rate` (live/user) |
| B3 | Payment fee: Trade Assurance card/PayPal 2.99% (protection itself USD 0); T/T ≈ bank fee flat [R:A §1.2] | Parameterised by payment method |
| B4 | Sourcing-agent commission where used (1688 lane): planning band 3–8% [R:A §1.1] | Parameter, default 0 with explicit "no agent" assertion |
| B5 | QC/inspection amortised per unit: man-day cost ÷ batch units (QIMA ≈USD 309/man-day; mid-tier USD 200–400; global USD 400–600+) [R:A §1.6] | Parameter per shipment; scale-sensitive, never a % |

**Border / freight side**

| # | Line | Source / rule |
|---|---|---|
| F1 | International freight — **live quote or user-entered rate only**. Planning bands exist solely to sanity-flag absurd inputs: China→AU sea LCL USD 50–150/CBM planning band (quotes seen 50–370), air USD 3.80–8.50/kg by break, express USD 5.50–14/kg; US→AU consolidator USD 11.00/kg ≥8 kg / USD 15.50/kg <8 kg, cross-check default USD 7/kg + USD 100/shipment — sources disagree, which is exactly why no band is a default [R:Exec §8; R:A §1.4, §2.5] | Parameter `freight_quote {amount, mode, basis, quoted_at, source}` — **required, no default** |
| F2 | Chargeable weight = max(actual, volumetric): air L×W×H÷6,000; courier ÷5,000 [R:A §1.4] | Computed |
| F3 | Insurance: 0.30–0.50% general / 0.40–0.80% LCL / 0.50–1.00% electronics, on 110% of CIF; minimum premiums make small shipments dearer [R:A §1.5] | Band parameter by lane/class |
| F4 | Customs Value (CV) = FOB in AUD at the ABF export-date rate (freight/insurance **not** in CV) [R:A §1.5] | Formula |
| F5 | Duty = CV × rate. China origin: **0% only with a ChAFTA Certificate of Origin (or Declaration of Origin under advance ruling) in hand at import** — a boolean `chafta_coo_in_hand`; without it the general rate (commonly 5%) applies, plus GST on the duty. Anti-dumping/countervailing duties survive ChAFTA and are a separate parameter [R:A §1.5, §1.7.9]. US origin: **duty is never defaulted to 0** — AUSFTA qualification is per tariff line with CoO; UNSOURCED as a general figure [R:A §2.3] | `duty_rate` + `coo_flag` + `anti_dumping_rate` |
| F6 | VoTI = CV + Duty + Freight + Insurance; Import GST = 10% × VoTI [R:A §1.5] | Formula |
| F7 | Border charges: Import Processing Charge A$50 (A$1,001–9,999) / A$152 (≥A$10,000); biosecurity A$48 air / A$71 sea; ≤A$1,000 CV consignments generally clear with no duty/GST at border [R:A §1.5] | Table |
| F8 | Broker fee, port/terminal/destuffing, local delivery: **UNSOURCED — explicit user-supplied parameters, no invented defaults** [R:A §1.5, key-numbers table] | Parameters, required-or-waived per shipment |

**Sell side (Amazon AU)**

| # | Line | Source / rule |
|---|---|---|
| S1 | Sale price incl. GST; ex-GST revenue = price ÷ 1.1 when stock sits in FBA AU (see §2.2) [R:A §2.3] | Input |
| S2 | Referral fee % **by category and price band**, on the total sales price incl. delivery/gift wrap, no min/max: Consumer Electronics 8%; Electronics Accessories 13.5%; Home & Kitchen 13%; Toys & Games 12%; Beauty/Health 8% ≤A$20 / 13% above; Baby 8%/11%; Grocery 8%/10%; Clothing 10%/13%; Computers 8% ≤A$150 portion / 6% above; Jewellery 15% ≤A$200 / 5% above; Media 15% + A$1.00/item closing fee; Everything Else 15% — full table versioned in the crate, sourced from the official AU pricing page [R:B §5.3; R:A §2.2]. When SP-API credentials exist, Product Fees `getMyFeesEstimateForSKU` supersedes the table for that SKU and the delta is recorded [R:C §1.9] | Versioned table + live override |
| S3 | FBA fulfilment fee from the **size/weight/price-band matrix**: dimensional weight for parcels = L×W×H÷4,000; price bands <A$13 / A$13–<A$20 / ≥A$20 change the fee (a small price move across a band can cost more than it gains [R:C §2.0]). Anchors: small envelope ≤75 g A$4.55 (≥A$13) / A$3.64 (<A$13); standard envelope 76–225 g A$5.26; parcel 501–1,000 g A$9.22 [R:A §2.2; R:B §5.3]. The full matrix is data in the crate, versioned with its source date — never scattered constants | Versioned matrix |
| S4 | FBA storage: A$37.00/m³/mo Jan–Sep, A$51.80 Oct–Dec (standard); oversize A$34.20/A$48.00; modelled over a parameter `expected_months_in_stock` [R:B §5.3] | Table × parameter |
| S5 | Aged-inventory surcharge exposure: from 271 days A$155/m³ rising to A$370/m³ or A$0.12/unit (366+) — surfaced as a warning figure when `expected_months_in_stock` implies >270 days, not silently folded in [R:A §2.6] | Computed warning |
| S6 | Prep per unit: FNSKU labelling A$0.50–0.80, polybag A$0.80–1.50, typical total A$1.70–2.60; unplanned-prep fees ≈A$0.80–2.50 if stock arrives unready; Partnered Carrier inbound A$4.99/box ex-GST amortised [R:A §2.5–2.6] | Band parameter; self-prep = explicit 0 with assertion |
| S7 | Professional plan A$49.95/mo ex-GST amortised by a parameter `monthly_unit_volume` divisor — stated in every evaluation, never hidden [R:A §2.7] | Parameter |
| S8 | Returns allowance: % of ex-GST revenue, category-informed. Planning band 2–5% of revenue, **start at 5% with no own data**; category return-*rate* benchmarks (home 4–10%, electronics 8–20%, apparel 15–40%) inform the parameter but the allowance is cost-weighted, not the rate [R:A §2.6–2.7]. Cost mechanics honoured: on a refund Amazon returns referral minus a refund administration fee (lesser of A$5 or 20% of referral — secondary-sourced for AU, flagged verify-in-account [R:B §5.3, §7.5]) and **never refunds the FBA fee** [R:A §2.6]. Removal/disposal rates are UNSOURCED (Seller Central only) — parameter [R:A §2.6] | Parameter with category default band |
| S9 | Compliance cost per category (lab testing USD 50–500+/test etc.): defaults to **`not_yet_checked`, never to zero** [R:A §1.7.6] | Parameter / gate (§3.3) |

### 2.2 GST treatment — three regimes, chosen by where the goods are when sold [R:A §2.3]

1. **LVIG (offshore → AU consumer, CV ≤A$1,000):** Amazon collects/remits 10% GST; on amazon.com.au offshore-dispatched sales Amazon deducts 1/11th of price + delivery; these sales do **not** count toward the A$75,000 threshold. The engine models this regime only for completeness — it is not the programme's end-state.
2. **>A$1,000 shipped from overseas:** GST/duty at the border from the importer; Amazon does not collect.
3. **FBA AU (the programme's normal end-state):** the sale is the seller's own AU-connected supply. Revenue is GST-inclusive (ex-GST = ÷1.1); the seller registers at A$75,000 AU-connected turnover (21 days to apply), remits on BAS, and claims input credits on import GST and on GST in Amazon fees. **The FBA-AU registration trap, encoded:** FBA stock in AU counts toward the threshold from the first unit, and an *unregistered* seller holding AU stock pays import GST as a real, unrecoverable cost — so the engine takes `gst_registered: bool` as a first-class input: `false` ⇒ import GST moves from the cash-flow column into the economic cost column, and the evaluation carries a standing warning once cumulative modelled turnover approaches A$75,000. Buying from Amazon US as a consumer to resell can bake LVIG GST in at US checkout with no credit if the goods are then bulk-imported — the engine flags a `double_gst_risk` warning on that lane rather than pretending to resolve an accountant question [R:A §2.3].

### 2.3 UNSOURCED inputs — the engine's honesty contract

These have **no defaults** in code, config or fixtures-with-real-values: AU broker fees; port/local delivery charges; US→AU bulk sea rates; Amazon AU removal/disposal rates [R:Exec §open-ambiguities; R:A key-numbers]. In the type system they are required fields of the evaluation request; a missing one moves the candidate node to `gated` with the question named (§1.7) — it never substitutes a "typical" number. Test fixtures may carry values, but fixture files are labelled `FIXTURE` in their provenance field.

### 2.4 Kill-rules (evaluated in order; first firing rule is recorded as the verdict reason)

Defaults below are **configurable parameters with these shipped defaults**; changing them is a config change recorded in the ledger, not a code change.

1. **Provenance gate (hard, non-configurable):** no evaluation may `pass` a candidate whose provenance tier (§3.1) is insufficient for the gates it faces — receipt-only on a brand/category-gated ASIN, or `none` anywhere. This rule cannot be configured away [R:B §1.2–1.3, §6.2].
2. **Minimum absolute margin:** net profit per unit (economic, after returns allowance and stress test) **< A$5.00 default** ⇒ kill. Rationale: fixed per-unit costs (FBA + prep + minimum freight) were 36% of sale price in the losing worked example; percentage gap alone is meaningless [R:A §2.7 Ex. B; R:Exec §2].
3. **Per-kg margin:** net profit ÷ chargeable kg **< A$8.00/kg default** ⇒ kill. Rationale: freight is bought by weight/volume; the surviving worked example only survived at the ≥8 kg consolidator tier and light weight [R:A §2.7 Ex. A].
4. **Margin floor:** net margin on ex-GST revenue **< 10% default** ⇒ kill. The 2.14× headline gap that compressed to +7.6% net is the cautionary anchor — it would fail this floor as shipped, deliberately [R:A §2.7 Ex. A].
5. **Break-even shape check:** AU sale price < A$60 **and** price gap vs source-market equivalent ≤25% ⇒ kill unless freight per unit is demonstrably near-zero (consolidated bulk with a live quote attached) [R:A §2.1.4 (ShopBack rule), §2.7].
6. **FX stress test:** margin recomputed at ±5% AUD movement between buy and payout; a candidate that only passes unstressed is `pass_stressed_fail` ⇒ treated as kill unless re-priced [R:A §2.4]. (The ±5% band is a research-labelled ASSUMPTION for stress-testing, recorded as such in the evaluation.)
7. **Compliance-cost gate:** `compliance_cost = not_yet_checked` for a product class with a mandatory-standard entry (§3.3) ⇒ evaluation cannot `pass`; node goes `gated`, not `landed` [R:A §1.7.6].

### 2.5 Worked-example conformance

The crate's test suite must reproduce RESEARCH's two worked examples to the cent as regression fixtures: Example A (USD 30 electronics accessory → A$99 AU) = net **A$6.83/unit, 7.6%** ⇒ verdict under shipped defaults: **kill (rule 4, margin floor)** — the design intentionally records that even research's "surviving" example fails the shipped floor, and the floor is Ove's to lower by config, not the engine's to fudge [R:A §2.7]. Example B (USD 12 → A$39.95) = **−A$2.83/unit** ⇒ kill (rules 2, 4, 5). The Alibaba drinkware landed-cost example (cash A$8.72/unit, economic A$8.05/unit, +A$0.34/unit without ChAFTA CoO) is the landed-cost fixture [R:A §1.5].

---

## 3. Provenance & compliance model (`CosmoHost.Storefront.Provenance` + `storefront_compliance` Rust rules)

### 3.1 Per-ASIN provenance tiers

One provenance record per (ASIN, supply lot) — provenance attaches to *stock*, not just to a product, because quantities on invoices must cover units sold [R:B §1.3].

| Tier | Definition | Effect |
|---|---|---|
| `invoice_grade` | Commercial invoice from manufacturer or authorised distributor: supplier name/address/contact visible; buyer name/address **exactly matching Seller Central**; dated within the gate's window; quantity ≥ gate minimum and covering the lot; product identifiable/matching the ASIN; nothing redacted except pricing [R:B §1.3, §2.2] | May satisfy gating and authenticity appeals (subject to live gate state) |
| `receipt_only` | Retail receipts, online order confirmations, packing slips, pro-formas, quotes — the documents arbitrage normally produces and Amazon routinely rejects [R:B §1.3] | **High-risk tier:** candidate may be scoped and margin-evaluated, but may not `land` for any gated brand/category/ASIN, and any listing draft carries the tier visibly; an authenticity complaint against receipt-only stock is modelled as unanswerable |
| `none` | No supply-chain file | Hard block everywhere (§3.4) |

Supporting document types tracked alongside: Letter of Authorisation (valid only from the **brand owner**, naming the business exactly as in Seller Central, explicitly permitting sale **on Amazon**; distributor LOAs are recorded as invalid-for-gating [R:B §2.2]), ChAFTA/AUSFTA Certificates of Origin (§2.1 F5), test reports/certificates for §3.3 classes. The system stores document *metadata + file references + verification state*; it never generates, edits, completes or "fixes" a document (§3.4.1).

Supplier-side verification for China lanes is part of provenance: business licence + 18-char Unified Social Credit Code cross-check, four-way name match (licence = store = invoice = bank beneficiary — mismatch = high-risk flag), factory-vs-trader from licence scope, Trade Assurance on-platform payment only [R:A §1.3].

### 3.2 Restriction / gating checks — live queries, per-gate configurables

- Three distinct gate kinds, never conflated: **category approval**, **brand approval**, **ASIN restriction** — approval in one opens none of the others [R:B §2.1]. Gate state is keyed `(account, asin|brand|category, gate_kind)` and is only ever the result of a **live query** (SP-API Listings Restrictions when credentials exist; in paper mode, a recorded human check against Seller Central with timestamp + checker). Results carry `checked_at` and a configurable TTL (default 24 h); stale results are displayed as stale and block `landed` transitions that depend on them. There is **no static gated-brands list** anywhere in the design [R:B §2.3].
- **Per-gate configurables** (because Amazon's exact thresholds are login-gated and rest on secondary sources [R:B §7.1]): `invoice_max_age_days` (default 180 for gating applications; 365 for authenticity-appeal readiness — tracked as two separate readiness checks per lot), `invoice_min_units` (default 10; reported up to 100 for some toys/electronics/consumables), `account_health_min` (default 200, reported precondition), each overridable per gate from the in-account application text, with the override's source recorded. Verify-in-account during W4 is a named build task (§11).
- "Applications not accepted" is a first-class gate state: no invoice overrides it [R:B §2.2].

### 3.3 AU mandatory-standards checklist (per product class, per product — not per category label)

A product can hit several standards at once (a toy can hit toy + magnet ban + button-battery) [R:B §3.2]. Checklist classes shipped in v1, each item requiring `checked` + evidence reference + date before a candidate in that class can land:

- **Electrical/wireless:** RCM mandatory; EESS responsible-supplier registration for in-scope equipment; ACMA radiocomms/EMC. Overseas plug / CE / FCC ≠ compliance [R:B §3.2].
- **Button/coin batteries:** secure compartments + warnings (mandatory since June 2022) [R:B §3.2].
- **Children's products:** toys ≤36 months (AS/NZS ISO 8124.1; AS/NZS 62115 electric toys), children's nightwear flammability/labelling, cots, prams/strollers, child restraints, bicycle helmets, aquatic toys, dummies/walkers [R:B §3.2].
- **Cosmetics:** ingredient labelling information standard (INCI, descending order); AICIS introduction obligations; any therapeutic claim (incl. primary sunscreen) ⇒ TGA/ARTG territory [R:B §3.2].
- **Food / supplements:** FSANZ Food Standards Code (ingredients, allergens, NIP, date marking, country-of-origin); DAFF import permits/BICON for high-risk foods; therapeutic claims ⇒ TGA; **Amazon AU separately bans disease claims** (diagnose/cure/treat/prevent) in listing *or on packaging* [R:B §3.1–3.2].
- **Recalls & bans:** ACCC/Product Safety Australia recall and ban lists checked per product at checklist time; recalled products are prohibited regardless of source or price [R:B §3.1–3.2].
- Plus Amazon AU's own restricted-products index (alcohol, weapons, hazmat, laser pointers >1 mW, surveillance, tobacco, etc.) and FBA's separate prohibited list — **both** checked before inbound [R:B §3.1, §4.4].

### 3.4 Hard lines — encoded as refusals, not warnings

Each line below is a structured refusal (`{:refused, code, reason}` through the host envelope, telemetry-written) at the tool layer. There is no override flag, no "list it and see" mode [R:B §6].

1. **No document fabrication, ever:** no creating/editing/completing/templating/back-dating an invoice, LOA, licence, test report or certificate; no renaming a receipt as an invoice. Only pricing redaction on a genuine document is even recordable [R:B §6.1].
2. **No listing an unapproved ASIN:** gated brand/category, restricted ASIN, or applications-closed ⇒ the listing continuum cannot leave `proposed`; a successful SP-API response is never treated as approval [R:B §6.2].
3. **No retail-to-customer dropshipping:** any fulfilment plan where another retailer ships to the Amazon customer, or third-party paperwork travels in/on the parcel, is refused at candidate stage. Compliant flow only: buy → take possession (own premises/prep centre) → strip retailer paperwork, relabel → ship as own stock [R:B §1.4, §6.3].
4. **No counterfeit/replica/"inspired-by"/unverifiable-origin goods; no copying brand images, copy, logos or A+; no trade-mark use beyond truthful description of the genuine article / truthful compatibility** [R:B §6.4].
5. **No prohibited, recalled, banned or mandatory-standard-non-compliant products; no disease-claim supplements/cosmetics; no prescription-only goods; no electrical goods without RCM/EESS** [R:B §6.5].
6. **No misstating condition, origin, warranty or parallel-import status** [R:B §6.6].
7. **No automation around Amazon:** no Seller Central scraping/UI automation, no credential sharing/password collection, no related-account evasion, no review manipulation, no resale-price-maintenance enforcement [R:B §6.7].
8. **No restricted/PII SP-API roles by default; no buyer PII stored beyond strict need** [R:B §6.8] (§6).
9. **No presenting AU-law legality as Amazon listability** — the two verdicts are separate fields everywhere they appear (parallel imports are generally lawful under ACCC/Trade Marks Act s 122A; Amazon's authorised-supply-chain bar is stricter) [R:B §3.4, §6.9].
10. **No auto-submitted appeals/POAs; no appeal statement the seller cannot evidence** — the toolset may *draft* a POA skeleton (root cause / corrective / preventive [R:B §5.2]) from ledger facts, human-reviewed, never submitted by a tool [R:B §6.10].
11. **No evading ABF, DAFF/BICON, TGA, AICIS or ACMA requirements; no inbounding FBA-prohibited stock** [R:B §6.11].
12. **DDP undervaluation red flag:** freight arrangements where a forwarder is importer of record on a suspiciously low all-in DDP quote flag the shipment `held` pending own-broker/DAP-FOB restructure — qualitative rule, no invented number [R:A §1.4].

---

## 4. Host surface — tools, classes, approval posture, SKILL.json

### 4.1 Conventions honoured

From the live registry [Host: `kept_tools.ex`]: tools are served through `CosmoHost.KeptTools.run/2` (or its successor registration point), every invocation writes telemetry before returning, every result passes the structured-output envelope (JSON + XML twin), and **approval-required tools refuse without `"approved" => true` in the args — a structured refusal, never a silent drop**. The storefront set follows the same three postures as the existing tiers: **read** (served freely), **paper-write** (writes only Cosmo's own ledger/drafts; served, telemetry-logged), **approval-write** (touches an external system or submits anything; requires `"approved" => true` *and*, for Amazon writes, a non-paper mode).

### 4.2 Tool list (prefix `store_`)

| Tool | Purpose | Class | Approval posture |
|---|---|---|---|
| `store_candidate_add` | Scope a candidate from a source lane (supplier line / US offer / spreadsheet row) into the pipeline | paper-write | Served; creates `proposed` node |
| `store_candidate_list` | List candidates by phase/stage/facet | read | — |
| `store_candidate_get` | One candidate with scope score, provenance tier, gate states, checklist state | read | — |
| `store_margin_evaluate` | Run the margin engine (§2) over a candidate + parameter set; persists the evaluation | paper-write | Served; verdict may `hold` the node (kill-rules) — that is the engine working, not an approval event |
| `store_margin_get` | Read a persisted evaluation incl. both landed costs, stress result, firing rule | read | — |
| `store_provenance_record` | Record provenance document metadata + verification state for a lot (§3.1) | paper-write | Served; **refuses** any request shaped like document generation/editing (§3.4.1) |
| `store_provenance_get` | Per-ASIN provenance tier + appeal-readiness (180/365-day) view | read | — |
| `store_gate_check` | Live restriction/gating query for (ASIN/brand/category × gate kind) (§3.2); paper mode records a human check | paper-write (records result) | Served; result is evidence, never an approval grant |
| `store_compliance_check` | Run/record the §3.3 checklist for a product | paper-write | Served; a failing item `holds` the candidate |
| `store_listing_draft` | Compose a listing/offer draft from a `landed` candidate (§1.4) | paper-write | Served; refuses if candidate not `landed` or any §3.4 line trips |
| `store_listing_validate` | Variation-theme, bundle-content, fee re-estimate and condition validations over a draft | read (pure over draft + live fee/restriction reads) | — |
| `store_listing_submit` | Submit a validated draft via SP-API Listings/Feeds | approval-write | `"approved" => true` required **and** mode ≠ paper (§6); refuses in paper mode naming the W4 Decision |
| `store_tags_set` | Assign/remove controlled-vocabulary tags (§9) with provenance | paper-write | Served; vocabulary violations refused |
| `store_tags_query` | Facet query over tagged candidates/listings | read | — |
| `store_upsell_plan` | Generate ranked upsell plans for a listing (§10) | paper-write | Served; plans only, applies nothing |
| `store_upsell_get` | Read a plan with forecast + overlap-guard result + execution checklist | read | — |
| `store_keepa_get` | Read the cached Keepa snapshot for an ASIN (§7) | read | — |
| `store_fees_estimate` | SP-API Product Fees estimate (post-Decision) or versioned AU table estimate (paper), labelled which | read | — |
| `store_status` | Toolset status: mode (paper/live), credential placeholder state (present/absent — never the value), Keepa plan/cache health, fee-table version | read | — |

That is 19 tools: 9 read, 9 paper-write, 1 approval-write. Deliberately **absent**: any appeal-submission tool (§3.4.10), any document-generation tool (§3.4.1), any repricer that auto-applies (the planner plans; §10), any Seller Central automation (§3.4.7).

### 4.3 SKILL.json packaging

One skill, carried as data exactly as the host carries skills today [Host: `skills.ex`, `priv/skills/<pack>/<name>/SKILL.json`]:

- Path: `cosmo_host/priv/skills/storefront/storefront/SKILL.json`, `id: "storefront/storefront"`, `pack: "storefront"`, `schema_version: "1.0.0"`, registered in `priv/skills/manifest.json` with sha256/bytes provenance like every carried file.
- `body.content` is the XML-tagged skill body (`<content>` … `<rules>` … `</content>` shape the existing files use): the domain map summary, the hard lines (§3.4) verbatim as `<refusals>`, the kill-rule defaults, the tool roster, and the instruction that questions take defaults and only the credential/Decision step goes to Ove as a Decision.
- Read at runtime via the existing `skill_read` tool; the skill is data, never code — all behaviour lives in the Elixir/Rust surface above.

---

## 5. Rust crates vs Elixir host logic (superlean split)

Crates live under `cosmo_host/native/` beside `cosmo_kernel`/`trading_core`. NIF exposure follows the existing pattern: a thin Elixir `CosmoHost.Storefront.Native` Rustler module (precedent `CosmoHost.Native`), panics contained at the boundary, wrong-type args raise, unknown names error [Host: `native.ex`].

| Crate | Responsibility (Rust — bulk, pure, deterministic) | Explicitly not in the crate |
|---|---|---|
| `storefront_margin` | The §2 cost stack: FX rails, landed-cost formulas (CV/VoTI/GST), referral table + FBA matrix as versioned data tables loaded from the crate's data files, returns mechanics, kill-rules, FX stress test, mechanic scenario maths (bundle/coupon/S&S from §10). Pure functions: parameter set in → evaluation struct out | I/O, persistence, fee-table *updates* (a data PR, reviewed like code) |
| `storefront_match` | UPC/EAN→ASIN match scoring over Catalog-shaped fixtures, spreadsheet-row normalisation, MOQ-reality arithmetic (per-colour/size multiplication), chargeable-weight maths | HTTP/SP-API calls (Elixir connection) |
| `storefront_compliance` | §3.3 checklist rule evaluation, provenance-tier derivation from document metadata, gate-configurability evaluation (age/units/coverage arithmetic), DDP red-flag and condition-mapping guards | Judgement calls — the crate evaluates recorded facts against rules; recording facts is Elixir/human |
| `storefront_tags` | Facet algebra: tag-set matching, bundle-pair candidate generation over tag sets, variation-gap detection over family structures | Vocabulary ownership (data in the ledger, §9) |
| `storefront_upsell` | §10 ranking + forecasts: per-mechanic net-contribution maths, cannibalisation split (attach vs would-have-bought-both), promotion-overlap stacking computation | Applying anything; Amazon marketing ceilings (8%/20%/71.3%) are excluded from forecasts by construction [R:C §2.7.5] |

**Elixir (`CosmoHost.Storefront.*`) owns:** continuum node driving (`Scope`, `Listing`, `Upsell` contexts), Databend ledger writes/reads (§8), JetStream publication of domain events (candidate landed/killed, evaluation written, gate state changed — flow, not storage), connections (`Connections.SpApi`, `Connections.Keepa`, §6–7), tool dispatch + telemetry + envelope, approval posture enforcement, SKILL.json carriage, and all human-facing checklists. **No TypeScript/Python anywhere in the host proper** — fixtures and test data are JSON; any one-off analysis scripts live outside the host tree.

---

## 6. SP-API boundary (`CosmoHost.Connections.SpApi`)

- **Posture:** private developer, own company, self-authorised app — the correct path for a single-seller toolset; not a public app [R:B §4.5]. Professional plan presupposed [R:B §4.1, §4.5].
- **Roles requested — exactly five, minimum-role as a compliance feature** [R:B §4.5, §6.8]: **Product Listing** (Catalog Items, Listings Items, Product Fees estimates), **Pricing** (Product Pricing / competitive & Featured Offer data), **Amazon Fulfillment** (FBA inventory + inbound), **Inventory and Order Tracking** (orders/inventory/sales metrics, non-PII), **Finance and Accounting** (finances/fees/payouts). **Not requested:** Brand Analytics (Brand Registry brands only — pointless for a reseller of others' brands [R:B §4.5]), and no restricted/PII role (Direct-to-Consumer Shipping, Tax Invoicing) — requesting one triggers the 3-stage review and DPP obligations the programme does not need. Adding a role later = profile re-approval + re-authorisation; the design accepts that cost rather than over-requesting now.
- **Auth flow shape:** Solution Provider Portal developer profile → Amazon review (standard roles typically 1–2 weeks [R:B §4.5]) → Login with Amazon (LWA) OAuth 2.0 refresh-token flow for the authorising seller → per-call access token. (AWS SigV4 no longer required per current developer-docs summaries — **re-verify at build time**, this area changes [R:B §4.5].) The connection module follows the host's existing connection discipline [Host: `connections/ultrathink.ex`]: secrets are read inside the credential pipeline and **never enter the BEAM process as arguments, never appear in logs, argv or telemetry**.
- **Credentials placeholder — empty until Ove's Decision:** config keys exist from day one (`spapi: %{client_id: nil, client_secret: nil, refresh_token: nil, marketplace: "amazon.com.au", mode: :paper}` in `config/runtime.exs` shape, values sourced only from the server-side env file, never committed). While any value is `nil`, `store_status` reports `mode: "paper"`, `store_listing_submit` refuses naming the Decision, and **all other tools run fully against fixtures** (below). Filling the placeholder is Ove's W4 Decision-card step (PLAN W4), prepared by Muse as one switch — not a question, and never a request for him to paste a secret into chat.
- **Fixture-first buildability:** every SP-API operation the toolset uses has a recorded-shape fixture (Catalog Items, Product Fees, Listings Restrictions, Product Pricing, FBA inventory, Finances) under `cosmo_host/test/fixtures/storefront/spapi/`, and the connection takes an injectable transport (precedent: continuum node's test-seam IO map [Host: `continuum/node.ex`]). The full W3–W5 build and the W6 dry run must pass with the transport pointed at fixtures and the credential placeholder empty. SP-API's own sandbox (static responses during profile review [R:B §4.5]) is an optional second seam, not a dependency.
- **What SP-API never does in this design:** bypass gating/IP/restrictions (it cannot — [R:B §4.5]); create virtual bundles (no API exists — Seller Central only [R:C §2.1]); guarantee Featured Offer eligibility (account/ASIN-specific, checked not assumed [R:B §1.6]).

---

## 7. Keepa integration boundary (`CosmoHost.Connections.Keepa`)

- **Why Keepa and only Keepa for history:** it is the only programmatic price/BSR/Buy Box/offer-count history feed, history back to 2011, AU marketplace included; that corpus cannot be backfilled by starting a crawler today [R:C §1.1, §1.10, §1.12.1]. SellerAmp/AZInsight/RevSeller have no AU support and no public API; Tactical Arbitrage/Source Mogul are closed human tools [R:C §1.4–1.8].
- **Plan tier:** **API Starter €49/mo** (20 tokens/min, 892,800 tokens/mo) at build; scale to Developer €459/mo (250/min) only when token maths from real usage demands it — the tier decision is recorded in the ledger config, not hard-coded [R:C §1.1]. The API key is a server-side credential handled exactly like §6's (env-file, never in-process as an argument, never logged). *Buying* the subscription is an outward spend — flagged for Ove at W3 start, not assumed by this design.
- **Data taken:** per-ASIN price history, sales-rank history, Buy Box price history, offer count, and Product Finder filtering for the scope lane [R:C §1.1]. Stock figures are treated as a floor/probe, never exact inventory; sales are rank-inferred, never presented as Amazon actuals [R:C §1.1 caveat].
- **Caching into the ledger:** raw Keepa responses are cached as immutable snapshot records (§8 `storefront_keepa_snapshots`) with `fetched_at`, token cost and request fingerprint; candidate scoring reads the cache, and a configurable freshness window (default 24 h for price/rank, 7 d for slow history) decides re-fetch. Token-bucket discipline lives in the connection: a single rate-limited queue (unused tokens expire after 60 min — no hoarding logic, just pacing [R:C §1.1]).
- **Degradation path if absent:** Keepa is an *enrichment*, never a gate. Without it (no subscription, outage, tokens exhausted): candidates still scope from SP-API Catalog + source data, margin still evaluates, provenance/compliance still gate — but scope scores carry `history_signal: "absent"` and any planner forecast that would have used rank steadiness (e.g. replenishability inference, §9) is marked estimate-unavailable rather than guessed. The toolset's core loop never depends on a paid external feed being up.

### Jungle Scout — optional later integration only

Jungle Scout's API is a metered add-on (Growth Accelerator $79/mo + $29/1,000 requests entry) whose value is the AccuSales BSR→sales model — genuinely useful for demand scoring, but: (a) its own 2019 study's "84.1% accurate" means a **15.9% median error**, with independent checks at 30–40%+ error under 200 units/mo [R:C §1.2]; (b) the **licence for embedding its estimates in a tool used beyond the subscriber's own business is unverified** — an enterprise confirmation is required before any integration ships [R:Exec §open-ambiguities; R:C §1.2]. Design therefore defines only a `DemandEstimate` port (an Elixir behaviour with a `null` implementation returning `unavailable`) that a later, licence-confirmed Jungle Scout connection could fill. No W3–W6 unit depends on it. Helium 10 is not integrated at all (MCP-only, Diamond-gated, interactive use at most [R:C §1.3]).

---

## 8. Databend ledger data model

Conventions from the host's existing ledger [Host: `continuum/ledger.ex`]: Databend over the host's SQL binding; append-only event/transition tables; mutable current-state held in snapshot-style tables that are *derived* (rebuilt from the append-only record), never the truth. Domain tables are prefixed `storefront_`; continuum nodes themselves reuse `continuum_graphs/transitions/snapshots/receipts` unchanged (§1.7 node ids).

| Table | Kind | Key fields | Append-only? |
|---|---|---|---|
| `storefront_candidates` | snapshot (derived) | `candidate_id` (PK), `node_id`, `source_lane` (`alibaba`/`1688`/`amazon_us`/`wholesale_sheet`), `source_ref`, `asin` (nullable until matched), `upc_ean`, `title_claim`, `weight_kg`, `dims_cm`, `moq_units`, `scope_score`, `history_signal`, `stage`, `updated_at` | No — rebuilt from `storefront_candidate_events` |
| `storefront_candidate_events` | event | `event_id`, `candidate_id`, `seq`, `kind` (`scoped`/`enriched`/`matched`/`rescoped`/`note`), `payload` (JSON), `at`, `actor` | **Yes** |
| `storefront_margin_evaluations` | event (immutable) | `evaluation_id` (PK), `candidate_id`, `engine_version`, `fee_table_version`, `params` (full parameter set incl. every UNSOURCED user input and its source, JSON), `cash_landed_aud`, `economic_landed_aud`, `net_aud_per_unit`, `margin_pct`, `margin_per_kg`, `roi_on_landed`, `fx_stressed_net`, `verdict` (`pass`/`kill`), `kill_rule`, `at` | **Yes** — re-evaluation is a new row |
| `storefront_provenance_records` | event (immutable) | `provenance_id` (PK), `asin`, `lot_ref`, `tier` (`invoice_grade`/`receipt_only`/`none`), `doc_kind` (`invoice`/`loa`/`coo`/`test_report`/`receipt`/`other`), `supplier_name`, `buyer_name_match` (bool), `doc_date`, `units_on_doc`, `units_covered`, `pricing_only_redaction` (bool), `file_ref`, `verified_by`, `verified_at` | **Yes** — a correction is a new record superseding by `supersedes_id` |
| `storefront_gate_checks` | event (immutable) | `check_id` (PK), `account_ref`, `subject` (ASIN/brand/category), `gate_kind` (`category`/`brand`/`asin`), `state` (`approved`/`required`/`closed_to_applications`/`unknown`), `config_used` (invoice age/units/AHR values, JSON), `source` (`spapi`/`seller_central_manual`), `checked_at`, `ttl_until` | **Yes** |
| `storefront_compliance_checks` | event (immutable) | `check_id` (PK), `candidate_id`/`asin`, `class` (§3.3 class), `standard_ref`, `item`, `result` (`pass`/`fail`/`not_checked`), `evidence_ref`, `checked_at`, `checker` | **Yes** |
| `storefront_listings` | snapshot (derived) | `listing_id` (PK), `node_id`, `candidate_id`, `asin`, `sku`, `kind` (`offer_existing`/`new_asin`/`variation_child`/`bundle_virtual`), `condition_assertion`, `price_aud`, `provenance_tier_at_draft`, `mode` (`paper`/`live`), `spapi_submission_ref` (nullable), `updated_at` | No — rebuilt from `storefront_listing_events` |
| `storefront_listing_events` | event | `event_id`, `listing_id`, `seq`, `kind` (`drafted`/`validated`/`submitted`/`accepted`/`restricted`/`note`), `payload`, `at`, `actor` | **Yes** |
| `storefront_tag_assignments` | event (immutable) | `assignment_id` (PK), `subject` (candidate/listing id), `facet`, `tag`, `provenance` (`auto:<rule>`/`human:<actor>`), `evidence_ref`, `at`, `supersedes_id` (nullable — untagging is a superseding record, never a delete) | **Yes** |
| `storefront_tag_vocabulary` | config (versioned) | `vocab_version`, `facet`, `tag`, `definition`, `auto_rule` (nullable), `added_at`, `retired_at` | Versioned rows; tags are retired, never deleted |
| `storefront_upsell_plans` | event (immutable) | `plan_id` (PK), `node_id`, `listing_id`, `mechanic` (§10), `rank`, `forecast` (JSON: net contribution, cannibalisation split, assumptions), `eligibility` (JSON evidence), `overlap_guard` (`clear`/`blocked` + detail), `execution_checklist` (JSON), `at` | **Yes** — execution outcome is a continuum transition on the plan node, not an edit |
| `storefront_keepa_snapshots` | cache (immutable) | `snapshot_id` (PK), `asin`, `marketplace`, `fetched_at`, `tokens_spent`, `request_fingerprint`, `payload_ref` (raw response, content-addressed), `summary` (JSON: current price/rank, 90d/365d trend points) | **Yes** |
| `storefront_config` | config (versioned) | `config_version`, `key` (kill-rule thresholds, gate configurables, freshness windows, fee-table version pointer), `value`, `set_by`, `set_at`, `source_note` | Versioned rows |

JetStream subjects (flow only, payloads reference ledger ids): `storefront.candidate.landed`, `storefront.candidate.killed`, `storefront.evaluation.written`, `storefront.gate.changed`, `storefront.plan.emitted`.

---

## 9. Tag taxonomy design

**Approach:** a small, controlled vocabulary — tags exist only if they are in `storefront_tag_vocabulary` (§8); free-text tags are refused by `store_tags_set`. A tag is added to the vocabulary by a versioned config change with a one-line definition and, where applicable, its auto-derivation rule. This is the programme's greenfield IP [R:C §1.11.4]; the vocabulary stays deliberately small in v1.

**Facets (v1):**

| Facet | Tags (v1) | Drives |
|---|---|---|
| `replenishment` | `replenishable`, `consumable`, `durable`, `seasonal` | S&S candidacy (only `replenishable` + FBA + in-stock >90% may be planned for S&S [R:C §2.4]) |
| `bundle_role` | `bundle_anchor`, `bundle_addon`, `complementary_pair:<listing_id>` (pairing is a tag *relation* recorded on both sides), `bundle_ineligible` | Virtual-bundle candidate generation (§10) |
| `family` | `variation_parent`, `variation_child`, `variation_gap:<theme>:<value>` (a *missing* size/colour worth sourcing), `standalone` | Variation consolidation + scope lane (a `variation_gap` tag on a listed family is a sourcing brief) |
| `offer` | `sns_eligible`, `sns_funded_5`, `sns_funded_10`, `coupon_candidate`, `deal_candidate`, `btp_candidate` | Planner eligibility pre-filter (§10) |
| `risk` | `receipt_only_stock`, `gate_adjacent` (same brand as a gated ASIN), `aged_stock_watch` (>180 days modelled), `fx_sensitive` (fails at +5% stress, passes unstressed) | Human attention queues; `receipt_only_stock` is auto-applied from §3.1 tier and cannot be human-removed while the tier stands |
| `channel` | `fba`, `fbm`, `global_store_competing` (the same item is sold via Amazon Global Store — the arbitrage gap is already closed to the customer [R:A §2.1.5]) | Margin context; `global_store_competing` feeds kill-rule review |

**Auto-derivation vs human:** catalogue-derivable tags (facet `family`, `channel`) are `auto:` from Catalog/Keepa data; judgement tags (`replenishable` — purchase-cycle inference from rank steadiness is an **[Estimate]**-class signal [R:C §1.11.4]) are proposed `auto:` but require human confirmation before the planner may act on them; `risk` tags from provenance are `auto:` and authoritative. Every assignment carries its provenance (§8) so the planner can weight human-confirmed over inferred.

**How tags drive discovery:** the planner's candidate generation is facet algebra over tag sets (in `storefront_tags`): e.g. bundle pairs = `bundle_anchor` × `complementary_pair` within the same own-brand set; S&S set = `replenishable ∧ sns_eligible ∧ ¬receipt_only_stock`; variation opportunities = any `variation_gap`. No tag, no plan — the planner never scans raw listings for upsell ideas, which is what keeps its output auditable.

---

## 10. Upsell planner (`storefront_upsell` + `CosmoHost.Storefront.Upsell`)

**Ranking (from research, realistic margin case)** [R:C §2.6, Exec §7]:

1. **Subscribe & Save at 5% seller funding** — on genuinely replenishable, FBA, Brand-Registry SKUs only. Amazon funds a further 5% when a delivery holds 5+ subscription items; 0% funding is a listing-presence play with weak enrolment, 10% only for high-headroom heroes [R:C §2.4]. Forecast model: per-order contribution × a **seller-set retention curve** (Amazon publishes no lifetime/churn figure — the planner takes the curve as an explicit assumption in the plan record, never an imported vendor %) [R:C §2.4]. Eligibility evidence required in-plan: in-stock rate >90%, replenishable tag human-confirmed, no exaggerated-price screen trip.
2. **A+ Content + comparison-chart cross-sell** — free, zero per-sale cost; realistic 3–10% conversion lift on considered purchases (agency split-tests), *not* Amazon's "up to 8%/20%" marketing ceilings, which are excluded from forecasts [R:C §2.5, §2.7.5]. The comparison chart is the cross-sell surface: a deliberate good/better/best ladder of sibling ASINs, never a catalogue dump. Requires Brand Registry (own brand) — for resold brands this mechanic is simply unavailable and the planner says so.
3. **Virtual bundles at 1–5% discount** — own brand + FBA + Brand Representative/Authorised Reseller role; 2–5 component ASINs, each buyable alone, same fulfilment type, New [R:C §2.1]. Start at the minimum 1–2% that earns the "Bundles with this item" widget. **Margin guard (hard):** forecast must charge referral once on the bundle price but **FBA fulfilment per component** (nothing is kitted), and must split the audience into *incremental attach* vs *cannibalised* (would-have-bought-both) — a plan whose net is positive only by ignoring cannibalisation is refused by the crate [R:C §2.1]. Execution is a Seller Central checklist (no API) with the content rules pre-validated by the Listing domain (§1.4). Physical/manufacturer-packed bundles are a different regime (Jan 2027 rules) and are out of the planner's v1 scope [R:C §2.1].
4. **Variations (valid consolidation)** — pooled traffic for genuinely-identical-except-theme children; the planner must model the 2026 review-sharing split (reviews no longer pool across significantly-different children) and never propose force-merging different products [R:C §2.2].
5. **Below the line (planner may model, ranked last, extra guards):** coupons — post-June-2025 fee is **$5 + 2.5% of attributed sales** (AU AUD schedule not published — the plan must read the live fee from the AU coupons dashboard before any launch recommendation; the fee figure in a paper plan is labelled unverified) [R:C §2.3]; Lightning/Best Deals and Prime Exclusive Discounts — events only, day-fee + % modelled [R:C §2.3]. **Amazon Posts appears nowhere — discontinued July 2025** [R:C §2.5].

**The promotion-overlap hard guard (non-configurable):** before any plan is emitted as actionable, the planner computes the *stacked* effective discount for every target ASIN across all live/planned vehicles in the window (coupon + deal + %-off + S&S funding + bundle discount). Coupons combine with concurrent promotions and each vehicle's fees are charged separately — stacking is the costliest known failure mode in this space [R:C §2.3]. If the stacked discount would push any ASIN below its margin floor (§2.4 rule 4, as configured), the plan is emitted with `overlap_guard: "blocked"` and the conflicting vehicles named — it cannot be marked actionable until the overlap is removed or Ove explicitly signs off the stacked margin in the plan record (a recorded human act, not a config flag).

**Outputs:** plan records (§8) containing ranked mechanics, per-mechanic forecast net contribution with assumptions itemised, eligibility evidence, overlap-guard result, and — where Amazon has no API — the exact Seller Central execution checklist with validated assets (bundle title/bullets/image brief; S&S funding setting; coupon settings + budget + fee estimate). **The planner never applies a plan:** execution is a human act recorded as the plan node's `LAND` transition with evidence (§1.7). Measurement fields are designed in from the start (sessions, Unit Session %, attach rate, repeat purchase, net contribution — before/after per plan) [R:C §2.7.5].

---

## 11. Build slicing — W3/W4/W5 refined, W6 named

Sequencing respects PLAN.md tree discipline: W3+ code only in the Texas Cosmo checkout, behind the in-flight logic landing and the queued omp-sandbox removal + `.wt`/`.receipts` reconcile, with a fresh Realm PASS per workspace resumption before coding. Each unit lands through the programme's merge rule (review continuum, findings to the originating session, score recorded, merge on all-green CI).

### W3 — Scoping + margin engine

| Unit | Scope | Acceptance criteria |
|---|---|---|
| **W3.1 `storefront_margin` crate** | §2 cost stack, versioned referral/FBA tables, kill-rules, FX stress | Reproduces RESEARCH Example A (A$6.83 / 7.6% → kill rule 4), Example B (−A$2.83 → kill), and the drinkware landed fixture (cash A$8.72 / economic A$8.05 / +A$0.34 no-CoO) to the cent in `cargo test`; UNSOURCED fields are required inputs (compile/test proves no defaults exist) |
| **W3.2 Ledger + candidate continuum** | §8 tables `candidates`, `candidate_events`, `margin_evaluations`, `config`; `store/candidate/*` nodes on the existing continuum machine | A candidate can be scoped → evaluated → `landed`/`held` end-to-end in host tests with evidence refs; killed candidate `REPROPOSE`s with a changed parameter set |
| **W3.3 Scope tools + Keepa boundary** | `store_candidate_add/list/get`, `store_margin_evaluate/get`, `store_keepa_get`, `store_status`; `Connections.Keepa` with token pacing + snapshot cache; Keepa-absent degradation (§7) | Tools served via the kept-tools surface with telemetry + envelope; full flow passes with Keepa connection stubbed absent (`history_signal: "absent"`); token-bucket pacing proven in test |
| **W3.4 SKILL.json v1** | §4.3 skill (scope + margin sections complete; later sections stubbed as `proposed`) | `skill_read` returns it; manifest sha256 verifies through the existing skills path |

### W4 — Listing composer + provenance/compliance + SP-API boundary

| Unit | Scope | Acceptance criteria |
|---|---|---|
| **W4.1 Provenance + compliance** | §3.1 tiers, §3.3 checklist classes, `storefront_provenance_records`/`compliance_checks`, `store_provenance_record/get`, `store_compliance_check` | Receipt-only lot on a gated brand cannot land a candidate (host test); a failing button-battery item holds the node; document-generation-shaped requests to `store_provenance_record` return the §3.4.1 refusal |
| **W4.2 Gate checks** | §3.2 live-query model + per-gate configurables in `storefront_config`; `store_gate_check`; paper-mode human-check recording | Gate states are per-(subject, kind) with TTL; stale gate blocks landing; configurables override defaults with source recorded; **in-account verification task**: the 180/365-day and 10/100-unit defaults are checked against Ove's Seller Central text and config updated (recorded as a W4 checklist item, done when credentials exist — until then defaults stay labelled secondary-sourced) |
| **W4.3 Listing composer** | §1.4 drafts, variation-theme validator, bundle-content validator, condition guard; `store_listing_draft/validate`; listing continuum + §8 listing tables | Draft from a non-`landed` candidate refused; copied-brand-copy fixture refused; variation draft on a deprecated theme fails validation; bundle draft missing "Bundle"/contents bullet fails validation |
| **W4.4 SP-API boundary (fixture-complete)** | §6 `Connections.SpApi` with injectable transport + full fixture set; five-role request documented; credential placeholder in runtime config (empty); `store_fees_estimate`, `store_listing_submit` | Entire W4 test suite green with placeholder empty and transport on fixtures; `store_listing_submit` in paper mode returns the structured refusal naming the W4 Decision; `store_status` reports `mode: "paper"` and credential state as present/absent only. **Decision card to Ove** (credentials + developer-profile submission) is prepared at this unit's end — his step, one switch (PLAN W4) |
| **W4.5 Tagging** | §9 vocabulary v1 + `storefront_tags` facet algebra; `store_tags_set/query`; auto-derivation rules for `family`/`channel`/`risk` | Free-text tag refused; untag supersedes (history intact); `receipt_only_stock` auto-applies and cannot be human-removed while tier stands |

### W5 — Upsell planner

| Unit | Scope | Acceptance criteria |
|---|---|---|
| **W5.1 `storefront_upsell` crate** | §10 forecasts for S&S / A+ cross-sell / virtual bundles / variations; cannibalisation split; per-component FBA in bundle maths | Bundle fixture: a bundle positive only by ignoring cannibalisation is refused; S&S plan without a seller-set retention curve cannot be emitted (assumption is explicit); Amazon marketing ceilings appear nowhere in forecast code or fixtures |
| **W5.2 Overlap guard** | Stacked-discount computation across vehicles per ASIN/window (§10) | Fixture: 10% coupon + 15% deal on one ASIN in one window ⇒ plan emitted `blocked` with both vehicles named; removing one clears it |
| **W5.3 Planner tools + checklists** | `store_upsell_plan/get`; Seller Central execution checklists for bundles/S&S/coupons; A+ comparison-chart draft via Listing domain | A plan over untagged listings yields nothing (tag-gated discovery, §9); every actionable plan carries eligibility evidence + checklist; no tool in the set applies a plan (surface audit) |

### W6 — Integration & gates (named here, executed in its wave)

The paper-data dry run exercises **end-to-end, on fixtures and paper records only**: scope one Alibaba-lane candidate and one US-arbitrage candidate → Keepa enrichment (cached fixture snapshots) → margin evaluation (one passes, one is killed by a named rule — both outcomes required) → provenance recording (one `invoice_grade`, one `receipt_only` whose listing path is refused) → compliance checklist (one class failure held, then corrected) → gate checks recorded → listing drafts composed and validated (one offer-on-existing-ASIN, one variation family, one virtual-bundle draft with content validation) → tags assigned → upsell plans emitted for the listed set (one S&S plan, one bundle plan, one coupon plan **blocked by the overlap guard**) → leverage pass (`qua_gates_run` + roster receipts) attached. No live SP-API call, no live selling [PLAN W6].

### W7 — Verification & close

Per PLAN.md: full gates, docs, `.planning` write-back, programme close. This design's open items carried there: AU coupon AUD fee schedule (verify in Seller Central), refund-administration-fee AU confirmation, ABF Notice-of-Objection mechanics, AU Brand Registry pending-trademark question — all §7-listed research ambiguities [R:B §7], none blocking the fixture-first build.

---

## Appendix — traceability index (design → research)

| Design element | Research trace |
|---|---|
| Margin-first value proposition; kill early | Exec §1–2; A §2.7 |
| Freight live-quote only; planning bands flagged | Exec §8; A §1.4, §2.5 |
| GST three regimes; FBA-AU trap; dual landed costs | A §1.5, §2.3 |
| ChAFTA CoO flag; US duty never defaulted 0 | A §1.5, §2.3 |
| FX rails 0.5% vs 4%; ±5% stress (ASSUMPTION) | A §2.4 |
| Referral/FBA/storage/aged tables | A §2.2, §2.6; B §5.3 |
| Returns allowance 2–5%, start 5% | A §2.6 |
| Provenance tiers; 180/365-day, ≥10-unit configurables | B §1.2–1.3, §2.2, §7.1 |
| Three gate kinds; live query, no static list | B §2.1–2.3 |
| Mandatory standards per product class | B §3.2 |
| Hard lines as refusals (11 lines) | B §6.1–6.11 |
| Store ≠ listing; Brand Registry bar | Exec §4; B §4.2–4.3 |
| SP-API five roles; private developer; LWA | B §4.5 |
| Keepa integrate (Starter €49); JS optional/licence | C §1.1–1.2, §1.12 |
| Build natively: matcher, restriction checker, variation, composer, analytics | C §1.10–1.12 |
| Upsell ranking S&S > A+ > bundles; coupon repricing; Posts dead | C §2.3–2.6; Exec §7 |
| Overlap guard as hard block | C §2.3, §2.7.3 |
| Bundle per-component FBA + cannibalisation | C §2.1 |
