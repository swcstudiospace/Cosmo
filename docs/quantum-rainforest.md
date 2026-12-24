# Quantum Rainforest — the meta-framework

> ## Status: specified, not yet served
>
> **Cosmo consumes zero Quantum Rainforest content today.** The
> bundle described below is specified and built in the source repo,
> but it has **not landed** in this host: there is no
> `quantum-rainforest` pack in `cosmo_host/priv/skills/`, no QR
> entries in the skills manifest, and nothing QR is reachable
> through the connector's `skill_read`. Landing is owned by the
> cosmo-superlean-deepening programme's Wave 5, which was
> `pending` in that programme's state file when this document was
> written (2026-12-24). This page documents the specification and
> the landing path — it does not describe a live feature.

![Quantum Rainforest 21-level layer render — SPECIFICATION RENDER, not a live feature: 21 stacked levels from Level 01 (Seeds · Quantum Genesis) at the roots to Level 21 (Applied Scientific Programming) at the canopy, beside the specified bundle facts and the landing path](assets/quantum-rainforest-levels.png)

*21-level rainforest layer render — a specification render of the design described above; it depicts the specification only and does not claim the bundle is live. SVG source: [assets/quantum-rainforest-levels.svg](assets/quantum-rainforest-levels.svg).*

![Nested XML-tagged JSON anatomy: an exploded SKILL.json (schema_version, id, name, pack, description, body with XML-tagged sections, provenance) with the manifest, the serving path through skill_read, and the build discipline](assets/quantum-rainforest-skill-anatomy.png)

*Nested XML-tagged JSON anatomy. SVG source: [assets/quantum-rainforest-skill-anatomy.svg](assets/quantum-rainforest-skill-anatomy.svg).*

## What Quantum Rainforest is

Quantum Rainforest is a 21-level cognitive framework — the
meta-framework for **CognitiveOS** — designed so that the full
specification is available to the Super Intelligence as structured
information: JSON with XML-tagged sections, carried as skill data
on the same serving path as every other skill. More levels means
more XML tags, and more powerful logic writable into Cosmo.

Its source of truth is **not** this repo. It is the supercompute
foundations repo — see [Supercompute integration](supercompute-integration.md).

## What exists in this host today

An Elixir **implementation** of CognitiveOS concepts exists in the
host: `CosmoHost.CognitiveOS` with modules `canonical`, `kernel`,
`runtime`, `store` and `tables` under
`cosmo_host/lib/cosmo_host/cognitiveos/`. That is code. It is not
the Quantum Rainforest spec-as-data, it does not serve the 21
levels, and it must not be mistaken for the bundle.

## The specified bundle

From the source programme's verified bundle inventory (measured
2026-12-24 in the supercompute foundations-upgrade record):

| Fact | Value |
|---|---|
| Pack name | `quantum-rainforest` |
| Content | 176 files: 25 `SKILL.json` + 151 verbatim companion files (177 files on disk including `BUNDLE-MANIFEST.json` itself) |
| Skills | `qr-cognitiveos`, `qr-etd`, `qr-level-01-seeds-quantum-genesis` … `qr-level-21-applied-scientific-programming`, plus foundations/tag-registry entries |
| Carry version (bundle preview) | `bundle-preview-1.0.0` |
| Format | One `SKILL.json` per skill directory; companion JSON files carried verbatim; each entry sha256-recorded in the bundle manifest |
| Verification (at build) | 25/25 deep-compare, 151/151 byte-identical, per the bundle's own report |

ETD — Engineering Time Diverted — is modelled first-class in the
foundations as part of this meta-framework (the source repo's
`000_foundations/meta/etd.json`, with a 199-tag registry in
`meta/tag-registry.json`).

## The landing path (specified)

1. The bundle drops into
   `cosmo_host/priv/skills/quantum-rainforest/<name>/SKILL.json`
   in this repo.
2. The landing seat regenerates `cosmo_host/priv/skills/manifest.json`
   with `mix skills.build --force` — the intentional-recount form,
   required because dropping in the new pack changes the recorded
   count and plain `mix skills.build` refuses a count disagreement
   (see [Skills system](skills-system.md)). The manifest is never
   hand-edited.
3. `skill_read` then serves each level's spec as JSON with
   XML-tagged body sections, sha256-verified against the manifest.

One recorded caveat from the bundle's report: at bundle-build time,
`CosmoHost.Skills` invocation recording covered only the packs
`core`/`redteam`/`prime-agent`/`commands`, so QR reads would serve
correctly but not be invocation-tracked until that pack list is
extended. Whether that still holds is for the landing wave to
verify and record.

## When this page changes

When the landing lands, this page is rewritten against the landing
receipt: the pack present in the tree, the manifest count including
the QR entries, and the version consumed recorded in the landing
programme's phase record. Until then, the status box at the top of
this page is the accurate description of the system.
