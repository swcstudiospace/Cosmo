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
