---
name: spike
description: Throwaway experiments to validate an idea before committing to a real build.
bots: [bot-00-omega-prime]
---
<skill name="spike" version="1">
# Spike

## L1 — Summary

A spike is a disposable experiment that answers one feasibility question with
evidence. Decompose the idea, research just enough to pick an approach, build
the smallest thing the user can *feel* working, and close with a verdict.
Throw the code away once it has paid its debt — a spike that needs two days
of cleanup for production was a bad spike.

Ported from Hermes Agent's `spike` skill (MIT, © 2025 Nous Research), itself
adapted from the GSD project's `/gsd-spike` workflow (MIT © 2025
Lex Christopherson).

## When to use

- "Let me try this", "spike this out", "is this even possible?", "compare A vs B"
- Feasibility, approach comparison, or unknowns that research alone cannot answer

Do not use when the answer is knowable from docs or reading code (just
research), when the work is already validated (just build), or on the
production path.

## Method

```
decompose  →  research  →  build  →  verdict
   ↑_________________________________↓
                 iterate on findings
```

### 1. Decompose

Break the idea into 2–5 independent feasibility questions, each one spike,
framed Given/When/Then with an observable outcome. Order by risk: the spike
most likely to kill the idea runs first. A comparison spike (same question,
different approaches) shares a number with letter suffixes (`002a`, `002b`).

### 2. Research (per spike, before building)

Brief the spike in 2–3 sentences, surface competing approaches with their
trade-offs, pick one and say why. Skip research for pure logic with no
external dependencies.

### 3. Build

One standalone directory per spike (`spikes/NNN-name/`), hardcode
everything, avoid build tooling and config systems. Bias toward something
interactable, in this order: a runnable CLI with observable output, a
minimal page, a one-endpoint server, a unit test with recognizable
assertions. Depth over speed: test edge cases, follow surprises — never
declare "it works" after one happy-path run.

### 4. Verdict

Each spike's README closes with **VALIDATED** (answered yes, with
evidence), **PARTIAL** (works under documented constraints), or
**INVALIDATED** (does not work, for this reason — a successful spike),
plus what worked, what didn't, surprises, and the recommendation for the
real build. Comparison spikes end with a head-to-head table and a winner.
</skill>
