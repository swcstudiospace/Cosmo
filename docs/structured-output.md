# Structured output

> ## Status: specified and in build — not live yet
>
> Cosmo's design law includes a hook that makes **every output
> structured JSON, XML-tagged**. That universal structured-output
> hook is specified and **in build** in the
> cosmo-superlean-deepening programme's Wave 4 ("structured-output
> hook — every output structured JSON + XML-tagged across the tool
> surface; xmerl non-ASCII structurer crash fixed"). When this
> document was written (2026-12-24), that programme's state file
> recorded Wave 4 as `running` — **not landed**. This page names
> the pending state plainly; it does not describe a live feature.
> When Wave 4 lands, this page is rewritten against its landing
> receipt and the code.

> Visual documentation planned: none assigned to this document in
> the visual wave list.

## What exists today

No dedicated output-structurer module exists in the host yet — at
census (2026-12-24), a grep of `cosmo_host/lib` for an
output-structuring hook found none. No receipt for this absence
claim is included in this PR — treat it as unverified from the PR
alone and re-check with a grep of `cosmo_host/lib` before relying
on it. The adjacent pieces that do exist:

| Piece | Where | What it does today |
|---|---|---|
| `:xmerl` parsing in dispatch | `CosmoHost.Dispatch` | XML handling for the dispatch seam: prompt structuring, event envelopes, canonical prompt hash — Elixir ports of the Session Provider's `xml_hooks.py` |
| XML hooks (provider side) | `session-provider/src/muse_session_provider/xml_hooks.py` + XSD schemas | Prompt structuring and envelope validation on the provider side of the seam |
| CognitiveOS canonical/kernel | `CosmoHost.CognitiveOS.Canonical`, `CosmoHost.CognitiveOS.Kernel` | Canonical structured forms inside the CognitiveOS implementation |
| Skills format | `cosmo_host/priv/skills/` | Already structured by construction: `SKILL.json` with XML-tagged body sections (see [Skills system](skills-system.md)) |
| Tool results | `CosmoHost.KeptTools` | Kept-tool results are structured maps (e.g. the gate run's per-leg exit/summary shape), ledgered and telemetried as data |

## What the hook will add (specified)

Per the deepening programme's Wave 4 scope: the structuring
discipline above becomes **universal across the tool surface** —
every output structured JSON, XML-tagged, enforced by a hook
rather than by per-tool convention — including the fix for the
known xmerl non-ASCII structurer crash that the wave's title
records.

Until the landing receipt exists, any claim that "all Cosmo output
is structured JSON/XML" is a claim about the design law, not about
the running system.
