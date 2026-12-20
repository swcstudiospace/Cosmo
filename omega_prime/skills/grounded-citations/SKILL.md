---
name: grounded-citations
description: Ground answers and documents in cited, verifiable sources with a source ledger.
bots: [bot-00-omega-prime]
---
<skill name="grounded-citations" version="1">
# Grounded Citations

## L1 — Summary

Every claim taken from an outside source gets an inline numbered citation
and a `Sources:` list. The numbers come from a **ledger** — a working file
that maps each retrieved URL to its id at retrieval time — never from
memory. The model only ever emits small integers it was handed.

Ported from Hermes Agent's `grounded-citations` skill (MIT, © 2025
Nous Research). Hermes ships a script suite (`sources.py` + ledger
modules) for the ledger; this port keeps the discipline and keeps the
ledger as a plain working file beside the draft — the method is the
portable part.

## When to use

- Research, comparisons, news summaries, "current state of X"
- Any document written to disk that quotes, paraphrases or reports
  outside facts
- Multi-source synthesis where conflicting sources must be attributed

Skip inline citations when retrieval is incidental (a quick syntax lookup
mid-coding, casual conversation, creative writing).

## Procedure

1. **Start a ledger** for the task: a file listing sources as
   `id → URL → title`, ids assigned in retrieval order.
2. **Register every source at retrieval time**, right after the search or
   fetch returns — before writing prose. Registering later, from memory,
   is the failure mode this skill exists to prevent. Re-registering the
   same URL returns its existing id.
3. **Cite while drafting.** Place the bracketed id immediately after each
   sentence the source supports: `Ice floats because it is less dense
   than liquid water.[1][2]` No space before the bracket, each id in its
   own brackets, at most 3 ids per sentence, cite per sentence — not one
   dump at the end.
4. **Flag model-knowledge claims** `[unverified]` when a draft leans on
   them in high-stakes work; never let them wear a citation they did not
   earn.
5. **Verify before delivering:** every `[n]` in the draft exists in the
   ledger, every ledger source cited actually supports its sentences, and
   the rendered `Sources:` block lists exactly the cited ids, in order.

## Evidence discipline

For high-stakes work, attach a verbatim quote to each ledger entry and
check it literally appears in the fetched text before citing it.
Conflicting sources are attributed, not averaged: "X reports A[2]; Y
reports B[5]" beats an unsourced blend.
</skill>
