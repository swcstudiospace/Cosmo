# Cosmo Storefront Toolset — Research Seat C: Tooling Landscape & Realistic Upsell Mechanics

**Programme:** Cosmo Storefront Toolset (W1, commissioned by Ove 2026-12-29)
**Seat:** C — Tooling landscape + upsell mechanics
**Date of research:** 29 December 2026 (sources checked Nov–Dec 2026 as cited)
**Scope note:** Prices are as published by vendors / reputable trackers checked on the dates stated in each citation. Prices change; re-verify in Seller Central / vendor checkout before committing. Figures labelled **[Vendor marketing]** are the seller's own claim, not independently verified. Figures labelled **[Estimate]** are arithmetic or third-party estimates, not Amazon-published facts. AU-specific figures are in AUD ex-GST unless stated.

---

## Executive summary — the split in one paragraph

**Integrate the data moat, build the decision layer.** No incumbent sells a reusable, licensable feed of (a) long-run Amazon price / sales-rank / Buy Box history or (b) calibrated BSR→sales estimates that Cosmo can legally redistribute or build a product on top of, except **Keepa (paid API)** and, for keyword/sales-estimate slices, **Jungle Scout (paid API add-on)** and **Helium 10 via MCP (Diamond-gated, not a general API)**. Everything else in the landscape — SellerAmp, Tactical Arbitrage, AZInsight, RevSeller, Source Mogul — is a closed end-user tool with **no public API found**; you can subscribe a human to them, you cannot integrate them. Conversely, the parts Cosmo actually wants to own — candidate pipeline, margin engine, listing composer, tag taxonomy, upsell planner — are mostly **buildable natively on Amazon's own free Selling Partner API (SP-API)**: Catalog Items, Product Pricing, Product Fees, Listings, A+ Content and Reports/Brand Analytics APIs are free (planned SP-API fees were cancelled in May 2026). So: **buy Keepa API for history, optionally buy Jungle Scout API for demand estimates, build everything else on SP-API + Cosmo's own fee/margin logic.** Do not try to rebuild Keepa's history corpus or Jungle Scout's/Helium 10's estimation models in W1 — that is a multi-year data-collection moat, not a feature.

**Strongest realistic upsell mechanics (see Part 2 for maths):** (1) **Subscribe & Save at 0–5% seller funding on genuinely replenishable SKUs** — the only mechanic where Amazon itself funds part of the discount (5% at 5+ items in a delivery) and the payoff is lifetime repeat orders, not a one-off basket lift; (2) **Virtual bundles of own-brand, FBA, complementary ASINs priced ≥1% below the sum of parts** — zero repackaging, zero new inventory, new ASIN/discovery surface, provided the discount + double FBA fulfilment fees still clear margin; (3) **A+ Content (Basic, free with Brand Registry) + comparison chart cross-sell** — free, no per-sale fee, Amazon claims up to 8% sales lift **[Vendor marketing — Amazon]**, independent/agency split-tests put a realistic 3–10% conversion lift on considered purchases. Coupons rank *below* these three post-June-2025 because the new $5 + 2.5%-of-attributed-sales fee makes them a paid conversion tool, not a cheap badge.

---

# PART 1 — Tooling landscape

## 1.1 Keepa

**What it does.** Price / sales-rank / Buy Box / offer-count history charts (in-browser extension overlay + web app), product tracking and price-drop alerts, Product Finder (catalogue search/filter), Deals, seller tracking. It is a *history and monitoring* tool, not a sourcing scanner and not a listing writer. Pro adds sales-rank, Buy Box, stock and seller data and Product Finder / Search Insights.

**Pricing (EUR only).**
- Free: price-history charts + alerts.
- Keepa Pro: **€29/month or €290/year (€24.17/mo)** — single-user, track 10,000 products, basic API at 1 token/min. Source: Keepa via ThirdPartyReport, *Keepa review* — https://thirdpartyreport.com/tools/keepa/
- API (separate subscription, monthly only): **Starter €49/mo (20 tokens/min, 892,800/mo); Developer €459/mo (250/min); Business €2,499/mo (2,000/min); Enterprise €11,099/mo (10,000/min)**; custom rates 20–50,000 tokens/min (e.g. 500/min = €879/mo). Every API plan includes every endpoint and all 11 Amazon marketplaces. Source: Keepa, *API plans* — https://keepa.com/api/pricing ; corroborated by EcomInsights, *Keepa Pricing in 2026* — https://ecominsights.io/keepa-pricing/

**API / export.** **Yes — the best API in this landscape.** Documented REST API: Product, Product Finder, Search, Deals, Lightning Deals, Best Sellers, Seller Info/Finder, Category, Tracking, Graph Image APIs. Token-bucket pricing (tokens refill per minute, unused expire after 60 min). Pro also allows Product Viewer import/export. This is the *only* tool here designed for programmatic integration at catalogue scale.

**Data sources.** Keepa's own crawlers updating tracked products (popular items hourly per a Keepa developer statement quoted in 2020), plus data contributed via its browser extension (product page data, cart-based stock probing — adding an offer to a cart and reading how many units Amazon accepts, typically top-10 offers). History back to **2011** (Keepa epoch 1 Jan 2011). Sources: Databaaba, *How Keepa and Helium 10 Get Data* — https://www.databaaba.com/blog/how-keepa-helium-10-get-data/ ; DeepWiki Keepa API docs, *Historical Time Series Data* — https://deepwiki.com/akaszynski/keepa/4.2-historical-time-series-data
**Caveat:** stock figures are a floor/probe, not exact inventory; sales are *inferred from rank history*, Keepa does not have Amazon's actual unit sales for competitors.

## 1.2 Jungle Scout (Catalyst / Cobalt)

**What it does.** Private-label / brand product research suite: Product Database (750M+ ASINs claimed), Opportunity Finder (niche scoring), Keyword Scout, Rank Tracker, Listing Analyzer/Builder, Sales Estimator (BSR→monthly sales), Supplier Database (US Customs import records), Product Tracker, plus own-account Sales Analytics / Ads Analytics when Seller Central is connected. Cobalt is the enterprise brand/agency tier; Cloud = raw datasets; Consult = custom reports.

**Pricing (USD).**
- Catalyst **Starter $49/mo ($29/mo annual, $348/yr)** — 1 seat, Product Tracker 50, Sales Estimator 500/mo, 100 Product Database/Opportunity searches/mo, no CSV export, no API, no Supplier Database.
- **Growth Accelerator $79/mo ($49/mo annual, $588/yr)** — Product Tracker 150, Sales Estimator 1,000/mo, Rank Tracker 500 keywords, API trial 100 requests.
- **Brand Owner + CI $149/mo ($129/mo annual, $1,548/yr)** — 3 seats, Product Tracker 2,000, Sales Estimator 5,000/mo, unlimited Keyword Scout, Rank Tracker 5,000.
- Extra seats $49/mo. **Cobalt: no published price, demo/quote only.**
Sources: Jungle Scout Help Center, *Information about our Membership Plans* — https://support.junglescout.com/hc/en-us/articles/26264588139799-Information-about-our-Membership-Plans ; Seller Tools Index, *Jungle Scout pricing* — https://sellertoolsindex.com/pricing/jungle-scout/

**API / export.** **Yes, but gated and metered.** API only on Growth Accelerator and above (and Cobalt by contract): **100 requests included, then 1,000/mo $29, 4,000/mo $99, 10,000/mo $199, overage $0.05/request**; >10k/mo is custom/sales. Documented developer portal, official Python client, Postman collection. Endpoints cover keyword search estimates, estimated sales, pricing trends. CSV export is blocked on Starter, available on higher tiers. Source: AMZToolset, *Jungle Scout API: Pricing, Endpoints, Limits and MCP* — https://amztoolset.com/jungle-scout-api/
**Licence implication:** this is an *own-business / subscriber* API priced per request — embedding Jungle Scout estimates into a product sold to third parties needs a Cobalt/enterprise conversation, not the $29 add-on. **Not verified for redistribution — mark as licence risk.**

**Data sources.** Proprietary **AccuSales** model: BSR + category + pricing/inventory signals, calibrated against benchmark/order/shipment data contributed by opted-in sellers. Jungle Scout's own description: algorithms "refining data from orders, shipments, Best Seller Rank, inventory, pricing, categories, and subcategories". Source: AMZToolset, *Jungle Scout Sales Estimator* — https://amztoolset.com/jungle-scout-sales-estimator/
**Accuracy — do not treat as fact:** Jungle Scout's oft-quoted "84.1% accurate" is from its **own 2019 study and actually means a median error of 15.9%** (same source above). Independent/community checks summarised in 2026 reviews put error at ~15–20% for high-velocity products and **30–40%+ for <200 units/mo** **[Estimate — third-party]**. Source: Ecommerce Times, *Jungle Scout in 2026: Can the Pioneer Hold Its Ground?* — https://ecommerce-times.com/jungle-scout-in-2026-can-the-pioneer-hold-its-ground/

## 1.3 Helium 10

**What it does.** The broadest suite: Black Box (product research), Xray (Chrome overlay), Cerebro (reverse-ASIN keyword research), Magnet (keyword research), Keyword Tracker, Listing Builder + AI Listing Builder, Profits (own-account P&L), Market Tracker, Helium 10 Ads (PPC automation, 2% managed-spend fee on Diamond), inventory/refund tools, review follow-up. Covers Amazon + Walmart + TikTok Shop.

**Pricing (USD).**
- Free: limited tools/extension.
- **Platinum $129/mo ($99/mo annual)** — aimed at $0–$100k/yr sales; product + keyword research (≈100 keyword searches/mo per third-party tracking), 2 connected accounts.
- **Diamond $359/mo ($279/mo annual)** — $100k–$10M/yr; adds Helium AI agent, **Helium 10 MCP (up to 1,000 calls included)**, AI Listing Builder, Ads automation, inventory, full Profits.
- **Enterprise from $1,499/mo, billed annually** — 10+ users, 15+ accounts, up to 5,000 ASINs.
- MCP is a **$50/mo add-on on Platinum** per third-party pricing-page reads.
Sources: Helium 10, *Plans & Pricing* — https://www.helium10.com/huemor-pricing/?h10_intlink=brands-42080--new-video-hero ; Hokai, *Helium 10 Review (2026)* — https://hokai.io/hub/tools/helium-10 ; ThirdPartyReport, *Helium 10 review* — https://thirdpartyreport.com/tools/helium-10/

**API / export.** **No general public data API stated.** The integration surface in 2026 is the **MCP connector: 40+ tools exposed to Claude / ChatGPT / Cursor / custom agents** (keywords, competitor listings, ad diagnostics, account profit), Diamond-included up to 1,000 calls. Third-party review explicitly scores it: "Seller Central account connections and an MCP connector; **no general data export or API stated**" (ThirdPartyReport, URL above). **Implication:** Cosmo can *consume* Helium 10 interactively via MCP if Ove subscribes to Diamond, but cannot treat Helium 10 as a bulk data pipeline or embed its data in a shipped product without a commercial agreement. **Not-found: no published bulk API pricing.**

**Data sources.** Mix: (1) own-account data via SP-API when the seller connects Seller Central (exact, for Profits/Ads); (2) public-page crawling for research/keyword data; (3) modelled sales/search-volume estimates (method not published, no outside accuracy test — same class as Jungle Scout). Source: Databaaba, *How Keepa and Helium 10 Get Data* — https://www.databaaba.com/blog/how-keepa-helium-10-get-data/

## 1.4 SellerAmp SAS (Sourcing Analysis Simplified)

**What it does.** Single-product *buy / don't-buy* checker for retail arbitrage, online arbitrage and wholesale: on-page profit/ROI calculator, seller eligibility, restriction / IP / hazmat alerts, Buy Box analysis, offers + stock, rank & price history panels (30/90/180 days), Advanced Search (200+ criteria). Chrome extension + web app + iOS/Android app (barcode scan). **7 marketplaces: US, CA, UK, DE, FR, IT, ES — note: no AU.**

**Pricing (USD).** **Getting Started $19.95/mo ($199.50/yr)** — 1,000 lookups/mo; **Getting Serious $29.95/mo ($299.50/yr)** — unlimited lookups (fair use), most popular; **Going Pro $49.95/mo ($499.50/yr)** — teams, unlimited users/profiles, team analytics. 14-day free trial on all plans. Annual = 2 months free. Sources: SellerSonar, *SellerAmp Pricing 2026* — https://sellersonar.com/blog/compare/selleramp-pricing/ ; Gappsy, *SellerAmp SAS Review* — https://www.gappsy.com/tools/selleramp-sas/

**API / export.** **No public API found.** No developer docs, no API plan, no bulk export product published. Advanced Search results are an in-app feature with per-plan result caps (10 / 50 / 1,000+ per search by tier). Source: SnapFBA, *SellerAmp (SAS): pricing, pros and cons* — https://snapfba.com/software/selleramp/
**Implication:** human subscription only. Its *calculator logic*, however, is trivially rebuildable (fees via SP-API Product Fees + COGS inputs) — see §1.9.

**Data sources.** Live Amazon listing data via the extension/app at lookup time + its own rank/price history panels; fee estimates from Amazon fee schedules for the ASIN's category/size. It answers at the moment of lookup and **does not monitor the ASIN after purchase** (SellerSonar, URL above) — i.e. no Keepa-style longitudinal moat claimed.

## 1.5 Tactical Arbitrage (Threecolts / Seller 365)

**What it does.** Bulk *sourcing scanner*, the opposite end from SellerAmp: cloud scans of **1,400+ retail sites** matched to Amazon, plus Wholesale Finder (supplier spreadsheet → Amazon matches), Reverse Search (Amazon → source), Amazon Flips, Library (books), Quick Picks, Always Be Scanning (continuous background scans), IP Alert Filter, Restriction Checker (bulk, up to 1,000 ASINs/UPCs). Requires an Amazon Professional seller account for live searches. **12 Amazon marketplaces including AU** (per Threecolts pages summarised by reviewers).

**Pricing (USD) — packaging has moved; both views exist in Dec 2026 sources, flag this to buyers.**
- Standalone solo plans listed Nov 2026: Flip Pack $59/mo ($50 annual), Wholesale $69 ($58), Online Arbitrage $89 ($75), OA+Wholesale $109 ($91), Full Suite $129 ($108), Pro $159 ($125, 10 concurrent / 20 queued scans vs 4/3 standard). Source: ThirdPartyReport, *Tactical Arbitrage review* — https://thirdpartyreport.com/tools/tactical-arbitrage/
- **Seller 365 bundle (the route Threecolts now pushes): Standard $69/mo ($65 annual, $780/yr, 1 user), Teams $129 ($119), Pro $199 ($183)** — includes Tactical Arbitrage + ScoutIQ/Scoutify/ScoutX, InventoryLab, SmartRepricer, FeedbackWhiz apps. Source: RevenueGeeks, *Tactical Arbitrage Price & Plans* — https://revenuegeeks.com/software/tactical-arbitrage/pricing

**API / export.** **No public API found.** Results are consumed in-app / saved results (25,000 per search type on Standard, 50,000 on Pro bundle) with in-app export for sourcing workflows; no developer API, no documented data licence for redistribution. The moat is the **retailer-site crawler fleet + product-matching (UPC/ASIN + confidence scoring)** — expensive and brittle to rebuild (1,400 site adapters that break as retailers change markup / bot defences).

**Data sources.** Its own cloud crawlers over retailer sites + supplier lists, matched to Amazon catalogue/pricing; profit/ROI computed from Amazon fees + source price at scan time. Freshness is scan-time, not continuous history.

## 1.6 AZInsight (AsinZen)

**What it does.** Chrome extension overlay for OA/RA/wholesale buy decisions: hazmat checker, seller-restriction checker, brand/IP alerts (Starter); FBA/FBM profit calculator, stock checker, **variation viewer**, sales/revenue estimates, ZenGraph price/rank history, ScanEZ mobile scanner, Google Sheets add-on for bulk supplier lists (Advanced). **8 Amazon marketplaces (US, CA, MX, UK, DE, FR, IT, ES — no AU) + Walmart.**

**Pricing (USD).** **Starter $7.95/mo ($59.95/yr)** — restrictions/hazmat/alerts only, *no profit calculator*; **Advanced $19.95/mo ($149.95/yr list; $114.95 first year for new customers)** — everything above. 30-day free trial, no card. Sources: SellerSonar, *RevSeller vs AZInsight* — https://sellersonar.com/blog/compare/revseller-vs-azinsight/ ; SellerSift, *AZInsight Review* — https://sellersift.vercel.app/tools/azinsight/

**API / export.** **No public API found.** Closest thing is the **Google Sheets add-on** (Advanced) for bulk analysis — a human spreadsheet workflow, not an integration API.

**Data sources.** Own ZenGraph history (Keepa is *not* mentioned on AsinZen's site per a checked Aug 2026 comparison — treat history depth/coverage as unverified vs Keepa); live fee/eligibility data requires the user to authorise their Amazon account. Source: AMZFinder, *AZInsight Alternatives* — https://www.amzfinder.com/blog/azinsight-alternatives/

## 1.7 RevSeller

**What it does.** Deliberately narrow Chrome extension: **on-page FBA & FBM profit/ROI/margin calculator + Variation Viewer** (every child ASIN's price/rank/offer data in one grid), restriction / hazmat / IP / meltable alerts, breakeven + max-cost targets, spreadsheet upload (UPC/ASIN), mobile app with barcode scan. **Amazon.com and Amazon.ca only — no AU, no UK.**

**Pricing (USD).** Single plan: **$99.99/year ($8.33/mo billed annually) or $19.99/mo**; 30-day free trial, no payment info. Source: AMZFinder, *RevSeller Review (2026)* — https://www.amzfinder.com/blog/revseller-review/ ; corroborated by SellerSonar comparison (URL in §1.6).

**API / export.** **No public API found.** It *consumes* SP-API under the user's own authorisation to pull fees/prices (vendor advises double-checking its fee estimates against Amazon's own calculator — estimates can drift). No outbound API/export product.

**Data sources.** Live Amazon page + SP-API fee/price data at view time. No history charts (none listed vs AZInsight) — it is a present-tense calculator, which is exactly why it is cheap and exactly why it has no moat Cosmo needs.

## 1.8 Source Mogul

**What it does.** UK-first online-arbitrage scanner: scans **700+ retailers** (third-party count; vendor says "hundreds/thousands of products"), retailer search, Amazon category search, wholesale list upload, The Locker (pre-computed UK lead list with profit/ROI/sales estimates + 90-day price history), Europe Scout (DE/FR/IT/ES vs UK price arbitrage), Storefront Scout (track rival sellers' new listings), stock checker, scheduled/recurring scans with dashboard/email/Discord alerts, Anysite Chrome extension. Pro Seller connection adds live sales rank, enhanced profit calc, direct listing.

**Pricing (GBP, single full-access plan).** **£79.99/mo monthly; £799.99/yr (£66.67/mo annual)** on the vendor pricing page; US page lists $79.99/mo. Trial length is inconsistent across vendor pages (3 / 7 / 14 days all appear) — **flag: verify at checkout.** Sources: SourceMogul, *Pricing* — https://www.sourcemogul.com/pricing/?_ga=2.239181827.1029797766.1671669374-1192809145.1671669374 ; Flipshed, *SourceMogul: pricing, features and alternatives* — https://flipshed.com/us/tools/sourcing/sourcemogul (notes the pricing-page inconsistencies and a Keepa integration listed among its integrations).

**API / export.** **No public API found.** Discord webhooks for alerts are the only machine-outbound integration published. Wishlist/filter-profile workflows are in-app.

**Data sources.** Own retailer crawlers (24/7 scanning per vendor) matched to Amazon; 90-day price history in The Locker; a listed **Keepa integration** (Flipshed, URL above) suggests at least part of its history data is bought in, not self-built — consistent with the industry pattern.

## 1.9 The substrate underneath all of them: Amazon SP-API (build on this)

Every serious tool above is, at bottom, SP-API + a crawler + a model. SP-API itself is **free in 2026**: Amazon planned a $1,400/yr developer fee + per-GET usage fees and **cancelled both in May 2026** ("will not move forward with the SP-API usage and annual fees at this time"). It requires a Professional selling plan (US $39.99/mo; **AU A$49.95/mo ex-GST**, §2.0). Relevant free APIs: **Catalog Items** (ASIN lookup by UPC/EAN/ISBN, attributes, images), **Product Pricing** (competitive/Buy Box pricing), **Product Fees** (referral + FBA fee estimates, batch of 20), **Listings Items / Feeds** (create/update listings), **A+ Content API**, **Reports + Brand Analytics** (search terms, repeat purchase, demographics — Brand Registry gated), Orders / Finances / FBA Inventory. Rate limits are per-operation; private (own-account) apps are self-authorised, public apps need Amazon security review + yearly re-authorisation by each seller.
Sources: Databaaba, *SP API Fees 2026: Amazon Cancelled the $1,400 Fee* — https://www.databaaba.com/blog/sp-api-fees/ ; MarketplaceAdPros, *Amazon Selling Partner API (SP-API) Explained for 2026* — https://marketplaceadpros.com/guides/amazon-selling-partner-api-sp-api-explained/ ; Mahavio, *Amazon SP-API explained* — https://mahavio.com/docs/amazon-sp-api-explained
**Hard limit SP-API does NOT solve:** no competitor sales history, no BSR history time-series, no keyword search-volume history, no retailer prices. That gap is precisely Keepa's / Jungle Scout's / Helium 10's business.


## 1.10 Capability matrix

Legend: ● = core strength · ◐ = partial / add-on / higher tier · ○ = absent or not found. "Build vs integrate" is Cosmo's recommended posture, with the deciding reason.

| Capability | Keepa | Jungle Scout | Helium 10 | SellerAmp | Tactical Arb. | AZInsight | RevSeller | Source Mogul | SP-API (native) | **Cosmo: build or integrate?** |
|---|---|---|---|---|---|---|---|---|---|---|
| Price / BSR / Buy Box history (years) | ● | ◐ (tracker window) | ◐ | ◐ (30–180d panels) | ○ | ◐ (ZenGraph, unverified depth) | ○ | ◐ (90d in Locker) | ○ | **INTEGRATE — Keepa API.** Data moat: history back to 2011 cannot be backfilled by starting a crawler today. |
| Sales / demand estimates (BSR→units) | ◐ (rank-derived, own app) | ● AccuSales | ● modelled | ◐ estimates | ◐ at scan | ◐ Advanced | ○ | ◐ Locker | ○ | **INTEGRATE (phase 2) — Jungle Scout API** for demand scoring; treat as directional (±16% median error even on vendor's own study). Do not build a model until Cosmo has its own sellers' actuals to calibrate against. |
| Keyword research / search volume | ○ | ● Keyword Scout | ● Cerebro/Magnet | ○ | ○ | ○ | ○ | ○ | ◐ Brand Analytics (own brand only, free) | **BUILD on Brand Analytics for own-brand; INTEGRATE Helium 10 via MCP or JS API only if competitor keyword data becomes a paid requirement.** No free source exists. |
| Product / niche research & filtering | ◐ Product Finder | ● Product DB / Opportunity Finder | ● Black Box | ◐ Advanced Search | ◐ scan filters | ○ | ○ | ◐ filters | ◐ Catalog search | **BUILD the pipeline UX; feed it Keepa Product Finder (API) + SP-API Catalog.** The workflow is Cosmo's value; the raw catalogue is commodity. |
| Single-ASIN profit / ROI calculator | ○ | ◐ | ● Profits (own acct) | ● core product | ● at scan | ● Advanced | ● core product | ● | ● Product Fees API | **BUILD natively.** Pure arithmetic: SP-API Product Fees (referral + FBA estimate) + COGS + inbound + GST handling. Every incumbent's calculator is this same maths; no licence needed, no moat to buy. AU fee tables in §2.0. |
| Bulk sourcing scan (retailer → Amazon) | ○ | ○ | ○ | ○ | ● 1,400+ sites | ○ (Sheets bulk only) | ○ (sheet upload) | ● 700+ sites | ○ | **BUILD LATER / PARTNER, not W1.** Crawler-fleet moat (site adapters, matching, bot-defence churn). If OA sourcing is ever in scope, subscribe a human to Tactical Arbitrage / Source Mogul first and validate demand before building any crawler. |
| Wholesale spreadsheet → Amazon match | ○ | ◐ Supplier DB (imports) | ◐ | ◐ | ● Wholesale Finder | ◐ Sheets add-on | ◐ sheet upload | ● list upload | ◐ Catalog by UPC/EAN (20/batch) | **BUILD natively (light version).** SP-API Catalog Items resolves UPC/EAN→ASIN in batches of 20; pair with Product Fees batch for margin-per-line. This is a genuinely buildable Cosmo wedge. |
| Restriction / eligibility / IP / hazmat flags | ○ | ○ | ◐ | ● | ● bulk checker | ● Starter core | ● | ◐ | ● Listings Restrictions via SP-API | **BUILD natively** on SP-API listing-restrictions + own IP/hazmat rule tables. Incumbents' advantage is curated alert lists, not technology — start with SP-API truth. |
| Variation viewer / family analysis | ○ | ◐ | ◐ Xray | ◐ | ○ | ● Advanced | ● signature feature | ○ | ● Catalog variation relationships | **BUILD natively.** Catalog Items API exposes parent/child relationships; RevSeller's grid is a presentation of public catalogue data. No integration needed. |
| Listing creation / optimisation | ○ | ◐ Listing Analyzer | ● Listing Builder / AI Builder | ○ | ◐ direct list (Pro conn.) | ○ | ○ | ◐ direct list (Pro conn.) | ● Listings + Feeds + A+ APIs | **BUILD natively (Cosmo Listing Composer)** on SP-API Listings/Feeds/A+ APIs. Helium 10's builder is UX + keyword data, not a data moat Cosmo must rent for its own listings. |
| Own-account P&L / sales analytics | ○ | ● connected acct | ● Profits | ○ | ◐ InventoryLab in bundle | ○ | ○ | ○ | ● Orders/Finances/Reports | **BUILD natively** on SP-API Finances/Reports. Exact own-account data beats any third-party estimate. |
| PPC / ads management | ○ | ◐ Ads Analytics | ● H10 Ads | ○ | ○ | ○ | ○ | ○ | ◐ Ads API (separate, free) | **OUT OF SCOPE for W1.** Note only: Ads API is a separate free authorisation from SP-API. |
| Public API for integration | ● full REST, €49+/mo | ● metered add-on | ○ (MCP only, Diamond) | ○ not found | ○ not found | ○ not found | ○ not found | ○ not found | ● free | — |
| AU marketplace support | ● (11 marketplaces incl. AU) | ◐ (verify plan; US-centric) | ◐ (24+ claimed) | ○ **no AU** | ● (12 incl. AU) | ○ **no AU** | ○ **US/CA only** | ○ UK/US focus | ● amazon.com.au | **AU check kills half the arbitrage tools for an AU-first storefront.** SellerAmp, AZInsight and RevSeller cannot be the AU answer even as human subscriptions. |

## 1.11 Mapping the five Cosmo modules against the landscape

| Cosmo module | What the landscape proves | Recommended construction |
|---|---|---|
| **1. Scope / candidate pipeline** (find, filter, shortlist ASINs/supplier lines) | Jungle Scout Product Database + Opportunity Finder is the UX benchmark; Tactical Arbitrage/Source Mogul own bulk retailer scanning; Keepa Product Finder owns history-aware filtering. | Build the pipeline (stages, scoring, shortlist, notes) in Cosmo. Data in: SP-API Catalog (identity/attributes) + Keepa API (history, rank trend, offer count) + optionally Jungle Scout API (demand estimate). Do **not** build retailer crawlers in W1. |
| **2. Margin engine** (landed cost → net margin per ASIN/bundle/promotion) | SellerAmp/RevSeller/AZInsight prove sellers pay for fast, trustworthy per-ASIN maths — and that the maths itself is undifferentiated fee arithmetic. AU twist incumbents mostly ignore: GST, AU referral tiers by price band, AU FBA price-band fees (§2.0). | **Build natively, this is a Cosmo differentiator for AU.** SP-API Product Fees as the live fee source, AU fee-schedule fallback tables, COGS/inbound/prep inputs, and scenario modes for every Part-2 mechanic (bundle, coupon, S&S, variation) so a promotion is never launched without its net-margin-after-fees number. |
| **3. Listing composer** (title/bullets/A+/images brief, variation structure) | Helium 10 Listing Builder is the benchmark; its edge is keyword data + templates, both replicable for own-brand work with Brand Analytics. | Build natively on SP-API Listings/Feeds/A+ APIs. Include variation-family validator (theme validity per category, §2.3) and bundle-content validator (title must contain "Bundle", first bullet names contents, §2.2) as first-class checks — incumbents largely don't validate policy, Cosmo can. |
| **4. Tag taxonomy** (internal tags: replenishable, bundle-able, giftable, S&S-eligible, variation family, seasonality…) | **No incumbent offers this as a product.** Tools tag implicitly (IP alerts, hazmat) but there is no cross-tool taxonomy for *upsell intent*. This is greenfield. | **Build natively — Cosmo original IP.** Tags are the join key for the upsell planner: e.g. `replenishable` → S&S candidates; `complementary-pair` → bundle candidates; `variation-gap` → missing size/colour. Derive auto-tags from Keepa/SP-API data (purchase cycle from rank steadiness is an **[Estimate]** — validate against own repeat-purchase data in Brand Analytics). |
| **5. Upsell planner** (bundles, variations, coupons, S&S, Store/A+ cross-sell plans with margin forecasts) | **No incumbent does this end-to-end.** Jungle Scout/Helium 10 optimise the single listing; arbitrage tools optimise the buy. Nobody plans the *basket* with per-mechanic fee/discount maths and policy validation. This is the programme's clearest gap in the market. | **Build natively — the flagship.** Consumes modules 1–4 + Part-2 rules engine. Execution remains partly manual by Amazon's design (e.g. Virtual Bundles have **no API** — Seller Central only, §2.2), so the planner's job is: propose → validate eligibility/policy → forecast net margin → generate the exact Seller Central checklist/assets → track result. Do not promise one-click execution Amazon does not offer. |

## 1.12 Build vs integrate — recommendation list (Part 1 conclusion)

**INTEGRATE (buy, don't build):**
1. **Keepa API — Starter €49/mo to start** (Keepa, https://keepa.com/api/pricing). Reason: irreplaceable longitudinal data moat (history to 2011); clean documented REST API; includes AU. Scale tier only when token maths demands it (Developer €459/mo at 250 tokens/min).
2. **Jungle Scout API add-on — only when demand estimates are needed, Growth Accelerator $79/mo + $29/1,000 requests entry** (AMZToolset, https://amztoolset.com/jungle-scout-api/). Reason: calibrated BSR→sales model Cosmo cannot replicate without seller panel data. **Condition: confirm licence permits Cosmo's intended use before building a customer-facing feature on it.**
3. **Helium 10 Diamond via MCP — optional, human/AI-assist use only ($359/mo)** (Helium 10, https://www.helium10.com/huemor-pricing/?h10_intlink=brands-42080--new-video-hero). Reason: best competitor keyword tooling (Cerebro) for occasional research. Not a pipeline dependency.

**BUILD natively on SP-API (free) + Cosmo logic:**
4. Margin engine (Product Fees API + AU schedules) — §2.0.
5. Wholesale/supplier-list matcher (Catalog Items by UPC/EAN, batch 20 + Fees batch).
6. Restriction/eligibility checker (SP-API Listings Restrictions).
7. Variation viewer + family validator (Catalog Items relationships).
8. Listing composer + A+ composer (Listings, Feeds, A+ Content APIs).
9. Own-account analytics (Orders, Finances, Reports, Brand Analytics).
10. Tag taxonomy + upsell planner (original Cosmo IP, no incumbent equivalent).

**SUBSCRIBE A HUMAN (validate demand, don't integrate):**
11. Tactical Arbitrage via Seller 365 Standard $69/mo *only if* OA sourcing becomes a real workflow (RevenueGeeks, https://revenuegeeks.com/software/tactical-arbitrage/pricing). AU-supported, unlike SellerAmp/AZInsight/RevSeller.
12. SellerAmp / AZInsight / RevSeller: **do not adopt for AU** (no AU marketplace support — §§1.4, 1.6, 1.7). Fine tools for US/UK/EU arbitrage; irrelevant to an amazon.com.au storefront.

**DO NOT BUILD (in W1, arguably ever):**
13. A Keepa competitor (history cannot be backfilled), a BSR→sales model trained on no data, a 1,400-site retailer crawler fleet, a keyword-volume panel. Each is a company, not a feature.

---

# PART 2 — Realistic upsell mechanics on Amazon

## 2.0 Baseline: the AU margin stack every mechanic sits on

Worked AU fees (ex-GST, amazon.com.au), checked Nov 2026 against Amazon AU's published pricing page:
- Professional plan **A$49.95/mo**; Individual A$0.99/item.
- Referral fee **6–15% by category, on the total buyer-paid price incl. delivery/gift wrap, no min/max**. Examples: Home & Kitchen **13%**; Beauty/Health **8% up to A$20, 13% above**; Consumer Electronics 8%; Toys 12%; Everything Else 15%; media adds A$1.00 closing fee.
- FBA fulfilment **from A$3.20/unit**; e.g. small envelope ≤75g **A$4.55** (item ≥A$13) / A$3.64 (<A$13); 501–1,000g parcel **A$9.22** (≥A$13). Since 10 June 2026 FBA fees vary by **price band (<A$13 / A$13–19.99 / ≥A$20)** — a small price move across a band can change the FBA fee by more than the price move. Storage **A$37.00/m³/mo Jan–Sep, A$51.80 Oct–Dec** (standard size).
Sources: Ecommerce Circle, *Amazon Seller Fees Australia: What You Pay in 2026* — https://www.ecommercecircle.com.au/amazon-seller-fees-australia/ ; Ceilr, *Amazon Australia Seller Fees 2026* — https://ceilr.com/amazon-australia-seller-fees ; Epic Tax, *Amazon FBA Australia Fees and GST: A Worked Example (2026)* — https://www.epictax.com.au/resources/articles/amazon-fba-australia-fees

**Worked baseline [Estimate — arithmetic on the sourced fees above]:** A$44.00 Home & Kitchen FBA sale (501–1,000g parcel): GST inside price A$4.00, referral 13% ≈ A$5.72, FBA A$9.22 → ≈ A$19 contribution before COGS, storage, ads and plan share; the published worked example lands at ≈ **A$10.42 profit before income tax after stock + shares of storage/ads/subscription** (Epic Tax, URL above). **Lesson for every mechanic below: on AU FBA, fees already consume ~34% of a A$44 ticket before COGS. Any upsell that adds a second FBA fulfilment fee or a % discount must be judged on net contribution, never on revenue lift.**

GST note: Amazon AU quotes fees ex-GST; GST treatment differs for resident vs non-resident sellers and by fee type (Epic Tax, URL above). The margin engine must model GST explicitly — US-centric incumbents do not.

## 2.1 Virtual bundles

**Who qualifies / rules (Amazon Seller Central Help, *Virtual product bundles* — https://sellercentral.amazon.com/help/hub/reference/external/G87HAE6PMKKM23Z7):**
- Seller must hold **Brand Representative or Authorized Reseller role for a Brand Registry brand**; every component ASIN must belong to that brand.
- Components: **active FBA inventory, New condition, same fulfilment type across the bundle** (no FBA+FBM mixing), each component **buyable on its own**, **2–5 ASINs** per bundle.
- Excluded: gift cards, electronically delivered products, Renewed/used, Handmade.
- Available in **Australia** (listed store) + US, UK, DE, FR, IT, ES, JP, MX, IN, BR.
- Bundle gets its **own ASIN/SKU**; components still pick/pack/ship **individually** — no repackaging, no new barcode, no inbound bundle stock.
- Price = sum of component prices **minus a discount % you set**. To appear in the **"Bundles with this item" widget**, the bundle must cost **at least 1% less** than the components separately (plus hold the winning offer / be buyable).
- Content rules (Product Bundling Policy): title must include the word **"Bundle"**, first bullet must state it is a bundle and name the items, main image must show **every** product in the bundle and nothing else.
- **No API, no feeds: creation/editing is Seller Central only.** Virtual bundles **may not be part of variation families**.
Corroboration/guide: Eleviam, *How to Create Virtual Bundles on Amazon* — https://eleviam.io/amazon-virtual-bundles/

**Margin maths [Estimate — worked example on §2.0 fees]:**
- Basket: two own-brand Home & Kitchen ASINs at A$29 + A$19 = A$48 separately. Bundle at −5% = A$45.60.
- Revenue effect: one checkout instead of (often) one item bought and the second deferred/forgotten — the realistic gain is **attach rate**, not ticket discounting. No trustworthy independent attach-rate % was found; vendor/agency claims of large conversion lifts are **[Vendor marketing]**-class and are **not** relied on here. **Not-found: an Amazon-published average conversion/basket uplift for virtual bundles.**
- Cost effect — the trap: **referral % is charged once on A$45.60 (≈A$5.93 at 13%), but FBA fulfilment is charged per component shipment** (two parcels, two fees — e.g. 2 × ~A$5–9 depending on tiers), because nothing is physically kitted. The 5% discount (A$2.40) + any price-band side-effects come straight out of contribution.
- Net rule for the planner: a virtual bundle only wins if `incremental attach contribution > discount given on baskets that would have bought both anyway`. Cannibalisation (discounting the already-convinced) is the default failure, not the exception. Model both segments separately; if attach data is unknown, launch at the **minimum 1–2% discount** that earns the widget, not 10–20%.

**Failure modes:**
- **Policy/content rejection or suppression:** missing "Bundle" in title, main image showing props/not-included items, first bullet not naming contents.
- **Eligibility collapse:** one component goes out of FBA stock / loses the winning offer → bundle unbuyable or invisible in the widget.
- **Confusing virtual with physical bundles:** self-packed physical kits are a *different* regime — from **11 Jan 2027** most single-ASIN physical bundles must be **manufacturer/brand-packaged or covered by a letter of authorisation per brand**, else violation notice → 30 days to fix/sell through → deactivation (exemptions: Virtual Bundles, gifting browse nodes, camera product types, multipacks of the same product). Sources: Engin8, *Amazon bundling policy: what changes January 11, 2027* — https://engin8.io/blog/amazon-bundling-policy/ ; Reinstate.io, *Amazon Bundling Policy Violations* — https://www.reinstate.io/marketplaces/amazon/suspensions/bundling-violations
- **Stacking surprise:** promotions/deals/coupons on *components* do **not** factor into the bundle price calculation (Seller Central Help, URL above) — and a bundle priced above its parts loses Featured Offer eligibility.
- **Reporting quirk:** sales attribute to the bundle ASIN; component-level demand signals blur — the planner must map bundle sales back to components for reordering.

## 2.2 Product variations (parent–child families)

**Rules.** Parent ASIN is non-buyable and unpriced; children are the buyable ASINs; one **variation theme** per family (two/hybrid in some categories), and the theme must be **valid for that category** (e.g. Clothing: Size/Colour/Package Count; Pet: Flavour/Scent/Quantity; Electronics: Colour/Configuration/Storage). Children must be **fundamentally the same product** differing only on the theme, same brand/product type, each fully described with its variant value in its title; max **2,000 child ASINs displayed**. Sources: eComEngine, *Creating Variations on Amazon: What Is and Isn't Allowed?* — https://www.ecomengine.com/blog/creating-variations-on-amazon ; WeSpark, *Amazon Parent-Child Variations: When to Merge or Split* — https://wespark.co/guides/amazon-variations-parent-child/

**2026 change that reprices the whole tactic:** Amazon announced **7 Jan 2026** that **reviews will no longer be pooled across children with "significant functional differences"**, rolling out by category **12 Feb – 31 May 2026** (30 days' notice per listing); separately, **74,000+ variation themes were deprecated/removed Sep–Nov 2025** (irrelevant/unused/zero-sales themes), splitting affected families. A family dropping e.g. 450 → 18 pooled reviews is modelled by Feedvisor at a **20–30% conversion decline** in affected cases **[Estimate — agency]**. Sources: Feedvisor, *Amazon ASIN & Parent-Child Variations: 2026 Guide* — https://feedvisor.com/university/asin/ ; WeSpark (URL above).

**Margin maths.** Variations do not change fees per unit (each child pays its own referral/FBA by its own price/size — watch price-band FBA cliffs across children). The economics are **traffic consolidation**: one detail page pools clicks/sales velocity/rank signal and (for minor differences only, post-2026) reviews, and the shopper who wanted a different size/colour converts instead of bouncing. Realistic planning assumption **[Estimate]**: consolidating genuinely-identical-except-size/colour SKUs is margin-positive via conversion; consolidating *different products* to borrow reviews was the old grey tactic and is now both an enforcement target and, post-review-split, largely ineffective. Also model the downside: one bad child (low rating, stock-out, suppression) drags the shared page, and a hero child subsidises weak siblings' traffic.

**Failure modes (variation abuse — listing removal / account-health flag):**
- Adding a fundamentally different / new product to an old family to inherit rank/reviews; cross-brand or cross-product-type families; bundles/multipacks posed as variations where Count is not an allowed theme; changing the parent page so it no longer describes the children; rebuilding a family Amazon just split can itself trigger an abuse flag (Feedvisor, URL above; WeSpark, URL above).
- Theme deprecation: a theme valid in 2024 may now be invalid — **validate against the current category flat-file before every family build** (this validator is a Cosmo Listing Composer feature, §1.11).

## 2.3 Coupons & promotions

**Coupon mechanics & fees (current, post-June-2025).** Seller-funded clippable discount (green badge in search + detail page), **5–50% of current price**, Professional plan + seller rating ≥3.5 stars, seller sets budget (min $100 in US guidance) and dates (1–90 days); Amazon takes the coupon offline at ~80% of budget consumed.
- **Fee: $5 flat per coupon created + 2.5% of coupon-attributed (redeemed-coupon) sales, variable fee capped at $2,000 per coupon** (cap for coupons created from 5 Nov 2025). This **replaced $0.60/redemption on 2 June 2025**. The $5 is owed even if the coupon flops. Fees are *separate from* the budget that funds the discounts themselves.
Sources: Amazon Seller Central Help, *Coupon fees* — https://sellercentral.amazon.com/help/hub/reference/external/GM2HYLSWFBZ267BB ; RepricerExpress, *Use Amazon Coupons: The Complete Guide* — https://www.repricerexpress.com/use-amazon-coupons/ ; Qubeq, *Amazon Coupon Fee Structure* — https://qubeq.com/amazon-new-coupon-fee-structure/
- **AU-specific coupon fee: not-found as a separately published AUD schedule.** The Seller Central coupon-fees help page above is the operative global page (amounts shown in $; "you may be taxed based on the tax rules of the respective country of the store"). **Do not assume AUD = USD; the planner must read the live fee from the AU Seller Central coupons dashboard before launch.** This is an explicit research gap, not an oversight.

**Other promotion types (US published fees — verify AU equivalents in Seller Central; treat as indicative):**
- **Percentage-off / BOGO / social-media promo codes:** free to create; since 2 Sep 2025 a %-off offer *without* a claim code requires a minimum purchase of **two units** (single-unit discounts need a claim code).
- **Lightning / Best Deals:** **$70/day + 1% of deal sales, capped $2,000** (non-peak); 2026 holiday events **$100 + 1.5%, capped $5,000**.
- **Prime Exclusive Discounts:** event fees apply on the same deal-fee pattern.
- **Brand Tailored Promotions (BTP):** Brand Registry; **10–50% off** to defined audiences (Brand Followers, Repeat Customers, Cart Abandoners, High-Spend, Recent Customers), min audience **1,000**, one redemption per eligible customer. No creation fee published in sources checked — **mark fee as not-found, verify in Seller Central.**
Sources: PPC Spider, *Amazon Promotions for Sellers: Coupons, Deals and Codes* — https://ppcspider.com/amazon-coupons-and-promotions/ ; SupplyKick, *Amazon Coupons 2026* — https://www.supplykick.com/blog/amazon-coupons-marketing-features ; Hyperzon, *Amazon Brand Followers: Drive Repeat Sales Without Ads* (BTP audiences) — https://hyperzon.io/insights/brand-building/amazon-brand-followers-repeat-purchases

**Margin maths [Estimate — worked example]:** A$40 product, 10% coupon, 200 redemptions: discount cost A$4 × 200 = A$800; coupon sales A$7,200 (200 × A$36); fee = $5-equivalent + 2.5% × A$7,200 = **A$185** (currency per live AU dashboard). **Total promo cost ≈ A$985 on A$8,000 of would-be gross = an effective 12.3% give-up, not 10%.** Break-even: the coupon must generate enough *incremental* units (badge click-through in search is the real product being bought) to cover discount-on-cannibalised-units + fees. At a 25% pre-promo contribution margin (A$10/unit), cannibalised redemptions alone need ~99 incremental units per 200 redemptions just to stand still. **Coupons are a paid traffic/conversion buy, not a free badge — price them like ads (compare against ACoS).**

**Failure modes:**
- **Stacking losses (the classic blow-up):** coupons **combine** with other concurrent promotions — Lightning Deals, %-off promotions, sale/business pricing, giveaways — unless deliberately sequenced/excluded. A 10% coupon + 15% deal + sale price can compound into a 30%+ effective discount plus *both* fee schedules, charged separately. Sources: Amazowl SOP wiki, *Creating a Coupon* (stacking warning; note its $0.60 fee text is pre-June-2025 and superseded) — https://wiki.amazowl.com/sop/seller-central/create-coupon ; Seller Central Help, *Coupon fees* ("Multiple promotion fees (like deals and coupons) are charged separately", URL above).
- Budget exhaustion mid-campaign (~80% shut-off) killing the badge during peak traffic; reference-price rules (coupon price must be ≥5% below "Was Price"); running a coupon on a low-margin ASIN where the 2.5% variable fee alone erases contribution.
- **Planner control:** Cosmo must run a *promotion-overlap check* (no two discount vehicles live on the same ASIN in the same window without an explicit stacked-margin sign-off) — this single guard prevents the most expensive known failure in this section.

## 2.4 Subscribe & Save (S&S)

**Eligibility & funding (Amazon, *Subscribe & Save* program page + Sell on Amazon blog, as checked Nov–Dec 2026):**
- Brand must be in **Brand Registry**, seller is **Brand Representative**; **FBA products auto-enrolled at 0% seller-funded discount**; merchant-fulfilled requires a Seller Support request + 3 consecutive months of delivery-performance criteria (free domestic shipping, delivery-estimate accuracy >93.5%, <5-day average promise, valid tracking >95%, ODR <1%, pre-fulfilment cancel <2.5%, late shipment <4%).
- Per-ASIN eligibility also depends on category, average selling price (no exaggerated increases, deals excluded), sales performance, **in-stock rate >90%**, and a buyable offer. Replenishable categories dominate (Grocery, Health/Baby, Beauty, Pet, Household, Office, etc.).
- **No extra program fee:** "no additional selling costs… participants pay standard selling fees and normal FBA costs."
- **Funding tiers — the whole decision:** seller funds **0% / 5% / 10%** on all subscriptions; **Amazon funds an additional 5% only when a delivery contains 5+ subscription items** (any mix of ASINs). Customer sees: 0% / 5% / 10% on 1–4-item deliveries; **5% / 10% / 15%** on 5+-item deliveries.
Sources: FBA Tactics, *Amazon Subscribe & Save for Sellers: Discount Tiers and Margin* — https://fbatactics.com/guides/subscribe-and-save-economics/ ; Macetric, *Amazon Subscribe & Save for Sellers: Rules and Discounts* — https://macetric.com/amazon-subscribe-and-save-explained/ ; AMZBase, *Amazon Subscribe & Save for Sellers* — https://amzbase.com/guides/amazon-subscribe-and-save/

**Margin maths [Estimate — worked example]:** A$30 replenishable, 13% referral, ~A$6 FBA → contribution before COGS/ads ≈ A$30 − A$3.90 − A$6.00 = A$20.10. At **5% seller funding**, each subscription order gives up A$1.50. The return is not basket size — it is **pre-committed repeat orders without re-acquisition cost**: a subscriber retained for 6 cycles at 60-day intervals yields 6 × (contribution − A$1.50) vs a one-off buyer who must be re-won with ads each time. Even at **10% funding (A$3.00/order)**, S&S beats re-acquisition whenever the ad cost to re-win the buyer exceeds A$3.00 — true in most AU categories where a single converted click via Sponsored Products commonly costs more than that **[Estimate — compare against the account's own ACoS/CPA in Brand Analytics/Ads data before relying on it]**. At **0% funding** the seller pays nothing but the customer gets **no discount on ≤4-item deliveries** — expect weak enrolment; 0% is a listing-presence play, 5% is the realistic default test, 10% only for high-COGS-headroom hero replenishables. **Not-found: Amazon does not publish an average S&S subscriber lifetime / churn rate** — Cosmo must measure retention on Ove's own ASINs; do not import vendor "loyalty lift" percentages.

**Failure modes:**
- Stock-outs: in-stock rate slipping ≤90% or an unbuyable offer pauses eligibility — S&S on a SKU with fragile supply converts a discount program into a churn program (subscribers cancel after a skipped/failed delivery).
- Funding a discount on a non-replenishable product (durables, one-off purchases) — discount cost with no repeat behaviour to buy.
- Price increases to "fund" the discount: Amazon explicitly screens average selling price for exaggerated increases.
- Coupon + S&S interaction: S&S-specific coupons exist and carry the same coupon fee schedule (§2.3) — stacking an S&S coupon on top of a 10% funded tier needs the overlap check.

## 2.5 Cross-sell via Brand Store, Posts, and A+ content

### ⚠ Posts are discontinued — update any inherited playbook
**Amazon Posts was discontinued in July 2025** (new Post creation switched off June 2025); Amazon directs brands to **Brand Stores and Amazon Live** instead. Any Cosmo plan, template or vendor guide still prescribing a Posts cadence (much pre-2025 content, e.g. Acadia's otherwise useful guide — https://acadia.io/why-amazon-posts-is-a-huge-overlooked-opportunity-for-brands/ ) is stale on this point. Source: Hyperzon, *Amazon Brand Followers* — https://hyperzon.io/insights/brand-building/amazon-brand-followers-repeat-purchases
**What survives from the Posts era:** the *follower asset* (Brand Follow button now lives on Stores / Live), the tagging/cross-promotion discipline (now expressed as Store sub-pages, A+ comparison charts and BTP audiences), and Manage Your Customer Engagement (MYCE) emails to followers.

### Brand Store
Free with Brand Registry; multi-page storefront, shoppable images/video, curated collection pages (the natural home for bundle/collection merchandising), Follow button, and a destination for Sponsored Brands traffic.
**Effect — Amazon-reported via agency, treat as [Vendor marketing — Amazon]:** shoppers who visit a Store "purchase 53.9% more frequently, add to cart 52.1% more often, buy at a 42.4% higher average selling price, and spend 71.3% more per order" than shoppers who never visit, and are 62.7% more likely to be new-to-brand; optimised Stores see ~35% higher repeat purchase rates. Source: The Compound, *Amazon A+ Content and Brand Store Strategy* — https://agency.thecompound.si/blog/amazon-a-plus-content-brand-store-dtc-cpg-brands
**Realistic reading:** these are **correlation figures for self-selected, high-intent visitors**, not a causal lift you get by building a Store. The defensible claim is narrower: a Store is the only free Amazon surface where *Cosmo controls the cross-sell assortment* (collections, bundle pages, replenishment pages) with no per-sale fee. Build it, merchandise it, measure with Store Insights — do not forecast +71.3% basket size.

### A+ Content (Basic & Premium)
- **Basic A+:** free, every Brand Registry seller; up to 5 modules/ASIN (image/text, comparison charts, Brand Story carousel). **Premium A+:** free once unlocked (published Brand Story + track record of approved A+ — commonly cited bar: ≥5 approved A+ submissions in past 12 months; verify current unlock state in Seller Central); full-width modules, video, carousels, hotspots, Q&A.
- **Effect:** Amazon claims Basic "can increase sales by **up to 8%**" and well-implemented Premium "**up to 20%**" — from **Amazon's own 2022 studies, upper bounds, method/sample unpublished [Vendor marketing — Amazon]**. Agency split-test experience (Manage Your Experiments) converges on **3–10% conversion lift for well-built Basic A+ replacing a plain description**, top of range on considered purchases >~$40. Premium A+ video: Amazon claims up to 9.7% sales lift / video viewers 3.6× more likely to convert **[Vendor marketing — Amazon]**.
Sources: Rich Media Studio, *Does A+ Content Increase Sales? What the 8% and 20% Mean* — https://rich-media-studio.com/en/guides/does-a-plus-content-increase-sales/ ; Altus Commerce, *Amazon A+ Content* — https://www.altuscommerce.com/amazon-listing-optimization/amazon-a-plus-content/
- **Cross-sell mechanism inside A+:** the **comparison chart module** is a genuine upsell surface — it places sibling ASINs (premium tier, larger size, bundle) in a table on the detail page with direct buy links. This is the closest free equivalent to the retired Posts tagging, and it lives *below* the buy box where comparison shoppers actually scroll.
- **What A+ does not do:** body text is **not indexed** for Amazon search (no direct SEO effect; any rank gain is indirect via conversion), and it does not drive traffic — sessions × conversion is the model; A+ only moves the second term.

**Margin maths.** A+ and Store are the only mechanics in Part 2 with **zero per-sale cost** (no fee, no funded discount): a 3% conversion lift on existing traffic is pure contribution at the ASIN's existing margin, minus one-off creative cost. That asymmetry — free, permanent, compounding with traffic — is why A+ ranks in the top three despite modest % lifts. Failure modes are creative/process, not financial: rejection for prohibited content (pricing/promo language, shipping claims, competitor names, review references, external links/contact details), building A+ for low-traffic ASINs first (fix traffic/hero ASINs first), and treating the comparison chart as a catalogue dump instead of a deliberate good/better/best ladder.

## 2.6 Mechanic comparison & planner priority

| Mechanic | Who can use it | Direct cost | Realistic primary gain | Biggest risk | Planner priority |
|---|---|---|---|---|---|
| A+ Content + comparison chart | Brand Registry | Creative time only | +3–10% conversion **[Estimate — agency tests]**; free cross-sell surface | Rejection; low-traffic-first waste | **1 — do first, everywhere on hero ASINs** |
| Subscribe & Save (5% tier) | Brand Registry + FBA + replenishable | 5% funded discount (Amazon adds 5% at 5+ items) | Repeat orders without re-acquisition | Stock-outs kill eligibility + churn | **1 — for every genuinely replenishable SKU** |
| Virtual bundles (1–5% discount) | Brand Rep/Reseller + FBA, own brand | Discount + per-component FBA fees | Attach rate / new discovery ASIN | Cannibalised discount; policy/content errors | **2 — test at minimum viable discount** |
| Variations (valid consolidation) | Any seller, theme-valid | None per se | Pooled traffic/reviews (minor diffs only, post-2026) | Variation-abuse flag; 2026 review split | **2 — consolidate correctly; never force-merge** |
| Brand Store collections | Brand Registry | Creative time only | Controlled cross-sell; follower asset | Mistaking Amazon's correlation stats for forecast lift | **2 — build once, merchandise per campaign** |
| Brand Tailored Promotions | Brand Registry, audience ≥1,000 | 10–50% discount to segment | Targeted cross-sell / reactivation | Discounting buyers who'd pay full price | **3 — segment tests with holdouts** |
| Coupons | Professional, ≥3.5★ | Discount + **$5 + 2.5% of attributed sales** | Search-badge click-through / conversion | **Stacking with deals/promos**; fee on cannibalised sales | **3 — paid tool; overlap-check mandatory** |
| Lightning / Best Deals, Prime Discounts | Invited/eligible ASINs | $70/day + 1% (non-peak, US-published) + discount | Event traffic spike | Stacking; fee + discount on thin AU margins | **4 — events only, margin-gated** |
| ~~Amazon Posts~~ | — | — | **Discontinued July 2025** | Building a plan on a dead surface | **Remove from all plans** |

## 2.7 Build vs integrate — recommendation list (Part 2 conclusion, for the Upsell Planner)

1. **Rules engine, not vibes:** encode eligibility as data — Brand Registry role, FBA/New/same-fulfilment (bundles); theme-validity per category + 2026 review-sharing split (variations); in-stock >90% + replenishable flag (S&S); rating ≥3.5 + budget (coupons). Every planner suggestion must pass its mechanic's rule set before a human sees it.
2. **Margin forecast per mechanic, AU-native:** referral by category/price band + FBA by size/price band (incl. the June-2026 band cliffs) + GST + mechanic costs (bundle: second FBA fee + discount; coupon: discount + $5 + 2.5%; S&S: funded % over an assumed retention curve the seller sets; deals: day fee + %). No forecast, no launch recommendation.
3. **Promotion-overlap guard (hard block):** flag/block any ASIN with two live discount vehicles whose stacked effective discount breaches a seller-set floor margin. This is the highest-value single safety feature in the planner.
4. **Execution honesty:** Virtual Bundles = Seller Central manual (no API) → planner outputs a step checklist + validated assets (title/bullets/main-image brief). A+ = API-able via SP-API A+ Content API. Coupons/promotions/S&S funding = Seller Central workflows → planner outputs exact settings + budget + fee estimate, human submits.
5. **Measurement built in:** per-mechanic before/after on sessions, conversion (Unit Session %), attach rate, repeat-purchase (Brand Analytics), net contribution — with Amazon's marketing ceilings (8% / 20% / 71.3%) explicitly *excluded* from forecasts and used, if at all, as labelled upper bounds.

---

## Sources list

**Vendors / Amazon (primary):**
- Keepa — API pricing: https://keepa.com/api/pricing
- Jungle Scout Help Center — Membership Plans: https://support.junglescout.com/hc/en-us/articles/26264588139799-Information-about-our-Membership-Plans
- Helium 10 — Plans & Pricing: https://www.helium10.com/huemor-pricing/?h10_intlink=brands-42080--new-video-hero
- SourceMogul — Pricing: https://www.sourcemogul.com/pricing/?_ga=2.239181827.1029797766.1671669374-1192809145.1671669374
- Amazon Seller Central Help — Virtual product bundles: https://sellercentral.amazon.com/help/hub/reference/external/G87HAE6PMKKM23Z7
- Amazon Seller Central Help — Coupon fees: https://sellercentral.amazon.com/help/hub/reference/external/GM2HYLSWFBZ267BB

**Independent trackers / reviews (pricing & features, checked Nov–Dec 2026):**
- ThirdPartyReport — Keepa: https://thirdpartyreport.com/tools/keepa/ · Helium 10: https://thirdpartyreport.com/tools/helium-10/ · Tactical Arbitrage: https://thirdpartyreport.com/tools/tactical-arbitrage/
- EcomInsights — Keepa Pricing: https://ecominsights.io/keepa-pricing/
- Seller Tools Index — Jungle Scout pricing: https://sellertoolsindex.com/pricing/jungle-scout/
- AMZToolset — Jungle Scout API: https://amztoolset.com/jungle-scout-api/ · Sales Estimator: https://amztoolset.com/jungle-scout-sales-estimator/
- Hokai — Helium 10 Review: https://hokai.io/hub/tools/helium-10
- SellerSonar — SellerAmp Pricing: https://sellersonar.com/blog/compare/selleramp-pricing/ · RevSeller vs AZInsight: https://sellersonar.com/blog/compare/revseller-vs-azinsight/
- Gappsy — SellerAmp SAS: https://www.gappsy.com/tools/selleramp-sas/
- SnapFBA — SellerAmp: https://snapfba.com/software/selleramp/
- RevenueGeeks — Tactical Arbitrage Pricing: https://revenuegeeks.com/software/tactical-arbitrage/pricing · SourceMogul: https://revenuegeeks.com/software/sourcemogul
- SellerSift — AZInsight: https://sellersift.vercel.app/tools/azinsight/
- AMZFinder — RevSeller Review: https://www.amzfinder.com/blog/revseller-review/ · AZInsight Alternatives: https://www.amzfinder.com/blog/azinsight-alternatives/
- Flipshed — SourceMogul: https://flipshed.com/us/tools/sourcing/sourcemogul

**Data / API background:**
- Databaaba — How Keepa and Helium 10 Get Data: https://www.databaaba.com/blog/how-keepa-helium-10-get-data/ · SP-API Fees: https://www.databaaba.com/blog/sp-api-fees/
- DeepWiki — Keepa API Historical Data: https://deepwiki.com/akaszynski/keepa/4.2-historical-time-series-data
- MarketplaceAdPros — SP-API Explained: https://marketplaceadpros.com/guides/amazon-selling-partner-api-sp-api-explained/
- Mahavio — SP-API Explained: https://mahavio.com/docs/amazon-sp-api-explained
- Ecommerce Times — Jungle Scout in 2026: https://ecommerce-times.com/jungle-scout-in-2026-can-the-pioneer-hold-its-ground/

**AU fees:**
- Ecommerce Circle — Amazon Seller Fees Australia: https://www.ecommercecircle.com.au/amazon-seller-fees-australia/
- Ceilr — Amazon Australia Seller Fees 2026: https://ceilr.com/amazon-australia-seller-fees
- Epic Tax — Amazon FBA Australia Fees and GST: https://www.epictax.com.au/resources/articles/amazon-fba-australia-fees

**Upsell mechanics:**
- Eleviam — Virtual Bundles: https://eleviam.io/amazon-virtual-bundles/
- Engin8 — Bundling policy Jan 2027: https://engin8.io/blog/amazon-bundling-policy/
- Reinstate.io — Bundling Policy Violations: https://www.reinstate.io/marketplaces/amazon/suspensions/bundling-violations
- eComEngine — Creating Variations: https://www.ecomengine.com/blog/creating-variations-on-amazon
- Feedvisor — ASIN & Parent-Child Variations 2026: https://feedvisor.com/university/asin/
- WeSpark — Parent-Child Variations: https://wespark.co/guides/amazon-variations-parent-child/
- RepricerExpress — Amazon Coupons Guide: https://www.repricerexpress.com/use-amazon-coupons/
- Qubeq — Coupon Fee Structure: https://qubeq.com/amazon-new-coupon-fee-structure/
- PPC Spider — Amazon Promotions: https://ppcspider.com/amazon-coupons-and-promotions/
- SupplyKick — Amazon Coupons 2026: https://www.supplykick.com/blog/amazon-coupons-marketing-features
- FBA Tactics — Subscribe & Save: https://fbatactics.com/guides/subscribe-and-save-economics/
- Macetric — Subscribe & Save: https://macetric.com/amazon-subscribe-and-save-explained/
- AMZBase — Subscribe & Save: https://amzbase.com/guides/amazon-subscribe-and-save/
- Rich Media Studio — Does A+ Content Increase Sales?: https://rich-media-studio.com/en/guides/does-a-plus-content-increase-sales/
- Altus Commerce — A+ Content: https://www.altuscommerce.com/amazon-listing-optimization/amazon-a-plus-content/
- The Compound — A+ and Brand Store Strategy: https://agency.thecompound.si/blog/amazon-a-plus-content-brand-store-dtc-cpg-brands
- Hyperzon — Amazon Brand Followers (incl. Posts discontinuation, BTP): https://hyperzon.io/insights/brand-building/amazon-brand-followers-repeat-purchases
- Acadia — Amazon Posts (pre-discontinuation, historical): https://acadia.io/why-amazon-posts-is-a-huge-overlooked-opportunity-for-brands/

**Explicit not-founds (researched, not published / not verified):** AU-specific AUD coupon fee schedule (only the global Seller Central $ page found); Helium 10 bulk/general API pricing (MCP only); public APIs for SellerAmp, Tactical Arbitrage, AZInsight, RevSeller, Source Mogul; Amazon-published average uplift for virtual bundles; Amazon-published S&S subscriber lifetime/churn; Jungle Scout API licence terms for third-party redistribution (requires enterprise confirmation); BTP creation fee.
