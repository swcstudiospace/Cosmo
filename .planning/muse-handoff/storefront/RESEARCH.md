# RESEARCH.md — Cosmo Storefront Toolset, W1 Deep Research

Compiled 2026-12-29 from three parallel research seats; full sourced sections inlined below and also kept as `research/sourcing-arbitrage.md`, `research/amazon-rules.md`, `research/tooling-upsell.md`. Every material figure in the sections carries a citation (source name + URL). Figures that could not be sourced are marked UNSOURCED in the sections — they are inputs the margin engine must take from the user or live quotes, never baked-in constants.

## Executive summary

1. **The model is lawful but thin.** Neither Amazon policy nor Australian law bans genuine-goods arbitrage/parallel importing. The economics are the constraint: after referral (8–15% AU), FBA, freight, prep and returns, a 2.14× US→AU headline price gap compressed to **+7.6% net** in the worked example, and a low-ticket item (USD 12 → A$39.95) **lost A$2.83/unit**. The toolset's core value is therefore the margin engine's honesty — killing bad candidates early — not listing volume.
2. **Break-even shape:** fixed per-unit costs (FBA + prep + minimum freight) punish low-ticket items; inside FBA maths the consumer-side rule (US sourcing wins above ~A$60 with a >25% gap) reproduces. Candidate scoring must weight absolute margin per unit and per kg, not percentage gap.
3. **Paperwork is the existential risk, not price.** Amazon may demand authenticity records at any time; retail receipts are routinely rejected — manufacturer/authorised-distributor invoices are the accepted proof (gating: ≤180 days, ≥10 units, exact name match; authenticity appeals: ≤365 days, quantities covering sales). The toolset must track, per ASIN, whether invoice-grade provenance exists, and treat receipt-only stock as high-risk.
4. **A branded "Storefront" (Amazon Store) is not available to a reseller of others' brands** — it needs a Professional plan + Brand Registry enrolment for the seller's *own* brand (AU: active registered trademark) + an Amazon Ads account. Operationally this programme builds for Seller Central selling on amazon.com.au; a Store page becomes possible only if/when Ove registers his own brand. Listing ≠ Store.
5. **SP-API is the only sanctioned automation path** (Professional plan, identity verification, developer profile; standard roles ~1–2 weeks' review). It does not bypass gating, IP or restricted-product rules. Minimum roles: Product Listing, Pricing, Amazon Fulfillment, Inventory and Order Tracking, Finance and Accounting.
6. **Build vs integrate:** integrate Keepa's API (the only programmatic price/sales history feed; AU included) and optionally Jungle Scout's API for demand estimates; build natively on the free SP-API — margin engine, UPC→ASIN matcher, restriction checker, variation tools, listing/A+ composer, own-account analytics — plus the two greenfield pieces no incumbent offers: the **tag taxonomy** and the **upsell planner**. AU support kills most arbitrage tools (SellerAmp, AZInsight, RevSeller have no amazon.com.au support; Tactical Arbitrage via Seller 365 is the only AU-capable sourcing scanner).
7. **Upsell ranking (realistic margin case):** (1) Subscribe & Save at 5% seller funding on genuinely replenishable FBA SKUs; (2) A+ Content + comparison-chart cross-sell (free; realistic 3–10% conversion lift, vendor claims labelled as marketing); (3) virtual bundles at 1–5% discount (own brand + FBA; planner must model per-component FBA fees and cannibalisation). Coupons were repriced June 2025 ($5 + 2.5% of attributed sales) and rank below these; the planner needs a hard promotion-overlap guard (discount stacking is the costliest failure mode). Amazon Posts was discontinued July 2025 — any playbook using it is stale.
8. **Freight must be quoted live.** Same-lane LCL quotes ranged USD 50–370/CBM across sources; air runs 12–50× sea per kg. The margin engine takes live quotes or user-entered rates — never a baked-in rate table beyond sourced planning bands.
9. **GST trap:** low-value imported goods shipped from overseas get Amazon-collected GST that doesn't count toward the seller; once stock sits in FBA AU the sale is the seller's — registration at A$75,000 turnover and remittance apply. ChAFTA 0% duty needs a Certificate of Origin in hand at import (5% + GST-on-duty otherwise).

## Hard compliance lines (drawn plainly)

- Legitimate arbitrage only: genuine goods, taken into the seller's own possession, retailer paperwork stripped, shipped as the seller's own. Dropshipping from a retailer to the customer is expressly prohibited by Amazon.
- No counterfeit, no IP evasion: no listing on ASINs whose provenance can't be documented; no brand-gated ASIN without ungating approval; AU mandatory standards (electrical RCM/EESS, button batteries, toys, children's nightwear, cosmetics/AICIS, food/FSANZ, TGA claims) checked per product before any listing.
- The toolset never helps fabricate invoices, misrepresent provenance, or evade gating — it flags receipt-only provenance as risk instead.
- No live selling in this programme: W6 dry-runs on paper data; live posting waits on Ove's seller credentials (W4 Decision card).

## Open ambiguities carried into design (verify in-account during W2/W4)

- Amazon's full invoice-requirements page is login-gated; the 180/365-day and 10/100-unit figures rest on secondary sources — encode as per-gate configurables, verify in Ove's Seller Central.
- AU Brand Registry: AU page says "active registered trademark", global pages say pending-or-registered — unresolved for AU pending applications.
- No public gated-brands list exists; gating is per-account/per-ASIN and dynamic — the restriction checker must query, not cache a list.
- US-reported 2026 reseller changes (Brand Registry reseller role, end of commingling/barcodes, bundle rules): AU status unverified.
- UNSOURCED inputs the engine must accept from the user: AU broker fees, port/local delivery charges, US→AU bulk sea rates, Amazon AU removal/disposal rates.
- Jungle Scout API licence for third-party/tool use unverified — enterprise confirmation needed before any integration ships.

---

---

# Cosmo Storefront Toolset — W1 Research Seat A
## Sourcing (Alibaba / 1688) and Amazon US→AU Arbitrage Economics

**Commissioned:** 2026-12-29 (Ove) · **Researched:** 2026-12-29, Australia/Sydney
**Method:** live web research only. Every material figure carries a source name + URL in-line. Where sources disagree, the range is given and the disagreement is flagged. Scenario inputs in the worked examples (a chosen buy price, a chosen sale price, a chosen quantity) are labelled **ASSUMPTION** — they are not market claims. Any figure that could not be sourced is marked **UNSOURCED** rather than estimated silently.
**Not advice:** freight, Amazon fees and tax rules change; confirm live quotes / Seller Central / an accountant before committing stock.

> **Currency convention:** USD figures are USD unless marked AUD/A$. Conversion in worked examples uses **1 USD = 1.5384 AUD** (mid-market, 29 Dec 2026 — Finnhub / Goldexpay, see Sources [F1][F2]).

---

# STREAM 1 — Alibaba / 1688 Sourcing Economics

## 1.1 MOQs — typical ranges by product class

MOQ is set per SKU (often per colour/size), not per order, and the listed MOQ is "often the starting point, not the final number" (HiSourcing [M2]).

| Product class | 1688 / ready stock | Alibaba stock / catalogue | Open-mould OEM (logo + box) | Custom mould / material |
|---|---|---|---|---|
| Stainless drinkware & kitchen | 20–100 pcs | 300–500 pcs | 200–500 pcs | 2,000–3,000+ pcs |
| Apparel & cut-and-sew | 10–50 pcs (1688: 1–50/style/colour) | 100–300 pcs/colour | 100–300 pcs | 500–1,500 pcs |
| Injection-moulded plastics / silicone | 50–200 pcs | 500–1,000 pcs | 500–1,000 pcs | 2,000–5,000+ pcs (+ USD 2,000–15,000 mould) |
| Consumer electronics & accessories | 20–100 pcs | 50–200 pcs | 300–500 pcs | 1,000–3,000+ pcs |
| Bags & luggage | — | 200–500 pcs | — | 500–1,000 pcs |
| Packaging (boxes, pouches, labels) | 50–100 blank | 1,000–5,000 pcs | 100–300 pcs (belly band/sticker) | 3,000–10,000 pcs |

Sources: Kin Sourcing category table [M1]; HiSourcing category table [M2]; OneCart (Alibaba generally 100–1,000 units; 1688 50–200) [M4]; WorldFirst (Alibaba usually 50–500, 1688 usually 50–200, wholesalers 10–50 vs manufacturers 500–1,000+) [M3].

**Platform-level summary (sources disagree on the centre, agree on the shape):**
- **Alibaba.com:** typically **100–1,000 units** [M4], or "usually 50–500" [M3]. Ready-to-Ship listings can be 1–50 [M4].
- **1688.com:** typically **2–50 pieces** on many listings [M2], 50–200 in other guides [M3][M4], with many listings advertising 1-piece minimums useful only for samples [M5]. *Range stated because sources disagree.*
- **Price gap 1688 vs Alibaba:** the same item is often **20–40% cheaper on 1688** (one agent's example: USD 8 on Alibaba vs USD 3–5 on 1688) [M6]; another guide puts 1688 **30–50% below Taobao** and Alibaba at a 30–100% markup over domestic price [M5][M6]. These are agent/guide claims, not audited data — treat as directional.
- **Trading companies:** MOQs typically **50–70% lower** than factory-direct, unit prices **10–20% higher** [M2].
- **Samples:** typically 1–5 pieces at a higher per-unit price (USD 15–50 depending on product) [M2].
- **1688 frictions (structural, not incidental):** Chinese-language only, RMB payment, most sellers ship only within China, so an overseas buyer needs a buying agent / consolidator; production lead time commonly adds **5–15 days** on top of shipping for made-to-order bulk [M5]. Sourcing-agent commission via trade-show/agent routes: **3–8%** [M3].

**MOQ traps (see also §1.7):** MOQ quoted per colour/size multiplies the real commitment; a low headline MOQ often applies only to the unbranded stock version; custom packaging has its own, much larger MOQ (1,000–5,000+) [M1][M4].

## 1.2 Trade Assurance — what it actually protects

- **Cost to buyer: USD 0 for the protection itself.** "The program has no separate charge. You pay the processing fee of your payment method" (Importivity, summarising Alibaba's payment fee table) [T1]. Corroborated: "It costs the buyer USD 0.00 and applies automatically to orders paid through Alibaba.com" [T2]; "free for buyers… Suppliers carry the cost on their side" [T3].
- **Payment-method fees (the real cost):** card / Apple Pay / Google Pay / PayPal **2.99%**, capped at USD 12,000 per transaction; USD online banking 2.99% capped at USD 30; T/T wire — no Alibaba fee listed, buyer's bank charges ~**USD 40** (sometimes ~USD 25) [T1][T2][T3]. One review rounds card to ~2.95% [T4] — *minor source disagreement, use 2.99% (Alibaba's table via [T1]).*
- **Hidden cost:** some suppliers quote **2–5% higher** for Trade Assurance orders (price loading for held funds / dispute risk) — a single-source review claim [T4], mark as indicative only.
- **What it covers** (per Trade Assurance Services Rules, version effective 26 Dec 2025, via [T1]):
  1. Late or non-shipment vs the ship date written in the order;
  2. Quality below the quality requirements **agreed in the order**;
  3. Missing title documents / certificates the deal calls for.
  Quality/paperwork breaches count only where they cause "a major loss in the value of the goods, or defeat the main commercial purpose of the deal" [T1].
- **How the money works:** escrow-like — Alibaba holds payment and releases it to the supplier after the buyer confirms receipt; if the dispute team rules breach, Alibaba HK or an affiliate *can advance* the refund, capped at the order's Trade Assurance amount plus frozen funds (i.e. what you paid into that order, plus inspection fee if an inspection was done) [T1][T3].
- **Claim window:** **30 days from delivery** (60 days for Enterprise / Enterprise Pro buyers) [T1][T2][T3].
- **On-time guarantee (narrow):** delay compensation of **5% up to USD 100** on eligible Alibaba.com Logistics orders [T1]; another guide states **10% capped at USD 100, paid as a coupon** [T2] — *sources disagree on % and form; either way the cap is USD 100 and it does not apply to your own forwarder.*
- **What it does NOT protect — the critical limits:**
  - Anything **not written into the order document**. "It protects the contract you wrote, not the result you hoped for" [T2]; "protection tracks the order document and the payment rail, nothing else" [T3].
  - **Off-platform payment = zero protection.** Paying a bank account a supplier sends in chat is the single most common way protection is lost [T3][V1].
  - It is **not insurance and not an inspection service** [T2][T3]; it does not refund consequential losses (your freight already paid, missed season, ad spend) [T4].
  - Claims are capped at the transaction amount [T1].

**Practice rule for the margin engine:** draft the TA order like a contract — attach spec sheet (materials, dimensions + tolerances, weight, test standards, packaging, labelling) *to the order*, and add a pre-shipment inspection clause before funds release [T4].

## 1.3 Supplier verification practice

Badges are a starting point only:

| Badge | Actually means | Does NOT mean |
|---|---|---|
| Gold Supplier | Paid Alibaba membership; company passed basic authentication/verification | It is a factory, or products meet your spec |
| Verified Supplier | Higher tier; profile, production capability, products and process controls **assessed on-site by an independent firm** (SGS, TÜV Rheinland, Intertek named) | Every order will be right — assessment is a snapshot |
| Trade Assurance Supplier | Gold Supplier that accepts payment through Alibaba.com | Quality is guaranteed |

Source: China Sourcing Wiki [V1]; Scrutinex summary of Alibaba's buyer guide [V3].

**Verification checklist (consensus across [V1][V2][V3]):**
1. Get the **business licence**: Chinese registered name + **18-character Unified Social Credit Code**; cross-check name/status/business scope on China's National Enterprise Credit Information Publicity System (gsxt.gov.cn) [V1][V2].
2. **Name match:** licence name = Alibaba store legal name = proforma invoice name = **bank beneficiary**. "If the bank account beneficiary differs from the legal entity on the licence, treat the payment as high risk" [V2].
3. **Factory or trader?** Read the licence business scope (manufacturing wording vs sales/wholesale/import-export only); read the Verified assessment report itself — company name, address, headcount, production lines, assessment date [V1][V3].
4. Live video call / factory tour + samples before bulk [V1][V2].
5. Transaction history heuristics: 100+ transactions and 95%+ on-time delivery "generally reliable" (single-guide heuristic) [V2b].
6. For 1688: check transaction history (历史成交) for 100+ piece orders and repeat-customer rate (回头率) — above 30% "generally healthy", under 10% a warning [M5].
7. Third-party supplier verification: QIMA-type service from **USD 200–400** [V2b].
8. Pay **only** inside Alibaba.com under Trade Assurance; pressure to pay off-platform / to a person / to an unrelated HK company is "the classic scam pattern" [V1].

## 1.4 Freight China → Australia — options, costs, transit

**Sources disagree materially** (forwarder marketing pages, weekly-moving ocean rates, differing inclusions — some quote port-to-port freight only, others door-to-door with destination charges). Ranges below preserve that spread; do not build the engine on a single point.

| Mode | Cost range | Transit | Sources |
|---|---|---|---|
| Express courier (DHL/FedEx/UPS) | USD 5.50–8.80/kg at 21 kg+; USD 11–14/kg at 0–20 kg; a 1 kg Shenzhen→Sydney parcel USD 35–50 (DHL) / USD 25–35 (SF) | 2–5 days door-to-door (3–6 in some tables) | [FRT5][FRT6][FRT7] |
| Air freight (airport-to-airport / general) | USD 3.00–8.50/kg by weight break: 100 kg+ USD 6.50–8.50; 300 kg+ USD 5.00–7.00; 500 kg+ USD 4.20–6.00; 1,000 kg+ USD 3.80–5.50. Another forwarder: AUD 8–15/kg China→SYD/MEL | 2–5 days door-to-door; 4–7 days air generally | [FRT1][FRT2][FRT4] |
| DDP air (all-in door-to-door, duty/GST inside) | USD 5.20–10.00/kg | 6–9 days door-to-door | [FRT1][FRT5] |
| Sea LCL | USD 50–110/CBM [FRT1]; USD 80/CBM from [FRT2]; USD 95–150/CBM [FRT3]; USD 130–370/CBM in one outlier table [FRT5b] — **use USD 50–150/CBM freight-only as the planning band and expect destination/destuffing charges on top** (1 CBM minimum, destuffing extra [FRT3]) | 12–22 days port-to-port; 20–35 days in broader tables; 28–45 days door-to-door [FRT6b] | [FRT1][FRT2][FRT3] |
| Sea FCL 20GP | USD 800–1,800 [FRT2b]; average USD 1,469 Shanghai→Sydney [FRT1]; from USD 1,280 [FRT2]; USD 900–1,600 [FRT3] | 10–18 days port-to-port direct | [FRT1][FRT2][FRT3] |
| Sea FCL 40GP/40HQ | USD 1,200–2,500 [FRT2b]; from USD 1,700 [FRT2] | as above | |
| DDP sea | USD 80–200/CBM [FRT2b]; USD 155/CBM [FRT2]; USD 170–260/CBM incl. duty + 10% GST [FRT3] | 22–32 days door-to-door | |

**Key mechanics:**
- Air is billed on **chargeable weight** = greater of actual and volumetric weight (L×W×H cm ÷ 6,000 for air freight [FRT2]; couriers use ÷ 5,000 [FRT7]). 1 CBM = 167 kg air conversion [FRT3].
- Sea LCL per-kg equivalent at typical density (300–500 kg/CBM) is roughly **AUD 0.30–0.65/kg**, vs AUD 8–15/kg air — air costs **12–50×** sea per kg [FRT4]. FCL at full load: AUD 0.09–0.20/kg [FRT4].
- FCL becomes cheaper per CBM than LCL above roughly **15 CBM** [FRT2].
- Peak-season surcharges run roughly **September–January**; ocean rates reset weekly [FRT2].
- **DDP warning (compliance):** DDP quotes that bundle "GST & customs included" at suspiciously low per-CBM rates are a known undervaluation risk pattern in the industry generally; if the forwarder is importer of record and under-declares, the goods owner carries seizure / back-duty exposure. This specific risk quantification is **UNSOURCED** in the pages retrieved — flag for the engine as a *qualitative* red-flag rule, not a number: prefer DAP/FOB with your own broker and your own ABN on the import declaration.

## 1.5 Landed-cost build-up to Australia

**The Australian formulas (ABF-based, corroborated across [L1][L2][L3]):**

```
Customs Value (CV)   = FOB goods price, converted to AUD at the ABF export-date rate
                       (international freight & insurance are NOT in CV)
Customs Duty         = CV × duty rate
VoTI                 = CV + Duty + International Freight + Insurance
Import GST           = 10% × VoTI
Border charges       = Duty + GST + Import Processing Charge + Biosecurity charge
Landed cost          = CV + Freight + Insurance + Duty + GST + border charges
                       + broker fee + port/terminal charges + local delivery
```

- **Duty — ChAFTA changes everything:** for Chinese *originating* goods with proof of origin, the rate is **Free (0%)** — Schedule 12: "except for the subheadings outlined in the table below, all rates are Free" (exceptions are essentially alcohol, tobacco, fuel). Without origin proof, the general rate applies — **commonly 5%** [L4][L5]. Proof = ChAFTA Certificate of Origin from China Customs/CCPIT (or Declaration of Origin under an advance ruling), held at import time; the saving is "claimed, not given" [L4].
- **Import Processing Charge (electronic N10):** **A$50** for goods A$1,001–9,999; **A$152** for A$10,000+ [L2][L3].
- **Biosecurity charge:** **A$48 (air) / A$71 (sea)** on full import declarations [L2][L3].
- **A$1,000 threshold:** consignments with customs value ≤ A$1,000 generally clear with **no duty and no GST at the border** (SAC declaration; tobacco/alcohol excluded) [L3][L5]. Above A$1,000 a full import declaration (N10) is required [L5].
- **GST is usually not a final cost for a GST-registered importer:** import GST is creditable on the BAS, "so the real cost is mostly the duty, the fees and the shipping" [L3]. The margin engine must therefore carry **two landed costs: cash landed (incl. GST) and economic landed (ex creditable GST)** — mixing them is the most common spreadsheet error in this space.
- **Insurance:** general cargo **0.30–0.50%** of insured value (insured at 110% of CIF by convention); LCL 0.40–0.80%; air 0.20–0.40%; electronics 0.50–1.00%; minimum premiums USD 50–100 make small shipments effectively dearer [INS1][INS2].
- **Broker fee and local port/delivery charges:** real landed-cost components [L1][L3] but **no reliable published AU rate was sourced in this pass — UNSOURCED.** The engine must take these as user inputs, never defaults invented here.

### Worked Example 1 — Alibaba, stainless drinkware, LCL sea (Stream 1)

Scenario inputs labelled ASSUMPTION; every rate sourced as cited.

| Line | Calculation | AUD |
|---|---|---|
| Goods (ASSUMPTION: 500 units × USD 4.00 FOB) | USD 2,000 × 1.5384 [F1] | 3,076.80 |
| Trade Assurance payment fee (card, 2.99% [T1]) | USD 59.80 × 1.5384 | 92.00 |
| Sea freight LCL (ASSUMPTION: 2 CBM × USD 80/CBM — mid-band [FRT1][FRT2]) | USD 160 × 1.5384 | 246.14 |
| Insurance (0.40% × 110% of (goods+freight) — LCL band [INS1]) | USD 9.50 × 1.5384 | 14.62 |
| Customs duty (ChAFTA 0% with CoO [L4]) | 0% × CV | 0.00 |
| VoTI | 3,076.80 + 0 + 246.14 + 14.62 | 3,337.56 |
| Import GST (10% × VoTI [L1]) | | 333.76 |
| Border charges (IPC A$50 + biosecurity sea A$71 [L2]) | | 121.00 |
| Pre-shipment inspection (QIMA, USD 309/man-day [Q2]) | USD 309 × 1.5384 | 475.37 |
| **Cash landed total** | sum of above | **4,359.69** |
| **Cash landed per unit** | ÷ 500 | **A$8.72** |
| **Economic landed per unit (ex creditable GST, if GST-registered [L3])** | (4,359.69 − 333.76) ÷ 500 | **A$8.05** |

**Sensitivities that matter:**
- No ChAFTA CoO → duty 5% = A$153.84, plus GST on the duty (A$15.38) → **+A$0.34/unit**.
- Air instead of sea (ASSUMPTION same goods at 0.4 kg/unit = 200 kg, at USD 6.50–8.50/kg [FRT1]) → freight alone A$2,000–2,615 vs A$246 by sea. Air kills this product class.
- The inspection (A$475) is **A$0.95/unit at 500 units** but A$0.10/unit at 5,000 — QC cost is a scale variable, not a fixed %.
- Excluded because UNSOURCED: broker fee, destination terminal/destuffing charges, local delivery. Real landed cost will be higher; the engine needs these as inputs.

## 1.6 QC / inspection services and costs

Priced per **man-day** (one inspector, one factory, one day, report in 24–48h) [Q1][Q2]:

| Provider tier | USD per man-day | Notes |
|---|---|---|
| Flat-rate independents | 120–250 (one provider flat USD 149) | Routine AQL checks |
| Mid-tier (V-Trust, Pro QC, InTouch, Sofeast) | 200–400 (V-Trust USD 268) | |
| QIMA | from ~USD 309 (range 290–420) | Online booking, same-evening report |
| Global firms (SGS, Intertek, Bureau Veritas, TÜV) | 400–600+ (SGS 420–520 typical) | Regulatory weight for certification-track orders |

Sources: [Q1][Q2][Q3][Q4]. Extras: remote-area travel USD 25–150/man-day; lab testing USD 50–500+ per test (separate service) [Q4].
Service types: pre-production check, during-production (DUPRO, at 20–40% complete), pre-shipment inspection (PSI, at 80%+ packed, AQL sampling), container loading supervision (USD 180–350) [Q3].
**Why it pays:** QIMA's Q1 2026 Quality Barometer found **major defects in ~28% of China factory inspections** — roughly one shipment in four [Q2]. Re-inspection rates across SGS/Intertek/QIMA average 11–14% [Q5].

## 1.7 Common failure modes

1. **Quality drift / fade:** first order matches the golden sample, later orders drift — TA only enforces what is *written in that order* [T2][T3]; mitigation = spec attached to every order + PSI per shipment (§1.6). (Drift rate itself: **UNSOURCED** as a %.)
2. **Spec-not-in-order disputes:** buyers "relying on something that was never written on the order" is the modal TA disappointment [T3].
3. **Off-platform payment fraud:** beneficiary mismatch / pressure to pay outside Alibaba [V1][V2].
4. **IP-infringing goods:** Alibaba/1688 listings routinely include trademarked designs, logo goods and patented products. Importing/selling them in Australia infringes AU trade mark / design / patent rights regardless of what the supplier claims, and Amazon AU will suppress listings and can terminate accounts on IP complaints. **Compliance line: no counterfeit, no "replica", no logo goods you don't own or license, no using a brand's listing images/copy.** Supplier "we have authorisation" claims must be verified against the rights holder — a supplier-provided "certificate" is not verification. (General legal principle stated for the programme; no specific %/statistic sourced, none claimed.)
5. **MOQ traps:** per-colour/per-size MOQs, branding and packaging MOQs far above the stock MOQ (§1.1); trading-company low MOQ at +10–20% unit price can still be the cheaper *test* [M2].
6. **Certification gap:** goods legal to make in China may not be legal to sell in AU (electrical safety, children's products, cosmetics, food-contact). Lab testing is a separate USD 50–500+/test cost [Q4]. Product-specific AU requirements were out of scope for this pass — **the engine should carry a compliance-cost input per category, defaulting to "not yet checked", never to zero.**
7. **Freight surprises:** volumetric-weight billing, LCL destuffing/terminal charges excluded from headline per-CBM quotes [FRT3], peak-season surcharges Sep–Jan [FRT2].
8. **1688-specific:** agent error / translation error on spec, RMB payment friction, no direct international shipping [M5].
9. **Anti-dumping duties survive ChAFTA** — ChAFTA removes ordinary duty only; dumping/countervailing duties still apply to affected lines [L5].

---

# STREAM 2 — Amazon US → AU Arbitrage Economics

## 2.1 How the price gaps arise

1. **Geographic price discrimination:** suppliers price "according to what they consider the market can bear" in each market (Treasury definition via Parliamentary inquiry) [A1]. Australia's smaller market, longer supply chain and fewer competing retailers sustain a premium ("Australia tax") [A2].
2. **Catalogue gaps:** US-exclusive brands/SKUs, niche electronics, US-exclusive books/media and specialty vitamins often have no AU listing at all, or only an inflated one [A3].
3. **US discount depth:** US sale events and end-of-line clearance discount harder than AU equivalents [A2].
4. **But the gap is usually smaller than it looks:** ShopBack's 2026 analysis found Amazon.com only beats Amazon.com.au for Australians in those narrow categories, and only above ~A$60; below that, AmazonGlobal shipping (A$12–35), 10% checkout GST and Amazon's **~4% FX conversion spread** erase the saving. Their rule of thumb: AU$60–250 items need a **>25% AU price gap** for the US to win; above A$250, ~15% [A3]. Landed-cost adders "routinely add 25 to 45% to the sticker" [A3].
5. **Amazon Global Store erosion:** many US items are now pre-listed on amazon.com.au in AUD, GST-inclusive, via consolidated freight — closing the catalogue gap the arbitrageur would exploit [A3]. If you can buy it on Global Store, so can your customer, at your competitor's price.

**Arbitrage ≠ a licence to ignore rights:** legitimate arbitrage = buying **genuine** goods at retail/wholesale in the US and reselling them. It crosses lines when: goods are counterfeit; you list under a brand's trademark in a way that implies authorisation; you scrape/reuse brand imagery; you evade GST by under-declaring customs value; you use a false ship-from location (Amazon warns this can terminate the account [G1]); or you sell goods that don't meet AU safety/ labelling law. Brand gating / IP complaints on Amazon can strand genuine stock too — see §2.6.

## 2.2 The selling-cost stack on Amazon AU (the destination side)

All Amazon AU fees are quoted **excluding GST** [S1][S2].

| Fee | Rate | Source |
|---|---|---|
| Selling plan | Professional **A$49.95/month**; Individual **A$0.99/item** | [S1][S2] |
| Referral fee | **6–15%** of total sales price (incl. delivery/gift-wrap charges), no min/max in AU. Consumer Electronics **8%**; Electronics Accessories **13.5%**; Home & Kitchen **13%**; Toys & Games **12%**; Beauty/Health **8% to A$20, 13% above**; Everything Else **15%** | [S1][S2][S3] |
| Media closing fee | A$1.00/item in media categories | [S2] |
| FBA fulfilment (per unit, item ≥ A$13) | Small envelope ≤75 g **A$4.55**; standard envelope 76–225 g **A$5.26**; large envelope ≤225 g **A$6.78**; parcel 501–1,000 g **A$9.22**; standard parcel ≤250 g **A$7.34** (items < A$13 are cheaper, e.g. A$3.64 small envelope) | [S1][S3][S4] |
| FBA storage | Standard size **A$37.00/m³/month** Jan–Sep, **A$51.80** Oct–Dec; oversize A$34.20/m³ Jan–Sep | [S1][S4] |
| Aged inventory surcharge | From 271 days: A$155/m³ (271–300 days) rising to **A$370/m³ or A$0.12/unit, whichever greater, at 366+ days** | [S4] |
| Unplanned prep service fees | ~A$0.80–2.00+/unit (one AU guide: up to A$2.50/unit) if stock arrives unlabelled/unbagged | [P1][P2] |
| Total Amazon take (typical) | Referral + FBA commonly **25–35% of price** | [S3] |

## 2.3 GST treatment — the part most arbitrage models get wrong

Three different regimes, decided by **where the goods are when sold** [G2][G3]:

| Situation | Who accounts for GST | Detail |
|---|---|---|
| Bought in US, shipped per-order from overseas to AU consumer, customs value ≤ A$1,000 (**LVIG**) | **Amazon collects** | Since 1 Jul 2018, Amazon must calculate, collect and remit **10% GST** on LVIG sold on Amazon.com / amazon.com.au by overseas sellers. On amazon.com.au offshore-dispatched sales Amazon deducts **1/11th** of the price + delivery you set. No fee for the collection service. These sales do **not** count toward your A$75,000 GST turnover [G1][G2] |
| Goods > A$1,000 customs value, shipped from overseas | **Border** | Not LVIG; Amazon does not collect; GST (and duty) collected at the border from the importer [G1][G3] |
| **Stock already in Australia (FBA AU warehouse)** — the normal arbitrage end-state | **You** | The sale is your own supply connected with Australia. LVIG rules are irrelevant. You register for GST when AU-connected turnover reaches **A$75,000** (21 days to apply), charge GST, remit on your BAS, and claim input credits on import GST and on GST charged on Amazon fees [G2][G3] |

**Consequences for the engine:**
- An AU FBA sale price is **GST-inclusive**: ex-GST revenue = price ÷ 1.1.
- Import GST paid at the border on your bulk import is **creditable if you are GST-registered** — a cash-flow cost, not a margin cost. If you are *not* registered (below threshold, importing stock to hold in AU), it is a real cost — and note FBA stock in AU counts toward the threshold from the first unit [G2].
- Buying from Amazon US as a *consumer* to resell: Amazon US will add LVIG GST at checkout on shipments to AU addresses (customs value ≤ A$1,000) [G1] — if the same goods are then imported in bulk / re-imported, model carefully to avoid GST being baked in twice with no credit for the first layer. (Mechanics depend on structure; accountant territory — flagged, not resolved here.)
- **AUSFTA:** US-origin goods may qualify for preferential duty; no general "US goods = 0% duty" figure was sourced in this pass — **UNSOURCED; do not default duty to 0 for US goods.** One forwarder-comparison source references "AUSFTA 0% qualifying US-origin duty" as a rule heading [FF2] — treat as "check per tariff line with CoO".

## 2.4 FX — USD/AUD handling and slippage

- **Mid-market, 29 Dec 2026: 1 USD = 1.5349–1.5384 AUD** (Finnhub 1.5349 [F1]; Goldexpay mid-market 1.5384 [F2]) — sources agree within 0.25%.
- **Wise USD→AUD:** mid-market rate + transparent fee; on USD 1,000, recipient gets ~A$1,530 (fee ~USD 2.82–5.53 depending on funding method; ~0.4–0.5% total cost) [F2][F3][F4].
- **Amazon's own currency converter: ~4% spread** over spot (ShopBack [A3]) — paying Amazon US in AUD via Amazon's converter, or receiving disbursements converted by Amazon, is the expensive path.
- **Banks/cards:** typically worse than Wise; airport kiosks 5–7% over interbank [F2b]. A card charging 2.99% (Alibaba, §1.2) *plus* a bank FX margin stacks both costs.
- **Slippage rule for the engine:** model FX at mid-market **minus a conversion-cost allowance of 0.5% (Wise-type) to 4% (Amazon converter)** depending on rail, and stress-test margin at ±5% AUD movement between buy date (USD cost locked) and sale/payout date (AUD revenue). The ±5% band is an **ASSUMPTION for stress-testing**, not a sourced volatility statistic.

## 2.5 Shipping models US → AU

| Model | How it works | Cost evidence | Fit |
|---|---|---|---|
| **Direct international shipping (AmazonGlobal / retailer ships)** | Buy on Amazon.com, ship to AU address | Shipping **A$12–35** per order + 10% LVIG GST at checkout + ~4% FX if using Amazon converter [A3] | Single-unit validation only; per-unit freight destroys bulk margin |
| **Freight forwarder / consolidator** (MyUS, Stackry, Shipito, others) | US address (NH/FL/DE — low/no US sales tax), receive + consolidate + forward | Consolidator air: **USD 11.00/kg at ≥8 kg** consolidated, **USD 15.50/kg below 8 kg** (AQX LAX) [FF2]; MyUS 5 kg merged to Sydney ~USD 115–127 all-in vs AQX USD 87.23 DHL for 5 kg [FF1]; Stackry: USD 2 receiving + USD 3/box consolidation, 45 days free storage [FF1][FF3]; MyUS Premium USD 9.99/month, Single tier USD 2.99/package handling [FF1]. Independent cross-check calculator default for US→AU arbitrage: freight **USD 7/kg + USD 100/shipment clearance** [X1] — *below the forwarder quotes above; sources disagree, use USD 7–17/kg as the planning band by weight/service* | The core arbitrage lane: batch to ≥8 kg to hit the better per-kg tier |
| **Bulk air / sea freight + own AU import** | Buy in US, palletise, import under your ABN, prep in AU, inbound to FBA AU | Use Stream 1 freight logic in reverse; no US→AU bulk rate was directly sourced in this pass — **UNSOURCED for sea US→AU**; do not borrow China-lane rates | Larger, proven SKUs only |
| **FBA prep (AU)** | 3PL receives, inspects, labels, polybags, ships to FBA | FNSKU labelling **A$0.50–0.80/unit** (Prep Prime A$0.70); polybagging **A$0.80–1.50/unit**; bubble wrap A$1.20 first unit; total typical prep **A$1.70–2.60/unit**; Amazon Partnered Carrier inbound **A$4.99/box** ex GST [P1][P2][X2] | Budget A$1.50–2.60/unit unless self-prepping |

US sales-tax note: forwarder addresses in no-sales-tax states (Stackry NH = 0%) or resale-exempt arrangements (MyUS FL) can avoid US state sales tax that a direct AU-address purchase may attract [FF1][FF3] — a real, legitimate margin line when the forwarder's status genuinely applies.

## 2.6 Returns, stranded and aged inventory — the silent costs

- **Return-rate benchmarks (sources vary; ranges preserved):** consumables/grocery 3–6%; home & kitchen 4–10%; electronics/accessories 8–20% (guides split: 8–12% [R1], 8–15% [R4], 15–20% [R2]); apparel 15–40%; shoes 20–35% [R1][R2][R4][R5]. Amazon's own published proxy — returns-processing-fee thresholds — runs 2.9% (Grocery) to 12.8% (Backpacks/Handbags/Luggage); Home & Kitchen threshold 8.1%, Electronics Accessories 8.8% [R4].
- **Cost per return:** on a refund Amazon returns the referral fee **minus a refund administration fee of the lesser of USD/A$5 or 20% of the referral fee**, and **does not refund the FBA fulfilment fee** [R1][X2]. US worked example: a USD 29.99 item's return can total **USD 38–52** once lost revenue, fulfilment fee, returns processing and unsellable COGS are counted [R5].
- **Planning allowance used by practitioners:** reserve **2–5% of revenue** for returns/damage [X3]; AU calculator guidance: start at **5%** if you have no own data, most categories 2–5%, apparel/electronics higher [X2].
- **Stranded inventory:** stock received but inactive (listing error, IP complaint, missing box-content data, pricing error) earns nothing while storage accrues; faulty shipping labels are cited as the most common 2026 stranding cause in AU prep guides [P2]. No reliable $ rate sourced — **UNSOURCED as a number; model as time (days stranded × storage) + removal cost.**
- **Aged inventory:** surcharge from 271 days (A$155/m³) to 366+ days (A$370/m³ or A$0.12/unit) on top of monthly storage [S4] — slow arbitrage stock (bought because it was cheap, not because it turns) is taxed by the warehouse.
- **Removal/disposal:** charged separately; rates only in Seller Central [S4] — **UNSOURCED here.**

## 2.7 Worked examples (Stream 2)

Common inputs: FX **1 USD = 1.5384 AUD** [F1][F2]; seller is GST-registered in AU, stock held in FBA AU, so sale GST is the seller's (revenue shown ex-GST = price ÷ 1.1) and import GST is creditable (shown as cash-flow only) [G2][G3]; Amazon fees ex-GST as published [S1]; Professional plan A$49.95/month excluded per-unit (state your volume divisor in the engine).

### Example A — Electronics accessory: the gap that survives (barely)

ASSUMPTIONS: US buy price **USD 30.00**; unit weight **0.6 kg**; batch of 20 units (12 kg) via consolidator at the ≥8 kg tier; AU sale price **A$99.00**; category Electronics Accessories.

| Line | Calculation | AUD |
|---|---|---|
| US buy cost | USD 30.00 × 1.5384 | 46.15 |
| Forwarder freight | 0.6 kg × USD 11.00/kg [FF2] × 1.5384 | 10.15 |
| FBA prep (label A$0.70 + polybag A$0.80 [P2]) | | 1.50 |
| **Landed cost (ex import GST)** | | **57.81** |
| Import GST (cash-flow only, creditable) | 10% × (46.15 + 10.15) approx. VoTI | (5.63) |
| Sale price (incl. GST) | | 99.00 |
| Ex-GST revenue | 99.00 ÷ 1.1 | 90.00 |
| Referral fee 13.5% [S1] | 13.5% × 99.00 | −13.37 |
| FBA fulfilment (parcel 501–1,000 g [S3]) | | −9.22 |
| Storage (ASSUMPTION: ~0.002 m³ × A$37/m³ × 1 month [S1]) | | −0.07 |
| **Profit before returns** | 90.00 − 57.81 − 13.37 − 9.22 − 0.07 | **9.53** |
| Returns allowance 3% of ex-GST revenue (within the 2–5% planning band [X3]; electronics benchmark 8–15% return *rate* [R4] — allowance is cost-weighted, not the rate) | | −2.70 |
| **Net profit per unit** | | **A$6.83** |
| Net margin on ex-GST revenue / ROI on landed | 6.83 ÷ 90.00 / 6.83 ÷ 57.81 | **7.6% / 11.8%** |

Verdict: a **USD 30 → A$99** headline gap (2.14× the AUD-converted buy price) compresses to a **single-digit margin**. It survives only because the batch hit the ≥8 kg freight tier and the item is light. At the <8 kg tier (USD 15.50/kg [FF2]) freight rises A$4.15/unit and net profit falls to ~A$2.68. Using Amazon's converter (+~4% FX [A3]) instead of a Wise-type rail wipes out most of what remains.

### Example B — Low-ticket home item: the gap that doesn't survive

ASSUMPTIONS: US buy price **USD 12.00**; unit weight **0.2 kg**; small batch shipped at the <8 kg forwarder tier; AU sale price **A$39.95**; category Home & Kitchen.

| Line | Calculation | AUD |
|---|---|---|
| US buy cost | USD 12.00 × 1.5384 | 18.46 |
| Forwarder freight | 0.2 kg × USD 15.50/kg [FF2] × 1.5384 | 4.77 |
| FBA prep [P2] | | 1.50 |
| **Landed cost (ex import GST)** | | **24.73** |
| Sale price (incl. GST) / ex-GST revenue | 39.95 / ÷1.1 | 39.95 / 36.32 |
| Referral fee 13% [S1] | 13% × 39.95 | −5.19 |
| FBA fulfilment (standard parcel ≤250 g [S4]) | | −7.34 |
| Storage [S1] | | −0.07 |
| **Profit before returns** | 36.32 − 24.73 − 5.19 − 7.34 − 0.07 | **−1.02** |
| Returns allowance 5% of ex-GST revenue (AU guidance starting point [X2]) | | −1.82 |
| **Net profit per unit** | | **−A$2.83 (LOSS)** |

Verdict: a USD 12 item "selling for nearly A$40" loses money. Fixed per-unit costs (FBA fulfilment A$7.34 + prep A$1.50 + minimum freight) are **36% of the sale price** before referral. This is the ShopBack A$60 break-even rule [A3] showing up inside FBA maths: **low-ticket US→AU arbitrage is structurally unprofitable unless freight is consolidated to near-zero per unit or the AU price is far higher.**

---

# Key numbers for the margin engine

| Quantity | Value / range | Source |
|---|---|---|
| FX USD→AUD (mid-market, 29 Dec 2026) | 1 USD = 1.5349–1.5384 AUD | Finnhub [F1]; Goldexpay [F2] |
| FX conversion cost — Wise-type rail | ~0.4–0.5% total on USD 1,000 | Goldexpay/Wise [F2][F4] |
| FX spread — Amazon currency converter | ~4% | ShopBack [A3] |
| Alibaba MOQ — general | 100–1,000 units (50–500 in another guide) | OneCart [M4]; WorldFirst [M3] |
| 1688 MOQ — general | 2–50 pcs typical listings; 50–200 in other guides | HiSourcing [M2]; WorldFirst [M3] |
| 1688 vs Alibaba price gap | 1688 often 20–40% cheaper | HappyBox [M6] |
| Trading-company MOQ / price effect | MOQ 50–70% lower; price 10–20% higher | HiSourcing [M2] |
| Trade Assurance fee to buyer | USD 0 (protection); card/PayPal 2.99%; T/T ~USD 40 bank fee | Importivity [T1]; TradeRouteGuide [T2] |
| Trade Assurance claim window | 30 days from delivery (60 Enterprise) | [T1][T2] |
| Trade Assurance late compensation cap | USD 100 (5% per [T1]; 10% coupon per [T2] — sources disagree) | [T1][T2] |
| Supplier verification (third-party) | USD 200–400 | SoleyB2B [V2b] |
| Express courier China→AU | USD 5.50–14/kg by weight; 2–5 days | Transifly [FRT5]; DFH [FRT6] |
| Air freight China→AU | USD 3.80–8.50/kg by weight break; 2–7 days | Toncent [FRT1]; WCA [FRT2] |
| Sea LCL China→AU | USD 50–150/CBM planning band (quotes 50–370); 12–22 days port-to-port | [FRT1][FRT2][FRT3] |
| Sea FCL 20GP China→AU | USD 800–1,800 (avg ~1,469 Shanghai→Sydney) | Basenton [FRT2b]; Toncent [FRT1] |
| DDP sea China→AU | USD 80–260/CBM | [FRT2][FRT3] |
| Marine insurance — general / LCL / electronics | 0.30–0.50% / 0.40–0.80% / 0.50–1.00% of 110% CIF | Importivity Cargo [INS1]; EasyChinaWarehouse [INS2] |
| AU customs duty — China origin with ChAFTA CoO | 0% (Free) | EpicTax ChAFTA [L4] |
| AU customs duty — general rate (no origin proof) | Commonly 5% of customs value | [L4][L5] |
| AU import GST formula | 10% × (customs value + duty + freight + insurance) | SeaLogic [L1] |
| AU low-value threshold (border) | ≤ A$1,000: no duty/GST at border | Nozi/ABF [L3]; iSend [L5] |
| ABF Import Processing Charge (electronic) | A$50 (A$1,001–9,999); A$152 (≥A$10,000) | [L2][L3] |
| DAFF biosecurity charge | A$48 air / A$71 sea | [L2][L3] |
| QC inspection — QIMA / mid-tier / global | USD ~309 / 200–400 / 400–600+ per man-day | [Q1][Q2][Q3] |
| QC defect signal | ~28% of China inspections had major defects (QIMA Q1 2026) | GoogolTraders/QIMA [Q2] |
| Amazon AU Professional plan | A$49.95/month ex GST | [S1][S2] |
| Amazon AU referral — Electronics / Electronics Accessories / Home & Kitchen / Everything Else | 8% / 13.5% / 13% / 15% of total sales price | [S1][S2] |
| Amazon AU FBA fulfilment | A$4.55 (small envelope ≥A$13 items) to A$9.22 (parcel 501–1,000 g) | [S1][S3] |
| Amazon AU FBA storage | A$37.00/m³/mo (Jan–Sep); A$51.80 (Oct–Dec) | [S1] |
| Amazon AU aged inventory surcharge | A$155/m³ at 271–300 days → A$370/m³ or A$0.12/unit at 366+ days | ChosenGrowth [S4] |
| LVIG GST (offshore → AU consumer, ≤A$1,000) | 10%, collected & remitted by Amazon; 1/11th deducted on amazon.com.au offshore sales | Amazon Seller Central [G1] |
| GST registration threshold (AU-connected sales) | A$75,000 turnover | EpicTax [G2][G3] |
| US→AU forwarder air — consolidated / small | USD 11.00/kg (≥8 kg) / USD 15.50/kg (<8 kg) | AQX [FF2] |
| US→AU forwarder — calculator default (cross-check) | USD 7/kg + USD 100/shipment | QuickShipment [X1] |
| Forwarder handling — Stackry / MyUS | USD 2 receive + USD 3/box consolidate / USD 9.99/mo Premium | [FF1][FF3] |
| FBA prep AU — label / polybag / total | A$0.50–0.80 / A$0.80–1.50 / ~A$1.70–2.60 per unit | OzPrep [P1]; Prep Prime [P2] |
| Amazon AU Partnered Carrier inbound | A$4.99/box ex GST | ScaleGlobally [X2] |
| Return-rate benchmarks — home / electronics / apparel | 4–10% / 8–20% / 15–40% | [R1][R2][R4] |
| Refund administration fee | Lesser of $5 or 20% of referral fee; FBA fee never refunded | Nova [R1]; ScaleGlobally [X2] |
| Returns planning allowance | 2–5% of revenue (start at 5% if no own data) | ArbitrageCart [X3]; ScaleGlobally [X2] |
| US→AU viability rule of thumb | US wins only above ~A$60 and with >25% price gap (A$60–250) | ShopBack [A3] |
| AU broker fee / port & local delivery / US→AU bulk sea rate / removal-disposal rate | **UNSOURCED** — engine must take as user inputs | — |

---

# Sources

**MOQ / 1688**
- [M1] Kin Sourcing — What Is MOQ? China Factory Guide — https://kinsourcing.com/blog/what-is-moq-china-sourcing/
- [M2] HiSourcing — MOQ Meaning & How to Negotiate — https://www.hisourcing.com/moq-meaning/
- [M3] WorldFirst — How to buy wholesale from China — https://www.worldfirst.com/sg/blog/doing-business-with-china/how-to-buy-wholesale-from-china-to-singapore/
- [M4] OneCart — MOQ Meaning & Alibaba Guide — https://www.getonecart.com/minimum-quantity-order-moq-what-it-is-why-it-matters-and-how-to-optimize-it/
- [M5] Bridge Intl — How to Buy from 1688 and Ship to Perth — https://bridgeintl.com.au/blog/how-to-ship-from-1688-to-perth/
- [M6] HappyBox Logistics — 1688 Sourcing Agent / Buyer's Guide — https://happyboxlogistics.com/1688

**Trade Assurance**
- [T1] Importivity — Alibaba Trade Assurance: Fees, Claims and Deadlines — https://importivity.com/blog/alibaba-trade-assurance/
- [T2] TradeRouteGuide — Alibaba Trade Assurance 2026: What It Covers & How to Claim — https://traderouteguide.com/alibaba-trade-assurance-explained/
- [T3] Suppliers.ai — Alibaba Trade Assurance Coverage, Fees and Claims — https://suppliers.ai/blog/alibaba-trade-assurance
- [T4] QuantumSZ — Alibaba Trade Assurance Review 2026 — https://www.quantumsz.com/en/blog/guide/alibaba-trade-assurance-review/

**Supplier verification**
- [V1] China Sourcing Wiki — How to Verify an Alibaba Supplier Before You Pay — https://www.chinasourcingwiki.com/1688-alibaba/verify-alibaba-supplier
- [V2] FactoryAuditB2B — Verify an Alibaba Supplier — https://factoryauditb2b.com/guides/verify-alibaba-supplier-before-paying
- [V2b] Soley B2B — How to Verify an Alibaba Supplier in 10 Minutes — https://soleyb2b.com/insights/how-to-verify-an-alibaba-supplier-in-10-minutes
- [V3] Scrutinex — How to Verify a Supplier on Alibaba Before You Pay — https://scrutinex.com/blog/how-to-verify-a-supplier-on-alibaba

**Freight China→AU**
- [FRT1] Toncent — Shipping from China to Australia: Sea & Air Freight Rates — https://toncentlink.com/shipping-from-china-to-australia-sea-air-freight-rates-costs-and-transit-times/
- [FRT2] WCA Link — Shipping from China to Australia — https://wcalink.com/en/destinations/australia/
- [FRT2b] Basenton — Shipping Costs from China to Australia in 2026 — https://www.basenton.com/how-much-does-it-cost-to-ship-from-china-to-australia/
- [FRT3] Sboten Logistics — Shipping from China to Australia — https://www.sbotenlogistics.com/shipping-from-china-to-australia
- [FRT4] Swift Cargo — Air vs Sea Freight for Australian Importers — https://blog.swiftcargo.solutions/air-vs-sea-freight-australia-import/
- [FRT5] Transifly — Shipping from China to Australia: 2026 Rates — https://www.transifly.com/shipping-from-china-to-australia/
- [FRT5b] DFH Logistics — Top 10 Freight Forwarders from China to Australia — https://dfhlogistics.com/top-10-freight-forwarders-from-china-to-australia/
- [FRT6] China Top Freight — Best Express Shipping from Shenzhen to Australia — https://chinatopfreight.com/best-express-shipping-from-shenzhen-to-australia/
- [FRT6b] Maskura Logistics — Shipping from China to Australia: Costs & Transit Times — https://maskuralogistics.com/shipping-from-china-to-australia/
- [FRT7] Huabang Express — International Express to Australia — https://www.huabangexpress.com/articles/shipping-china-to-australia-international-express-guide

**Landed cost / duty / GST (AU)**
- [L1] SeaLogic — Australian Import Duty and GST Explained — https://sealogic.com.au/insights/import-duty-gst-australia-guide/
- [L2] LandedTaxCalc — Australia Import GST, VoTI & Landed Cost Calculator — https://landedtaxcalc.com/australia-import-gst-calculator/
- [L3] AU Finance Calculators — Import Duty Calculator (ABF-sourced charges) — https://aufinancecalculators.com/tax-and-business/import-duty-calculator/ ; also Nozi — Import tax Australia — https://www.nozi.com.au/guides/importing-to-australia
- [L4] Epic Tax — Importing from China to Australia: Duty, GST and the ChAFTA Saving — https://www.epictax.com.au/resources/articles/import-duty-australia-from-china
- [L5] iSend — Import from China to Australia: Shipping, Customs & GST — https://isend.com.au/import-from-china-to-australia/ ; also TradeRouteGuide — https://traderouteguide.com/australia-import-from-china-customs/

**Insurance**
- [INS1] Importivity — Cargo Insurance Cost and Rates in 2026 — https://cms.importivity.com/blog/cargo-insurance-cost/
- [INS2] EasyChinaWarehouse — International Shipping Insurance: Cover and Cost — https://easychinawarehouse.com/what-is-international-shipping-insurance-and-how-much-does-it-cost/

**QC / inspection**
- [Q1] ChinaWithMe — Pre-Shipment Inspection in China (2027 Guide) — https://chinawithme.com/guides/pre-shipment-inspection-china
- [Q2] Googol Traders — China Product Inspection Cost: 2026 Price Guide — https://cms.googoltraders.com/china-product-inspection-cost-guide/
- [Q3] Simple China Sourcing — Best Inspection Companies in China 2025 — https://simplechinasourcing.com/best-inspection-companies-in-china-2025-where-300-protects-a-30000-shipment/
- [Q4] Import QC — How much does a quality inspection in China cost? (2026) — https://www.importqc.com/insights/china-quality-inspection-cost-2026/
- [Q5] China Gateway 360 — Intertek vs SGS vs QIMA — https://china-gateway360.com/intertek-vs-sgs-vs-qima-quality/

**Amazon AU fees**
- [S1] Epic Tax — Amazon FBA Australia Fees and GST: A Worked Example (fees read from Amazon AU pricing page 30 Oct 2026) — https://www.epictax.com.au/resources/articles/amazon-fba-australia-fees
- [S2] AMZ Product Launcher — Amazon Australia Seller Fees: Complete 2026 Breakdown (source: sell.amazon.com.au/pricing, 24 Jul 2026) — https://amzproductlauncher.com.au/blog/amazon-australia-seller-fees-complete-breakdown/
- [S3] FulfilPackers — Amazon Seller Pricing in Australia: 2026 Fees — https://www.fulfilpackers.com/blog/amazon-seller-pricing-explained-what-you-need-to-know/
- [S4] Chosen Growth — Amazon Seller Fees in Australia / FBA Fees in Australia — https://chosengrowth.co/insights/amazon-seller-fees-australia/

**GST / LVIG**
- [G1] Amazon Seller Central — FAQ on Australia's Low Value Imports GST — https://sellercentral.amazon.com/help/hub/reference/external/G4BBHW7XBNS2GMWU
- [G2] Epic Tax — Selling on Amazon Australia from China: GST, ABN and Who Collects What — https://www.epictax.com.au/resources/articles/selling-on-amazon-australia-from-china
- [G3] Epic Tax — Does Amazon Charge or Collect GST in Australia? — https://www.epictax.com.au/resources/articles/does-amazon-collect-gst-australia

**FX**
- [F1] Finnhub — USD/AUD (1 USD = 1.5349 AUD, 29 Dec 2026) — https://finnhub.io/?q=%22USD%2FAUD%22
- [F2] Goldexpay — USD to AUD (mid-market 1.5384; Wise USD 1,000 → A$1,530.74, fee USD 4.95) — https://goldexpay.com/convert/usd-to-aud
- [F2b] ILoveMoney — USD to AUD Houston (Wise ~0.9%; airport kiosks 5–7%) — https://www.ilovemoney.net/rates/houston/usd-to-aud
- [F3] FX Skipper — Send USD to AUD (mid-market 1.5336, 27 Dec 2026) — https://fxskipper.com/send-money/usd-to-aud/
- [F4] Wise — Send Money to Australia / USD→AUD comparison (1 USD = 1.5381; fee USD 5.53 on USD 1,000) — https://wise.com/us/send-money/send-money-to-australia and https://wise.com/us/compare/wise-usd-to-aud

**Arbitrage / price gaps**
- [A1] Parliament of Australia — "At what cost? IT pricing and the Australia Tax", Ch. 2 — https://aphref.aph.gov.au/house/committee/ic/itpricing/report/chapter2.htm
- [A2] Tech Guide — The Aussie Tech Tax: How to Buy Gadgets from the US and Actually Save — https://www.techguide.com.au/news/gadgets-news/the-aussie-tech-tax-how-to-buy-gadgets-from-the-us-and-actually-save/
- [A3] ShopBack AU — Amazon.com.au vs Amazon US 2026: When Is US Cheaper? — https://www.shopback.com.au/blog/finance/amazon-com-au-vs-amazon-us-site
- [X1] QuickShipment — Amazon Arbitrage Calculator US vs AU (defaults checked 14 Dec 2026) — https://quickshipment.co/amazon-arbitrage-calculator.html
- [X2] Scale Globally With Eli — Amazon Margin Calculator, Australia and US — https://scalegloballywitheli.com/calculator
- [X3] ArbitrageCart — Online Arbitrage Unit Economics: ROI, Margin & Fee Modeling — https://arbitragecart.com/online-arbitrage-unit-economics-roi-guide.html

**Forwarders US→AU**
- [FF1] Prostobox — MyUS & ShopMate Alternative for Australia (quotes checked 9 Dec 2026) — https://www.prostobox.com/p/myus-alternative-australia
- [FF2] AQX Logistics — Best MyUS, Stackry & ShopMate Alternative AU (USD 11.00/kg ≥8 kg; USD 15.50/kg <8 kg) — https://aqxlogistics.com/blog/best-shopmate-myus-stackry-alternative-australia-2027
- [FF3] Prostobox — Stackry Alternative (Stackry USD 2 + USD 3/box, 45-day storage) — https://www.prostobox.com/p/stackry-alternative
- [FF1b] Refurb.me — Australia import duty calculator for US purchases (MyUS/Stackry quotes, 2 Dec 2026) — https://www.refurb.me/import-costs/australia

**FBA prep AU**
- [P1] Oz Prep Services — Amazon FBA Prep Services Australia vs DIY — https://ozprepservices.com.au/amazon-fba-prep-services-australia-diy-cost/
- [P2] Prep Prime — FBA Prep & 3PL Fulfillment in Melbourne, Australia rates — https://prepprime.com/australia/ ; also Oz Prep — FBA Prep Australia Guide — https://ozprepservices.com.au/best-amazon-fba-prep-service-australia-guide/

**Returns**
- [R1] Nova Data — Amazon seller FAQ / What is a good refund rate on Amazon? — https://novadata.io/resources/answers and https://novadata.io/resources/answers/what-is-a-good-refund-rate-on-amazon
- [R2] My Wife Quit Her Job Ep. 458 — Hidden Amazon FBA Fees (Vladi Gordon) — https://mywifequitherjob.com/episode458/
- [R4] SellerForge — Amazon Return Rates by Category (2026 Benchmarks) — https://www.sellerforge.ai/blog/amazon-return-rates-by-category
- [R5] 595 Agency — Amazon Returns and Refunds: Reduce Return Rates and Recover Lost Revenue — https://www.595.agency/blog/amazon-returns-refunds-reduce-rate

*End of Research Seat A deliverable.*

---

# Amazon Rules — Research Seat B
## Cosmo Storefront Toolset programme, W1 — commissioned 2026-12-29

**Date researched:** 2026-12-29 (Australia/Sydney)  
**Scope:** amazon.com.au first, with Amazon-wide Seller Central policy where Amazon applies it globally.  
**Method:** Amazon's own Seller Central / Sell on Amazon / SP-API developer documentation preferred; ACCC / Product Safety Australia / Australian trade-mark law sources for AU law. Secondary seller guides are used only where Amazon's operative page sits behind a Seller Central login, and are labelled as such.  
**Reading rule used throughout:** **[Policy as written]** = what a cited policy/page actually says. **[Enforcement as practised]** = what sellers, Amazon forum staff replies and appeal guides consistently report happens — not a promise by Amazon. Where the two diverge, the divergence *is* the finding.

> This is general research, not legal advice. Amazon changes fees, gates and help-page wording without notice; every fee and gate below must be re-checked in the live Seller Central account before money is committed.

---

## Executive takeaways — the lines that constrain design most

1. **There is no explicit Amazon ban on retail/online arbitrage in the sources found, and Amazon itself publishes a reselling guide describing it — but arbitrage has no protected status.** The seller carries the full authenticity-documentation burden, and the documents arbitrage normally produces (retail receipts / online order confirmations) are the documents Amazon routinely rejects for gating and for authenticity appeals. Legality under AU law ≠ listability on Amazon.
2. **Invoice quality is the single gating factor.** For brand/category approval: manufacturer/authorized-distributor invoice, dated within **180 days**, ≥10 units (higher minima reported for some safety/consumable categories), buyer name/address exactly matching Seller Central, supplier name/address/contact visible, only pricing redactable. For authenticity/IP appeals: invoices dated within **365 days**, quantities covering units sold.
3. **A "Storefront" in the seller sense (Amazon Brand Store) is NOT available to a pure arbitrage reseller of other people's brands.** It requires a Professional plan + enrolment in **Amazon Brand Registry** for *your own* brand, which requires a pending or registered trademark and brand name/logo on products/packaging, plus an Amazon Ads account. Listing other brands' products gives no Store.
4. **SP-API is the only sanctioned automation surface.** It requires a Professional account, identity verification and a Solution Provider Portal developer profile; standard (non-restricted) roles typically take **1–2 weeks** to review. Request only the roles needed (Product Listing, Pricing, Amazon Fulfillment, Inventory and Order Tracking, Finance and Accounting). Restricted/PII roles trigger a much heavier 3-stage review. Scraping Seller Central or using a customer's credentials outside SP-API is outside this model.
5. **AU law permits parallel (grey) imports of genuine goods in many cases — Amazon policy is stricter than AU law, and ACCC consumer guarantees still fall on the AU seller.** A product can be lawful to import, yet gated, IP-complained, or non-compliant with an ACCC mandatory standard on Amazon AU.
6. **FBA AU exists and is priced publicly, but FBA does not cure a compliance defect.** Prohibited-for-FBA, recalled, banned, hazmat or non-compliant stock can be refused, disposed of, or trigger account action.

---

## 1. Retail / online arbitrage — allowed?

### 1.1 Policy as written — no arbitrage ban found; a reselling guide exists

- **[Policy as written]** No Amazon policy page found in this research states "retail arbitrage is prohibited" or "online arbitrage is prohibited" as a business model. Secondary guides that quote Amazon's own reselling guide report Amazon defines retail arbitrage as *"purchasing products from retail stores at lower prices and reselling them for a profit"* and says it is possible *"if you follow Amazon selling guidelines."* (Third Party Report — Retail arbitrage on Amazon, summarising Amazon's reselling guide: https://thirdpartyreport.com/guides/launch-and-grow/retail-arbitrage/ ; AMZBase — Amazon Arbitrage Explained: https://amzbase.com/guides/amazon-arbitrage-guide/)
- **[Policy as written]** What Amazon *does* prohibit, in its own words, is counterfeit/inauthentic selling, IP infringement, restricted products, and a specific form of dropshipping (see §1.4). Those prohibitions apply to every seller, arbitrage or not.

### 1.2 The rule that bites first: Anti-Counterfeiting / authenticity documentation

Amazon's Anti-Counterfeiting Policy (Seller Central help):

> *"The sale of counterfeit products is strictly prohibited."*  
> *"You must provide records about the authenticity of your products if Amazon requests that documentation"*  
> *"Sell Only Authentic and Legal Products. It is your responsibility to source, sell, and fulfill only authentic products that are legal for sale."*

And on records, in the same policy summary returned from Seller Central:

> *"Maintain and Provide Inventory Records. Amazon may request that you provide documentation (such as invoices) showing the authenticity of your products or your authorization to list them for sale. You may remove pricing information from these documents, but providing documents that have been edited in any other way or that are misleading is a violation of this policy…"*  
> *"Consequences of Selling Inauthentic Products. If you sell inauthentic products, we may immediately suspend or terminate your Amazon selling account (and any related accounts), dispose of any inauthentic products in our fulfillment centers at your expense, and/or withhold payments to you."*

Source: Amazon — Anti-Counterfeiting Policy, Seller Central: https://sellercentral.amazon.com/help/hub/reference/external/G201165970?locale=ko-KR

**Design implication:** "Genuine" is not self-certifying. If the toolset cannot produce, per ASIN, a verifiable supply-chain file, it should treat the ASIN as unlistable — because Amazon can demand that file at any time, not only at listing.

### 1.3 "Inauthentic" complaints — what they are

- **[Policy as written]** An "inauthentic" / product-authenticity complaint is a doubt about genuineness / supply chain, triggered by a customer complaint, a rights-owner complaint, or Amazon's own checks. It is recorded on the Account Health page; the seller appeals there with documentation. Amazon's IP/authenticity help routes trademark/counterfeit-on-product appeals to *"an invoice or Order ID that demonstrates the authenticity of the product"* via the Account Health Dashboard. (Amazon — Intellectual Property Policy: https://sellercentral.amazon.com/help/hub/reference/external/G201361070?locale=ta-IN)
- **[Enforcement as practised]** Appeal guides and Amazon forum-staff summaries consistently report the accepted invoice standard for authenticity appeals: commercial invoice from a manufacturer / distributor / wholesaler, supplier full name, address, phone and website visible; buyer name/address **exactly** as in Seller Central; date within the last **365 days**; quantities covering units sold; product identifiable / matching the ASIN; pricing may be redacted, nothing else edited. Retail receipts, packing slips, pro-forma invoices, quotes and order confirmations are routinely rejected; Amazon may contact the supplier to verify. (ZevGeeks — Amazon Inauthentic Complaint: https://support.zevgeeks.com/help/amazon/inauthentic-complaint ; AMZ Sellers Attorney — Amazon Invoice Requirements: https://www.amazonsellers.attorney/blog/amazon-invoice-requirements-2025-avoid-inauthentic-suspensions)  
  *Ambiguity flagged:* Amazon's full invoice-requirements help page sits behind Seller Central login; the 365-day / coverage detail above is from secondary sources summarising it and forum staff replies, not from a publicly readable Amazon page retrieved in this research. Verify in-account.
- **[Enforcement as practised]** This is the arbitrage trap in one sentence: a Kmart/Target/Amazon.com order confirmation proves *you bought something*, it does not prove an *authorized supply chain* — and it is the second thing Amazon asks for.

### 1.4 The dropshipping boundary — online arbitrage must take possession

Amazon's Drop Shipping Policy (Seller Central, G201808410):

> *"Purchasing products from another online retailer and having that retailer ship directly to customers"* is listed as an example of drop shipping that is **not permitted**.  
> Permitted drop shipping requires the seller to *"Be the seller of record of your products"*, identify only themselves on *"all packing slips, invoices, external packaging"*, remove third-party identifiers before shipping, and be responsible for returns.

A newer rendering of the same policy in search results phrases the retail-to-customer variant as *"strictly prohibited without exception"* where the shipment does not identify you as seller of record or anyone else appears on slips/invoices/packaging.

Source: Amazon — Drop Shipping Policy: https://sellercentral.amazon.com/help/hub/reference/external/G201808410

**Design implication:** "Buy on retailer site → ship straight to Amazon customer / to FBA with retailer paperwork" must be a hard block in the toolset. Compliant arbitrage flow is: buy → take delivery / prep centre → relabel, remove retailer paperwork → ship to customer or into FBA as your stock.

### 1.5 Condition — "New" means factory-new

- **[Enforcement as practised / policy summary]** Secondary guides quoting Amazon's condition guidelines report New requires an item as if bought *"right off the shelf in its factory packaging"*, unopened, undamaged, with warranty details where applicable. (AMZBase: https://amzbase.com/guides/amazon-arbitrage-guide/ ; Third Party Report: https://thirdpartyreport.com/guides/launch-and-grow/retail-arbitrage/)
- Clearance, shelf-worn, opened, missing-accessory or retailer-stickered stock listed as New is a recurring source of "used sold as new" and authenticity complaints. The toolset must not auto-map "bought at retail" → "New".

### 1.6 Other written rules that bite arbitrage sellers

- **Seller Code of Conduct / Business Solutions Agreement §3:** Amazon reserves suspension/termination and funds-withholding; §3 is the clause cited in deactivation notices. (See §5.)
- **Pricing / Featured Offer:** No rule found guarantees arbitrage sellers Featured Offer eligibility; eligibility is account/ASIN-specific and checked in Seller Central. Do not design on assumed Buy Box access.
- **Bundles / ASIN creation:** Secondary 2026 guides report tightening — e.g. resellers needing a Brand Registry reseller role to create new ASINs for enrolled brands, and manufacturer-packed bundle rules. *Ambiguity flagged:* these were reported, not verified on a public Amazon page in this research; verify in Seller Central before designing ASIN-creation features. (AMZBase: https://amzbase.com/guides/amazon-arbitrage-guide/)

---

## 2. Brand gating and category gating

### 2.1 Three different gates — do not conflate them

| Gate | Level | Trigger | Typical proof |
|---|---|---|---|
| Category approval | Category / sub-category | Safety, regulation, quality risk (e.g. grocery, beauty/health, toys in some cases, dietary supplements, collectibles) | Invoices + sometimes safety/compliance docs, business licence, photos |
| Brand approval ("gating") | Brand, across categories | Brand request via Brand Registry, or Amazon decision after counterfeit/IP history | Manufacturer/distributor invoices; harder brands also a Letter of Authorisation (LOA) from the brand owner |
| Product / ASIN restriction | Single ASIN | Recall, hazmat, safety, age, regulatory status | Often no application path, or ASIN-specific docs |

Sources: Xcelerate — Amazon Brand Approval and Ungating Explained: https://xceleratebrands.com/blogs/amazon-brand-approval-gating-and-ungating-how-to-get-approved-to-sell ; SellerSentry — Brand Gating: Registry Enrollment Is Not the Gate: https://sellersentryhq.com/blog/2026-11-17-amazon-brand-gating-ungating-evidence/index.html ; Amazon AU — Sell page (categories overview: *"Some categories are open to all sellers, some require a Professional seller account, some require approval to sell, and some include products that cannot be sold by third-party sellers"*): https://sell.amazon.com.au/sell?initialSessionID=355-7387079-4739453&ld=ASXXSCTSEDirect

Key distinctions:

- **Brand Registry ≠ gating, and ≠ brand approval.** Registry is for brand *owners* to protect their own brand. Enrolling your own brand does not ungate you for someone else's brand, and a brand being in Registry does not by itself gate it — Amazon activates gating. (SellerSentry, above.)
- **Approval in one gate does not open another.** Category approval does not open a gated brand inside it; brand approval does not open a restricted ASIN.
- **Some brands/categories are "not accepting applications"** at a given time — Seller Central will say so on the listing attempt. There is no invoice that overrides that state. **[Enforcement as practised]** (Seller-forum reports summarised in §2 sources.)

### 2.2 How to check, and what ungating requires

- **[Policy as written / Amazon workflow]** In Seller Central: Catalog → Add a Product → search the exact product/ASIN → if *"Listing limitations apply" / "Requires Approval"*, click through to Request Approval for *that* brand/category/product. The application shown in-account is authoritative for that gate.
- **[Enforcement as practised — the standard application text quoted across seller sources]** At least one purchase invoice:
  - from a **manufacturer or authorized distributor** (retail store invoices *"typically aren't accepted"* — Amazon staff reply 25 Mar 2026, quoted in Xcelerate, above);
  - dated within the last **180 days**;
  - showing a combined purchase of **at least 10 units** of the brand/category/product (higher minima — e.g. 100 units — reported for some toys/electronics/consumables in secondary guides; *treat the in-account application number as the only reliable figure*);
  - seller name and address **matching the Seller Central account exactly**;
  - supplier name and contact details on the invoice;
  - nothing redacted except pricing.
- **Letter of Authorisation (LOA):** for harder gates, an LOA *from the brand owner* (not merely a distributor), naming your business exactly as in Seller Central, explicitly permitting sale of the brand **on Amazon**. Secondary guides warn LOAs are rejected when they come from a distributor instead of the brand, don't mention Amazon, name a mismatched business, or post-date the invoices. No public Amazon LOA format was found — follow the in-account notice. (SellerSentry and Xcelerate, above; Cloverlight — Amazon Brand Approval: https://cloverlight.net/en/amazon-brand-approval)
- **Account preconditions reported for approvals:** active account, Account Health Rating ≥200, no unresolved IP complaints. (Third Party Report, above — secondary; verify in-account.)

### 2.3 Restricted for new sellers — practical posture

- There is **no single public Amazon list** of "restricted brands for new sellers" retrieved in this research. Gating is dynamic, per-account, per-ASIN, and often only discoverable by attempting to list in Seller Central. Any toolset feature that presents a static "gated brands list" as authoritative would be inventing certainty Amazon does not publish.
- New accounts face the same gates with less account history/trust, and Professional plan is required for some category applications and for advanced tools/APIs (see §4.1 fee table notes on the AU pricing page).
- Categories repeatedly flagged as approval/compliance-heavy in AU and global sources: Grocery & Gourmet Food, Beauty / Health & Personal Care, Dietary Supplements, Toys & Games (safety docs), Electronics (safety/hazmat), Collectibles/Fine Art. (Amazon AU Sell page category table, above.)

---

## 3. IP and restricted products on amazon.com.au specifically

### 3.1 Amazon AU restricted-products framework

- **[Policy as written]** Amazon AU Seller Central states, across its restricted-product pages: *"Products offered for sale on Amazon must comply with all laws and regulations and with Amazon's policies. The sale of illegal, unsafe, or other restricted products listed on these pages, including products available only by prescription, is strictly prohibited."* (Amazon AU Seller Forums / Restricted Products notice, quoting the policy: https://sellercentral.amazon.com.au/seller-forums/discussions/t/b3a77c3d-e581-48d6-9ad7-df1202cca9f8)
- The AU restricted-products index (linked from AU help pages) covers, among others: Alcohol, Animals, Art, Automotive, Cosmetics & Skin/Hair Care, Currency/Gift Cards, Dietary Supplements, Electronics, Explosives/Weapons, Food, Gambling, Hazardous & Dangerous Items, Human Parts, Laser Pointers (>1 mW / 303 lasers listed as prohibited in the AU sell-page summary), Lock-picking/theft devices, Offensive materials, Pesticides, Plants/Seeds, Recalled products, Australian media classification, Surveillance Equipment, Tobacco, and product-safety-specific bans (e.g. gel/liquid fuel fire pits — *"Amazon prohibits the sale of all liquid and gel burning fire pits and fireplaces globally"*; UVC sterilisers; toothpick crossbows; trampoline scooters/skateboards). Sources: Amazon AU — Sell page restricted list: https://sell.amazon.com.au/sell?initialSessionID=355-7387079-4739453&ld=ASXXSCTSEDirect ; Amazon AU — Gel and liquid fuel-burning fire pits: https://sellercentral.amazon.com.au/help/hub/reference/external/G5P5YMQXX9Y34NVU?mons_sel_locale=en_AU&pageName=AU%3ASC%3ATrim-help%2Fhub%2Freference%2Fexternal%2FGJURYE34T76PG5Y4 ; Amazon AU — Surveillance Equipment: https://sellercentral.amazon.com.au/gp/help/external/help.html?itemID=200164870&language=en_AU&ref=efph_200164870_cont_200164330&initialSessionID=357-6934356-3484960&ld=SDSGSGDirect&pageName=AU%3ASD%3ASOA-sell
- **Disease claims are a hard line:** supplements, consumables, cosmetics and topicals that make prohibited disease claims (*diagnose, cure, treat, prevent* etc.) in the listing *or on packaging* are prohibited on Amazon AU. (Amazon AU forum notice, above.)
- **Recalled products** are prohibited regardless of source or price. Check ACCC recalls before listing (see §3.2).

### 3.2 AU law overlay — ACCC, Product Safety, and specialist regulators

Amazon compliance does not replace AU law. The AU seller (including an importer) is the supplier for Australian Consumer Law (ACL) purposes.

| Area | AU requirement (summary) | Source |
|---|---|---|
| Mandatory safety & information standards | *"It is an offence to supply goods that do not comply with mandatory standards."* Standards can govern performance, composition, manufacture, design, construction, packaging and labelling; information standards compel warnings/labelling (e.g. cosmetics ingredient labelling, clothing care labelling). | ACCC Product Safety — Product safety standards and how to comply: https://www.productsafety.gov.au/business/understand-product-safety-rules/product-safety-standards-and-how-to-comply |
| Bans | Interim or permanent bans make supply/offer/manufacture/possession for supply unlawful. Lists are maintained by Product Safety Australia. | Product Safety Australia — Product safety in Australia (PDF): https://www.productsafety.gov.au/system/files/Product%20safety%20in%20Australia_0.pdf |
| Children's products | Mandatory standards include toys for children ≤36 months (AS/NZS ISO 8124.1 etc. + AS/NZS 62115 for electric toys), button/coin battery safety + information standards (secure compartments, warnings — mandatory since June 2022), cots, prams/strollers, children's nightwear flammability/labelling, child restraints, bicycle helmets, aquatic toys, baby dummies/walkers, etc. | Product Safety Australia — Toys ≤36 months mandatory standard: https://www.productsafety.gov.au/business/search-mandatory-standards/toys-for-children-up-to-and-including-36-months-of-age-mandatory-standard ; Mandatory standards search: https://www.productsafety.gov.au/business/search-mandatory-standards?f%5B0%5D=topic%3A10060&f%5B1%5D=topic%3A10104 |
| Electrical / wireless | Regulatory Compliance Mark (RCM) is mandatory for electrical and wireless/telecom products sold in AU; in-scope electrical equipment sits under the Electrical Equipment Safety System (EESS) with responsible-supplier registration; radiocomms/EMC under ACMA. An overseas plug, CE mark or US FCC approval is **not** RCM compliance. | Importing.com.au — Product Compliance & Labelling Rules for Imports into Australia (secondary summary of EESS/ACMA rules): https://www.importing.com.au/guides/product-compliance-labelling |
| Cosmetics | Cosmetic ingredient labelling information standard (INCI names, descending order); industrial-chemical introduction obligations under AICIS; any therapeutic claim (incl. primary sunscreen) moves the product into TGA territory requiring ARTG listing via an AU sponsor. | Importing.com.au, above; ACCC mandatory standards list (cosmetics ingredient labelling), via Product Safety search above |
| Food / supplements | Australia New Zealand Food Standards Code (FSANZ): ingredient lists, allergen declarations, Nutrition Information Panel, date marking, country-of-origin labelling; high-risk foods need DAFF import permits / BICON compliance. Supplements making therapeutic claims can become TGA therapeutic goods. Amazon AU separately bans disease claims (above). | Importing.com.au, above |
| General ACL duties | Do not supply unsafe goods; mandatory reporting of serious injury/illness/death associated with a product; comply with recalls; do not mislead (including about origin, warranty, or parallel-import status). | ACCC Product Safety, above |

**Design implication:** The compliance check is per-product, not per-category-label. A toy can simultaneously hit a toy standard, a magnet ban, and a button-battery standard. The toolset needs a "mandatory standard / ban / recall checked" gate keyed to Product Safety Australia, not a one-time category allowlist.

### 3.3 IP on Amazon — how complaints work

Amazon's Intellectual Property Policy for sellers:

- Rights owners (or Amazon) can report trademark, copyright, patent, and counterfeit infringement. Listings may be removed and a violation recorded on Account Health → Policy Compliance → Received Intellectual Property Complaints.
- Response paths are type-specific **[Policy as written]**:
  - *Never listed the product:* reply to the notification; Amazon investigates.
  - *Licensed / established relationship:* contact the rights owner and obtain a **retraction**; reinstatement follows a retraction.
  - *Trademark/counterfeit on product or packaging:* submit via Account Health *"an invoice or Order ID that demonstrates the authenticity of the product."*
  - *Trademark on detail page:* fix the page so it does not infringe, then appeal — or appeal with supporting docs (LOA, licence agreement).
  - *Patent:* reply with specific reasons, or a court order of non-infringement / invalidity.
  - *Copyright:* DMCA counter-notice with the prescribed contents (signature, identification of material/ASIN, statement under penalty of perjury, etc.).
  - *Multiple warnings:* submit list of ASINs plus at least one of invoices/order IDs, authorisation letter (*"cannot be a forwarded email"* in secondary summaries of the policy), or court order.
- Using a brand's name/logo in titles, bullets, images, backend terms or Store content in a way likely to cause confusion is trademark risk even if the underlying unit is genuine; truthful compatibility phrasing ("compatible with X") is treated differently from presenting the product *as* X. Detail-page and image copyright (copying a brand's photos/copy) is a separate infringement from selling the physical unit.

Source: Amazon — Intellectual Property Policy: https://sellercentral.amazon.com/help/hub/reference/external/G201361070?locale=ta-IN ; Amazon Seller Forums — Intellectual Property Complaints: How to Respond Effectively (Amazon staff post, 2026-07-24): https://sellercentral.amazon.com/seller-forums/discussions/t/51047a75-4a47-4bf9-aee9-317beac1f06c

### 3.4 Parallel / grey imports — AU law position

- **[AU law — ACCC]** ACCC defines: *"A parallel import is when a business sells a product that has been brought into Australia, but the business doesn't have the specific permission of the product's manufacturer to sell the product in Australia."* Parallel imports are *"sometimes called grey imports or direct imports."* The ACCC page treats them as a lawful selling model subject to normal business responsibilities — it does **not** declare them illegal. (ACCC — Selling parallel imports: https://www.accc.gov.au/business/selling-products-and-services/selling-parallel-imports)
- **[AU law — ACCC, seller duties]** *"Sellers of parallel imports have all the usual responsibilities, including: meeting consumers' basic rights known as consumer guarantees and giving consumers a repair, replacement or refund if there is a problem with the product; being truthful and accurate about the product and its pricing; making sure the product is safe."* The seller **cannot** deflect the consumer to the manufacturer/local distributor; a manufacturer's warranty *may not apply in Australia* to a parallel import, and local manufacturers/authorised sellers do not have to honour warranties/support for them if the warranty terms exclude them — but ACL consumer guarantees against the **seller** remain. (ACCC, above.)
- **[AU law — Trade Marks Act 1995 (Cth) s 122A]** The 2018 amendment replaced old s 123 with s 122A, broadening the parallel-import defence: use of a trade mark is not infringement where, after **reasonable inquiries**, a reasonable person would conclude the mark was applied by or with the consent of the registered owner, an authorised user, an associated entity, or a person with significant influence over the mark. Genuine (non-counterfeit) goods whose mark was applied with such consent are therefore generally defensible against a trade-mark infringement claim. Caveats in the case-law summaries: the defence can fail where the AU trade mark is owned by a genuinely independent AU distributor who did not apply/consent to the mark, and conditional-assignment structures have been used to that effect. (Rigby Cooke Lawyers — Parallel importing just got easier: https://www.rigbycooke.com.au/parallel-importing-just-got-easier/)
- **[Border Force]** Trade-mark owners can lodge a Notice of Objection with the Australian Border Force, under which ABF can seize imported goods that appear to infringe a registered AU trade mark — principally aimed at counterfeits. A parallel importer of genuine goods still faces seizure/delay risk and must be able to prove genuineness/consent. (Summarised in Rigby Cooke, above, and Lawpath — What Is Parallel Importing?: https://lawpath.com.au/blog/what-is-parallel-importing) *Ambiguity flagged:* ABF's own Notice of Objection page was not retrieved in this research; verify directly with ABF before designing an import workflow.
- **The gap that matters for the toolset:** AU law (s 122A + ACCC) answers *"can I legally sell this genuine unit in Australia?"* — often yes, with ACL duties. Amazon answers a different question — *"can you prove an authorised supply chain to our standard, and are you approved for this brand/category/ASIN?"* — often no for arbitrage stock. **Never present AU-law legality as Amazon listability.**

---

## 4. What an "Amazon AU Storefront" is operationally

### 4.1 Selling on amazon.com.au via Seller Central — plans and costs

Amazon AU's official pricing page (AUD, **excl. GST**):

> *"The Individual plan costs $0.99 (excl. GST) per unit sale. If you're only listing on Amazon.com.au, the Professional plan costs $49.95 (excl. GST) per month, when you have active listings, no matter how many units you sell."*

The same page positions Individual for *"fewer than 50 items a month"* and Professional for sellers who want to advertise, qualify for top placement on detail pages, use advanced tools *"like APIs and reports"*, and sell in restricted categories.

Source: Amazon AU — Pricing: https://sell.amazon.com.au/pricing

Operational notes:

- Registration requires identity verification, bank account, credit card and tax details (standard Seller Central onboarding; AU sell page). Seller Central is the operating console for listings, inventory, orders, Account Health and cases.
- **Professional is effectively mandatory for this programme:** SP-API access, advertising, Brand Store and many category applications all presuppose it (see §§4.3–4.4).
- You can change/cancel plan at any time per the pricing page; Professional is charged in months with active listings.

### 4.2 Listing products ≠ having a Store

- **Listing:** any approved seller can add offers on existing catalogue ASINs (subject to gates) or create new ASINs (subject to catalogue/IP rules). The product detail page is Amazon's shared catalogue page — an individual reseller does not own or control its copy/images, and must not edit it into infringement (see §3.3).
- **Amazon Store (Brand Store):** a free, multi-page, brand-owned shopping destination inside Amazon (*amazon.com.au/yourbrand*), built with Store Builder (templates, rich media, curated product grids). It showcases **your brand's** catalogue and story. It is a marketing/discovery surface, not a checkout or a seller account, and it does not confer any right to sell gated brands.

### 4.3 Amazon Stores — who can create one

Amazon AU's own learn page:

> *"Once you create a seller account and enrol in Amazon Brand Registry, you can build a store…"* using Stores, with *"your own Amazon.com.au web address to use in marketing campaigns (amazon.com.au/yourbrand)."*

Brand Registry enrolment requirements on the same AU page:

> - *"An Amazon seller account"*
> - *"An active registered trademark in the country where you want to enrol"* — in Australia, *"Trademark registration number with IP Australia"*
> - *"Your brand name or logo displayed prominently on your products and packaging."*

Source: Amazon AU — Learn how to build an online store with Amazon: https://sell.amazon.com.au/learn/online-store

Amazon's global Sell blog states the full seller-side checklist as: (1) Professional selling account, (2) enrol in Brand Registry, (3) register for Amazon Ads; then Seller Central → Stores → Manage Stores → Create Brand Store. It also notes the trademark may be **pending or registered** for Registry enrolment on that page — wording that differs from the AU learn page's "active registered trademark." *Ambiguity flagged:* AU page says registered; global pages say pending-or-registered in some cases. Treat **registered AU trade mark (IP Australia)** as the safe planning assumption for AU until Amazon confirms a pending application suffices for the AU store in-account.

Source: Amazon — Creating an Amazon storefront (Brand Store): https://sell.amazon.com/blog/amazon-storefront ; corroboration on free cost / no ad spend required: Amazon Ads summary in AMZBase — How to Start an Amazon Storefront: https://amzbase.com/guides/how-to-start-amazon-storefront/

**Also distinguish:** the **Amazon Influencer Program storefront** is a different programme (creator affiliate storefront, social-media eligibility) — not a seller Brand Store, and not a route for a seller to merchandise its own inventory as a brand. Do not conflate them in product naming or UI.

**Design implication:** If the toolset's user is reselling *other* brands, a feature called "create your Amazon AU Storefront" is undeliverable as a Brand Store. Deliverable surfaces are: Seller Central listings/offers, pricing, inventory, FBA shipments, and (only if the user later owns a trade-marked brand) a Brand Store for *that* brand.

### 4.4 FBA Australia — availability and requirements

- **[Policy as written]** FBA is available on amazon.com.au: sellers send stock to Amazon fulfilment centres; Amazon picks, packs, delivers, and handles customer service/returns for FBA orders; fees are per-unit fulfilment + monthly storage (see §5.3). The AU pricing page notes reduced fees for items priced under $13 in selected categories, effective fee reductions from **10 June 2026** for select FBA/MCF fees, and FBA size/weight limits — notably: *"Products that are larger than 116 cm x 116 cm x 102 cm or that weigh more than 23 kg are prohibited from Fulfilment by Amazon"* (with narrow TV/monitor exceptions and an invitation-only pilot for large oversize). (Amazon AU Pricing: https://sell.amazon.com.au/pricing)
- FBA has its **own prohibited-products list** in Seller Central (separate from store restricted products) — check both before inbounding. Expired/near-expiry, hazmat/dangerous goods, temperature-sensitive and regulated goods have FBA-specific rules and prep/labelling requirements.
- **[Enforcement as practised]** Resellers (non-brand-owners) must label units with Amazon barcodes rather than relying on manufacturer barcodes / commingled stock; secondary 2026 guides report commingling ended 31 Mar 2026 in the US. *Ambiguity flagged:* AU-specific effective date not verified on a public Amazon AU page in this research — verify in Seller Central AU before building prep workflows. (Modern Enterprise Report — Private Label vs Wholesale vs Arbitrage: https://modernenterprisereport.com/blog/amazon-fba-sourcing-models/)
- FBA does not transfer compliance liability: inauthentic, recalled or non-compliant FBA inventory can be disposed of at the seller's expense under the Anti-Counterfeiting Policy (see §1.2).

### 4.5 SP-API — what it is, who can register, what it exposes, approval

**What it is:** The Selling Partner API is Amazon's REST API for sellers/vendors — the sanctioned programmatic surface over listings, catalogue, pricing, inventory, orders, reports, feeds, finances and fulfilment. Access is controlled by **roles**: *"Roles are the mechanism by which the Selling Partner API (SP-API) determines whether a developer or application has access to an operation or resource"*; you *"request them through your developer profile."* (Amazon Developer Docs — Selling Partner API Roles: https://developer-docs.amazon/sp-api/docs/roles-in-the-selling-partner-api)

**Roles relevant to this toolset** (from Amazon's roles doc):

| Role | What it unlocks (examples from Amazon's doc) |
|---|---|
| Product Listing | *"access to operations that create and manage product listings"*; Catalog Items `getCatalogItem`; Listings Items read/patch (price, attributes, quantity via Listings/Feeds); product-catalog reports/feeds; Product Fees `getMyFeesEstimateForSKU` |
| Pricing | Product Pricing `getPricing` (your offers, competitive/Featured Offer pricing data); pricing reports/feeds; automated pricing operations |
| Inventory and Order Tracking | Orders, inventory, sales metrics (non-PII) |
| Amazon Fulfillment | FBA / AFN operations — FBA inventory, inbound shipments, fulfilment reports |
| Finance and Accounting | Finances / transactions, fees and payouts |
| Brand Analytics | Brand Registry brands only — not available to a non-brand reseller for other brands |
| Restricted roles (e.g. Direct-to-Consumer Shipping, Tax Invoicing) | Involve PII / sensitive data — heavy extra review; **do not request unless a feature truly needs buyer PII** |

**Who can register / private developer path:**

- A **private developer** builds apps *"that integrate my own company with Amazon Services APIs"* — apps are available only to your organisation and are **self-authorised** (you authorise your own app against your own seller account). This is the correct path for a single-seller toolset. A **public developer** (apps for other sellers) faces listing, broader review and ongoing compliance obligations — a different programme, not a shortcut.
- Registration now runs through the **Solution Provider Portal (SPP)**: create SPP account → verify identity → complete Developer Profile (contact info, Data Access = Private Developer, roles requested, use cases, security controls) → accept the Solution Provider Portal Agreement, Acceptable Use Policy and Data Protection Policy → Register → Amazon review.
- Amazon's own onboarding doc states review timing: *"Standard (non-restricted) roles: … typically takes one to two weeks to complete. Restricted roles: … a three-stage review process: Business review… Security review… Technical review (meet with an Amazon solution architect…)"* and instructs applicants to respond to follow-ups promptly. (Amazon Developer Docs — Step 3: Create a Developer Profile: https://developer-docs.amazon/sp-api/docs/onboarding-step-3-create-a-developer-profile)
- Secondary current guides report: a **Professional selling plan is required** (Individual accounts are not eligible for private seller apps), and identity verification in SPP is now a prerequisite step. (Databaaba — Amazon SP API Access for Your Own Seller Account: https://www.databaaba.com/blog/amazon-sp-api-access/ — secondary; the Professional-plan requirement is also consistent with the AU pricing page positioning APIs as a Professional feature.)
- Private *vendor* registration follows the analogous Vendor Central path. (Amazon Developer Docs — Register as a Private SP-API Vendor: https://developer-docs.amazon/sp-api/docs/register-as-a-private-vendor)
- While awaiting profile approval, a sandbox application can be registered/tested with static responses (per Amazon onboarding doc, above).
- Auth model: Login with Amazon (LWA) OAuth 2.0 refresh-token flow per authorising seller; each app + role set is fixed at authorisation — adding a role requires profile approval + re-authorisation. AWS SigV4 signing is no longer required for SP-API calls per current developer docs summaries. *Verify against the live developer docs at build time — this area changes often.*

**Hard limits for design:**

- SP-API can create/patch listings and prices **only for ASINs/categories/brands the account is already approved to sell**. The API does not bypass gating, IP complaints or restricted-product rules; a successful `patchListingsItem` call is not evidence of compliance.
- Requesting PII/restricted roles "just in case" materially slows approval and expands Data Protection Policy obligations (encryption, retention, deletion, incident handling). Minimum-role design is a compliance feature.
- Never build features that require a seller to share their Seller Central password, or that automate the Seller Central web UI — SP-API + SPP is the supported path.

---

## 5. Account-health realities, appeals, and fees

### 5.1 What gets new arbitrage sellers suspended / deactivated

**[Enforcement as practised, consistent across appeal guides and Amazon's own policy pages]**

1. **Inauthentic / authenticity complaints** with only retail receipts to answer them (§1.3) — the #1 arbitrage-specific risk.
2. **IP complaints** (trademark/counterfeit on product, trademark/copyright on detail page, patent) — repeated warnings compound on Account Health; acknowledging vs disputing incorrectly can lock in a violation record (violations remain ~180 days per Amazon forum guidance).
3. **Brand/category gating breaches** — listing gated stock without approval, or listing after an application is closed/denied.
4. **Restricted / unsafe / recalled products**, disease claims, and AU mandatory-standard failures (§3).
5. **Condition complaints** — "used sold as new", damaged/opened clearance stock sold as New.
6. **Dropshipping policy breaches** — retailer-to-customer shipping, third-party paperwork in the box (§1.4).
7. **Performance metrics** — Order Defect Rate, late shipment, pre-fulfilment cancellation, valid tracking breaches of Amazon's published targets.
8. **Code of Conduct / §3 triggers** — multiple/related accounts without a legitimate business need, review manipulation, forged or edited documents. **Submitting an edited/fabricated invoice is treated as deceptive activity and can convert a recoverable authenticity case into permanent closure with funds withheld** — the Anti-Counterfeiting Policy itself warns edited (beyond pricing) or misleading documents are a violation (§1.2).
9. **Account Health Rating (AHR):** a 0–1,000 score; new sellers start at 200; 200–1,000 Healthy, 100–199 At Risk, 0–99 Unhealthy in secondary summaries of Amazon's AHR FAQ; a critical violation can drop AHR to 0 with a short grace window to address it before deactivation. *Verify thresholds in-account — AHR mechanics are Amazon help-page content behind login.* (Rahana Islam — Amazon Seller Account Suspended guide, summarising Amazon AHR pages: https://rahanaislam.com/amazon-seller-account-suspended/)

### 5.2 Appeal mechanics — Plan of Action (POA)

- Appeals run through **Seller Central → Performance → Account Health**: listing-level issues via Product Policy Compliance for the specific ASIN/violation; account deactivation via "Reactivate your account" for the specific notice. Generic Seller Support tickets are not the appeal channel for authenticity/IP violations.
- Amazon's expected POA structure **[Amazon guidance as summarised across its help/forum material and appeal guides]** has three parts:
  1. **Root cause** — the systemic reason it happened (not "Amazon made a mistake" unless you are formally disputing with evidence);
  2. **Corrective actions already taken** — past tense, dated: listings removed, stock quarantined/removed from FBA, buyers refunded, supplier dropped;
  3. **Preventive measures** — the durable system change: pre-purchase gate checks, invoice standards, compliance checks, staff/process controls.
- Dispute vs appeal are different: if the complaint is factually wrong (never listed it, licensed, genuine with proof), dispute with the type-specific evidence in §3.3 (retraction, invoices, LOA, counter-notice). If it happened, acknowledge, fix, and POA. Mixing the two weakens both.
- Deactivation authority is the Business Solutions Agreement's term/termination clause ("Section 3" in seller shorthand); Amazon may withhold funds and, for deceptive/fraudulent/illegal activity, may limit what it discloses about the reason. Secondary guides report an appeal window commonly stated in the notice (often 90 days for deactivations) and an initial response expectation of ~2 days — *both are notice-specific; the notice in-account governs.*
- Sources: ZevGeeks — Account Deactivated (Section 3): https://support.zevgeeks.com/help/amazon/account-deactivated-section-3 ; Apex Applications — Amazon Suspension Appeal / Plan of Action (citing Amazon US help pages + BSA): https://www.apexapplications.io/blog/amazon-suspended-what-to-do

### 5.3 Fee schedule — amazon.com.au (official page)

**All figures AUD, excl. GST, from Amazon AU Pricing — https://sell.amazon.com.au/pricing — retrieved 2026-12-29. Amazon may change them; re-check before pricing any product.**

**Selling plans**

| Plan | Cost (excl. GST) | Notes (per Amazon) |
|---|---|---|
| Individual | $0.99 per unit sold | Plus selling fees; positioned for <50 items/month |
| Professional | $49.95 per month | Charged when you have active listings; no per-item plan fee |

**Referral fees** — *"Amazon deducts the applicable referral fee percentage calculated on the total sales price. The total sales price is the total amount paid by the buyer, including delivery and any gift wrapping charges. There is no minimum or maximum referral fee."* Most categories 6%–15%. Selected categories from the official table:

| Category | Referral fee |
|---|---|
| Alcoholic Beverages | 10% |
| Automotive and Powersports | 10.5% |
| Baby Products | 8% (≤$20) / 11% (>$20) |
| Beauty, Health and Personal Care | 8% (≤$20) / 13% (>$20) |
| Clothing & Accessories | 10% (≤$20) / 13% (>$20) |
| Computers | 8% on portion ≤$150 / 6% above |
| Consumer Electronics | 8% |
| Electronics Accessories | 13.5% |
| Grocery and Gourmet | 8% (≤$20) / 10% (>$20) |
| Home and Kitchen | 13% |
| Home and Kitchen Appliances | 8% |
| Jewellery | 15% on portion ≤$200 / 5% above |
| Media — Books, DVD, Music, Software, Video | 15% |
| Pet Products | 10% (≤$20) / 13% (>$20) |
| Shoes, Handbags & Sunglasses | 14% on portion ≤$50 / 10% above |
| Sports and Outdoors | 13% on portion ≤$200 / 12% above |
| Toys & Games | 12% |
| Video Game Consoles | 6% |
| Video Games and Gaming Accessories | 9% |
| Everything Else | 15% |

**Closing fees:** Professional — no fixed closing fee. Individual — $0.99/item (the per-item plan fee above). **All sellers:** $1.00 per media item sold (Books, DVD, Music, Software, Video, Video Games & Accessories, Video Game Consoles).

**FBA AU fulfilment fees (per unit, excl. GST)** — flat fee by size tier + shipping weight (greater of unit/dimensional weight for parcels/oversize; dimensional weight = L×W×H cm ÷ 4,000), with lower columns for items priced <$13 and for $13–<$20 in selected categories. Illustrative points from the official tables (full matrix on the pricing page — do not price from these examples alone):

- Small envelope (≤20×15×1 cm, ≤75 g): $3.64 (<$13) / $4.55 (≥$13)
- Standard envelope (≤33×23×2.5 cm, ≤475 g): from $3.67–$5.61 depending on weight band and price column
- Parcel (≤45×34×20 cm, ≤12 kg): e.g. 501–1,000 g examples range ~$8.95–$10.19 by price/category column; worked examples on the page: 560 g Home & Kitchen item at $10.99 → $4.36; 800 g Consumer Electronics item at $45.00 → $7.24 (parcel 501–1,000 g column as shown in Amazon's examples)
- Oversize tiers run from ~$5.33 (small oversize, lightest band, <$13 column) to $89.09+ (extra-large pilot)

Fee per unit *"includes picking and packing your orders, shipping and handling, customer service, and product returns"* (envelope table note, pricing page).

**FBA monthly storage (per m³/month, excl. GST):** Standard — $37.00 (Jan–Sep) / $51.80 (Oct–Dec); Oversize — $34.20 (Jan–Sep) / $48.00 (Oct–Dec). **Aged inventory surcharge** (separate, from 271 days): $155/m³ (271–300 days) rising to $370/m³ or $0.12/unit, whichever greater (366+ days), assessed on the 15th of the month.

**Refund/other:** secondary summaries of the AU schedule report Amazon retains 20% of the referral fee (capped) as a refund administration fee — *not confirmed on the pricing-page text retrieved here; verify in Seller Central fee pages before modelling returns.*

Corroborating secondary fee breakdowns (all citing sell.amazon.com.au/pricing): Ceilr — Amazon Australia Seller Fees 2026: https://ceilr.com/amazon-australia-seller-fees ; Epic Tax — Amazon FBA Australia Fees: https://www.epictax.com.au/resources/articles/amazon-fba-australia-fees

---

## 6. Hard compliance lines for the toolset

The toolset must **never** help do any of the following — these are build-time blocks, not warnings:

1. **Never create, edit, complete, "fix", template-fill or fabricate an invoice, LOA, licence, test report, certificate or supplier document.** Only pricing may be redacted on a genuine document (Amazon Anti-Counterfeiting Policy). No invoice generators. No back-dating. No renaming a retail receipt to look like a wholesale invoice.
2. **Never list, or automate listing/repricing of, an ASIN the account is not currently approved for** — gated brand, gated category, restricted ASIN, or "applications not accepted" — and never treat a successful SP-API call as approval.
3. **Never facilitate retail-to-customer dropshipping:** buying from another retailer (including Amazon itself) and having that retailer ship to the Amazon customer, or shipping with any third party's name/paperwork in or on the parcel.
4. **Never sell counterfeit, replica, "inspired-by", or unverifiable-origin goods;** never copy a brand's images, copy, logos or A+ content into a listing; never use a brand's trade mark other than truthfully to describe the genuine article / truthful compatibility.
5. **Never list prohibited, recalled, banned or mandatory-standard-non-compliant products on amazon.com.au** — including disease-claim supplements/cosmetics, prescription-only goods, banned product-safety items, and electrical goods without RCM/EESS compliance. No "list it and see" mode.
6. **Never misstate condition** (used/opened/damaged/shelf-worn as New), origin, warranty status, or parallel-import status; AU parallel-import listings must carry the seller's own ACL consumer-guarantee responsibility and must not imply a manufacturer AU warranty that does not apply.
7. **Never automate around Amazon's systems:** no Seller Central scraping / UI automation as a substitute for SP-API, no credential sharing/password collection, no multiple/related-account creation to evade enforcement, no review manipulation (incentivised reviews, review requests that violate policy, feedback gating), no price practices that violate Amazon's pricing policies or AU competition law (e.g. resale price maintenance is the *supplier's* offence under ACCC rules — the toolset must not enforce minimum resale prices for a brand either).
8. **Never request SP-API restricted/PII roles by default,** and never store buyer PII the feature does not strictly need. Minimum roles, minimum data, DPP-compliant retention/deletion.
9. **Never present AU-law legality as Amazon approval,** a secondary "gated brands" list as authoritative, or a fee estimate as current without a live check against the official pricing page / Product Fees API.
10. **Never submit an appeal/POA containing statements the seller cannot evidence,** and never auto-submit appeals without human review of root cause and documents — a false statement to Amazon is itself a Code of Conduct risk.
11. **Never help evade Border Force, biosecurity (DAFF/BICON), TGA, AICIS or ACMA requirements** for imported stock, and never import stock for FBA that FBA prohibits.

---

## 7. Ambiguities / unresolved from public sources

1. **Amazon's full invoice-requirements help page is login-gated.** The 180-day (gating) vs 365-day (authenticity appeal) distinction and quantity minima (10 vs 100 units for some categories) come from secondary sources quoting the in-account application text and Amazon forum staff. The programme must verify the exact text inside its own Seller Central account before encoding thresholds — and encode them as configurable, per-gate values, not constants.
2. **Brand Registry trademark bar for AU:** AU learn page says "active registered trademark" (IP Australia number); global pages say pending-or-registered in some cases. Unresolved for AU pending applications.
3. **No public, authoritative gated-brands list exists** in the sources found. Gating status is per-account/per-ASIN and dynamic.
4. **2026 reseller changes reported secondarily** (Brand Registry reseller role for new ASIN creation from 1 Jun 2026; end of commingling / mandatory Amazon barcodes for resellers from 31 Mar 2026; manufacturer-packed bundles) were US-reported; AU effective dates/status not verified on public Amazon AU pages.
5. **Refund administration fee** on AU (20% of referral fee, capped) — reported by secondary fee guides, not confirmed in the pricing-page text retrieved.
6. **ABF Notice of Objection mechanics** were summarised via law-firm/Lawpath pages; ABF's own page was not retrieved.
7. **SP-API pricing/eligibility changes** are a moving target (a previously announced annual developer fee / per-call pricing was reported withdrawn in 2026 by secondary sources). No fee for SP-API is asserted in this document; check SPP terms at registration.
8. **AHR thresholds/grace periods** are described in Amazon help behind login; secondary summaries were used and labelled.

---

## Sources

### Amazon — primary
- Amazon — Anti-Counterfeiting Policy (Seller Central): https://sellercentral.amazon.com/help/hub/reference/external/G201165970?locale=ko-KR
- Amazon — Intellectual Property Policy (Seller Central): https://sellercentral.amazon.com/help/hub/reference/external/G201361070?locale=ta-IN
- Amazon — Drop Shipping Policy (Seller Central): https://sellercentral.amazon.com/help/hub/reference/external/G201808410
- Amazon AU — Pricing (plans, referral fees, FBA fulfilment/storage/aged surcharges): https://sell.amazon.com.au/pricing
- Amazon AU — Learn how to build an online store with Amazon (Brand Registry + Stores, AU): https://sell.amazon.com.au/learn/online-store
- Amazon AU — Sell page (category openness, restricted categories/products list): https://sell.amazon.com.au/sell?initialSessionID=355-7387079-4739453&ld=ASXXSCTSEDirect
- Amazon — Creating an Amazon storefront (Brand Store) (Sell blog): https://sell.amazon.com/blog/amazon-storefront
- Amazon AU Seller Central — Gel and liquid fuel-burning fire pits policy: https://sellercentral.amazon.com.au/help/hub/reference/external/G5P5YMQXX9Y34NVU?mons_sel_locale=en_AU&pageName=AU%3ASC%3ATrim-help%2Fhub%2Freference%2Fexternal%2FGJURYE34T76PG5Y4
- Amazon AU Seller Central — Surveillance Equipment policy: https://sellercentral.amazon.com.au/gp/help/external/help.html?itemID=200164870&language=en_AU&ref=efph_200164870_cont_200164330&initialSessionID=357-6934356-3484960&ld=SDSGSGDirect&pageName=AU%3ASD%3ASOA-sell
- Amazon AU Seller Forums — Restricted Products notice: https://sellercentral.amazon.com.au/seller-forums/discussions/t/b3a77c3d-e581-48d6-9ad7-df1202cca9f8
- Amazon Seller Forums — Intellectual Property Complaints: How to Respond Effectively: https://sellercentral.amazon.com/seller-forums/discussions/t/51047a75-4a47-4bf9-aee9-317beac1f06c
- Amazon Developer Docs — Selling Partner API Roles: https://developer-docs.amazon/sp-api/docs/roles-in-the-selling-partner-api
- Amazon Developer Docs — Step 3: Create a Developer Profile (review timelines, restricted-role 3-stage review): https://developer-docs.amazon/sp-api/docs/onboarding-step-3-create-a-developer-profile
- Amazon Developer Docs — Register as a Private SP-API Vendor: https://developer-docs.amazon/sp-api/docs/register-as-a-private-vendor

### Australian government / law — primary and law-firm summaries
- ACCC — Selling parallel imports: https://www.accc.gov.au/business/selling-products-and-services/selling-parallel-imports
- ACCC Product Safety — Product safety standards and how to comply: https://www.productsafety.gov.au/business/understand-product-safety-rules/product-safety-standards-and-how-to-comply
- Product Safety Australia — Search mandatory standards: https://www.productsafety.gov.au/business/search-mandatory-standards?f%5B0%5D=topic%3A10060&f%5B1%5D=topic%3A10104
- Product Safety Australia — Toys for children up to and including 36 months mandatory standard: https://www.productsafety.gov.au/business/search-mandatory-standards/toys-for-children-up-to-and-including-36-months-of-age-mandatory-standard
- Product Safety Australia — Product safety in Australia (PDF): https://www.productsafety.gov.au/system/files/Product%20safety%20in%20Australia_0.pdf
- Rigby Cooke Lawyers — Parallel importing just got easier (Trade Marks Act s 122A): https://www.rigbycooke.com.au/parallel-importing-just-got-easier/
- Lawpath — What Is Parallel Importing?: https://lawpath.com.au/blog/what-is-parallel-importing

### Secondary (labelled as such in text — used for enforcement practice, appeal mechanics, and login-gated page summaries)
- Third Party Report — Retail arbitrage on Amazon: https://thirdpartyreport.com/guides/launch-and-grow/retail-arbitrage/
- AMZBase — Amazon Arbitrage Explained: https://amzbase.com/guides/amazon-arbitrage-guide/
- AMZBase — How to Start an Amazon Storefront: https://amzbase.com/guides/how-to-start-amazon-storefront/
- Xcelerate — Amazon Brand Approval and Ungating Explained: https://xceleratebrands.com/blogs/amazon-brand-approval-gating-and-ungating-how-to-get-approved-to-sell
- SellerSentry — Amazon Brand Gating: Registry Enrollment Is Not the Gate: https://sellersentryhq.com/blog/2026-11-17-amazon-brand-gating-ungating-evidence/index.html
- Cloverlight — Amazon Brand Approval Service & Ungating Help: https://cloverlight.net/en/amazon-brand-approval
- ZevGeeks — Amazon Inauthentic Complaint: https://support.zevgeeks.com/help/amazon/inauthentic-complaint
- ZevGeeks — Amazon Account Deactivated (Section 3): https://support.zevgeeks.com/help/amazon/account-deactivated-section-3
- AMZ Sellers Attorney — Amazon Invoice Requirements: https://www.amazonsellers.attorney/blog/amazon-invoice-requirements-2025-avoid-inauthentic-suspensions
- Apex Applications — Amazon Suspension Appeal: How to Write a Plan of Action: https://www.apexapplications.io/blog/amazon-suspended-what-to-do
- Databaaba — Amazon SP API Access for Your Own Seller Account: https://www.databaaba.com/blog/amazon-sp-api-access/
- Ceilr — Amazon Australia Seller Fees 2026: https://ceilr.com/amazon-australia-seller-fees
- Epic Tax — Amazon FBA Australia Fees and GST: https://www.epictax.com.au/resources/articles/amazon-fba-australia-fees
- Importing.com.au — Product Compliance & Labelling Rules for Imports into Australia: https://www.importing.com.au/guides/product-compliance-labelling
- Modern Enterprise Report — Private Label vs Wholesale vs Arbitrage: https://modernenterprisereport.com/blog/amazon-fba-sourcing-models/

---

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
