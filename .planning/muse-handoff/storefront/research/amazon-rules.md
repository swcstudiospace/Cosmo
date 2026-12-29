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
