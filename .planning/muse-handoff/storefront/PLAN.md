# Hand-authored plan — Cosmo Storefront Toolset (monetisation domains)

Goal: a complete Storefront Toolset in Cosmo's logic for the reselling flow — scope proven sellers (Alibaba + related sourcing sites, Amazon US) → repost onto an Amazon AU storefront → tag and manage items → realistic upselling. Deep research first, then build. All programming directly in the Texas project directory /home/administrator/src/repos/Cosmo (Cosmo design law: Rust-bulk logic, Phoenix/Elixir host, SKILL.json XML-tagged, continuums). Tracking: Pure Plane (Cosmo project; parent issue + one sub-issue per wave). Questions take defaults; Decisions via HTIL cards. Merge: review continuum toward 5/5, findings to the originating session, score recorded, merge on all-green CI (Ove 2026-12-29 06:29/06:31).

- W1 Deep research — sourcing economics (Alibaba/1688: MOQs, Trade Assurance, freight, QC), Amazon US→AU arbitrage (price gaps, referral/FBA fees, GST/import, FX), Amazon rules as they actually stand (seller policies, brand gating, IP/restricted products, what a "Storefront" is operationally vs Seller Central + Store pages), tooling landscape (Keepa, Jungle Scout, Helium 10, SellerAmp, Tactical Arbitrage), realistic upsell mechanics (bundles, variations, coupons, Subscribe & Save). Deliverable: RESEARCH.md, sourced, with the compliance lines drawn plainly (no counterfeit/IP-evasion tactics — legitimate arbitrage only).
- W2 Toolset design — domains mapped into Cosmo: scope/candidate pipeline, margin engine, listing composer, tag taxonomy, upsell planner; host surface (tools + Rust crates), Databend ledger data model. Deliverable: DESIGN.md; Plane sub-issues refined from it.
- W3 Build: scoping + margin engine (Rust crate + host wiring).
- W4 Build: listing composer + reposting workflow + tagging. SP-API boundary named honestly: live posting needs Ove's seller credentials — build to the boundary; the credential step is his when reached (Decision card, not a question).
- W5 Build: upsell planner (bundles/variations/offers) with margin guards from W1's numbers.
- W6 Integration & gates — leverage pass (qua_gates_run + roster receipts), conformance, end-to-end dry run on paper data (no live selling in this programme).
- W7 Verification & close — full gates, docs, .planning write-back, programme close.

Tree discipline: W1–W2 need no Cosmo tree. W3+ code only in the Texas Cosmo checkout, behind the in-flight logic landing and the queued omp-sandbox removal + .wt/.receipts reconcile; fresh Realm PASS per workspace resumption before coding.
