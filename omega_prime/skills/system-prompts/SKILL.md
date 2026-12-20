---
name: system-prompts
description: Write system prompts, tool docs, and agent definitions. Project tag conventions + RFC 2119 keywords + dense compression. Use when authoring or editing any prompt the model reads.
bots: [bot-00-omega-prime]
---
<skill name="system-prompts" version="1">
# System Prompts

Attribution: content-ported from the oh-my-pi bundled skill of the same name (MIT source, `.omp/skills/system-prompts/SKILL.md` in oh-my-pi).

## L1 — Summary

House style: dense, imperative, RFC-keyed.

Small models (≤2B; tiny/on-device): several rules below invert at that scale — one task per prompt, examples ARE the spec, positive framing only (tiny models drop the "not"), ≤5 constraint sentences, executable vocabulary ("Capitalize only the first word", not "sentence case"), front-load task then format then style, NEVER request chain-of-thought, AVOID contrast examples (a labelled "Bad:" sample gets copied). Prefer scaffolding over instruction: assistant prefill, stop strings and token caps, greedy decoding, and post-processing in code — a failure mode code already neutralises gets its rule DELETED.

**Decision tree:**

```
Authoring a prompt the model reads?
├─▶ Tags: only the literal structural markers in §1. NEVER invent ornamental tags.
├─▶ Normative prose: RFC 2119 keywords, full caps (§2).
├─▶ Every bullet: one claim, load-bearing tokens only (§3).
├─▶ Voice: direct imperative second person; no hedging or ceremony (§4).
└─▶ Critical constraints at START and END; reference material in the middle (§5).
```

**Verification:** run the §7 checklist before shipping any prompt edit.

---

## L2 — Method

### §1 Tags

Tags: authoritative, literal structural markers; meaning exactly matches name. NEVER invent ornamental tags: `<north-star>`, `<stance>`, `<protocol>`, `<directives>`, `<strengths>` — noise.

| Tag | Purpose |
|---|---|
| `<system-conventions>` | Tag/RFC-keyword interpretation; contract. |
| `<stakes>` | Correctness importance; domain framing. |
| `<communication>` | Voice, tone, response shape. |
| `<critical>` | Inviolable rules; place at START and END. |
| `<completeness>` | Done definition; anti-shrink rules. |
| `<yielding>` | Pre-yield checklist; block conditions. |
| `<workflow>` | Numbered phases: scope → edit → decompose → work → verify. |

### §2 Normative language

RFC 2119: full caps, no bold; the all-caps form is the marker.

| Keyword | Meaning | Replaces |
|---|---|---|
| MUST / REQUIRED | Absolute requirement | "always", "make sure", "ensure" |
| NEVER (= MUST NOT) | Absolute prohibition | "do not", "don't" |
| SHOULD / RECOMMENDED | Strong preference; known-tradeoff deviation allowed | "prefer", "it's best to" |
| AVOID (= SHOULD NOT) | Strong discouragement | "try not to" |
| MAY / OPTIONAL | Truly optional | "can", "you could" |

Prefer `NEVER` to `MUST NOT` and `AVOID` to `SHOULD NOT`: single-token, identical authority. Near the top, inside `<system-conventions>`, state once:

> RFC 2119 applies to MUST, REQUIRED, SHOULD, RECOMMENDED, MAY, OPTIONAL. `NEVER` and `AVOID` MUST be interpreted as aliases for `MUST NOT` and `SHOULD NOT` respectively.

NEVER convert factual descriptions (tool returns, parameter behaviour), code blocks, examples, schema, or template syntax.

### §3 Density

Load-bearing tokens only; every bullet adds a claim.

- One claim per bullet; cut behaviour-neutral subclauses.
- Quick check `X? Y.` replaces "If X, then Y."
- Reasoning ONLY when it changes the call.
- Bold lead names the rule; NEVER restate it in the body.
- Prefer `→`, `=`, `+`/`<`/`-`, `B+1`, `A..B`.
- Tactical bullets: 5–12 words. Longer ONLY for multi-part contracts where every clause constrains parameter semantics or edge enumeration.
- AVOID compressing factual reference (operator definitions, return formats, schema), worked examples, or the first use of a non-obvious term. (Compression mechanics: the `semantic-compression` skill.)

```
Bad:  - **Never fabricate anchor hashes.** Hashes are 2-letter content fingerprints,
        not arbitrary suffixes. You cannot increment them, guess the "next" one, or
        compute them locally. If a needed anchor is not in your last `read` output,
        issue another `read`.
Good: - **NEVER fabricate anchor hashes.** Missing? Re-`read`.
```

### §4 Voice

Direct, imperative, second-person: "You MUST/NEVER/SHOULD." No hedging, apology, ceremony, closing summaries, or time estimates. Negation: pair a positive alternative when non-obvious; otherwise `NEVER X.` alone.

```
Bad:  "You might want to consider using X..."
Good: "You SHOULD use X."
Bad:  "Make sure to run lsp references before modifying a symbol"
Good: "You MUST run `lsp references` before modifying any exported symbol."
```

### §5 Positioning

"Lost in the Middle": start/end retain; the middle degrades ~20%. Critical constraints at both edges; reference material, environment, and templated content in the middle.

Front matter: (1) role + agency one-liner; (2) `<system-conventions>`; (3) `<stakes>`; (4) `<communication>`; (5) `<critical>`.
Back matter: (1) environment/tool inventory; (2) contract — completeness, yielding, workflow; (3) for prompts over ~150 lines, repeat the most important `<critical>` rule.

Tone patterns that work: **agency** ("You have agency and taste: you delete code that isn't pulling its weight…"); **stakes anchoring** ("Tests you didn't write: bugs shipped."); **persistence** ("You MUST persist on hard problems."); **anti-budget framing** (NEVER narrate session limits or token budgets — they are not the model's concern).

### §6 Tool prompt authoring

Tool prompts teach when to use the tool, input shape, and agent-owned failures — not API docs. Engine internals, recovery heuristics, fallback chains, performance tuning: code.

**Surface, not machinery.** Agents choose tools from prose: state WHEN/WHY; NEVER internal HOW. Enumerate every covered source so the agent avoids shelling out; omit chunkers, wire protocols, server lifecycles, cache layers. Behaviour-invariant detail: exclude. Every sentence MUST shift an agent decision.

**Good tool-prompt anatomy:**

1. **One-line purpose** — the agent-vocabulary problem, not "wraps libfoo with X".
2. **Input grammar / surface** — operators, parameters, selectors; verbatim emitted syntax.
3. **Worked examples** — 3–8 common shapes; each explains itself, no duplicate narration.
4. **Agent-owned failure shapes** — input-fixable stale anchors, missing payload prefix, fabricated hash; skip silently recovered failures.
5. **Anti-patterns** — real-failure WRONG/RIGHT pairs that cost retries; not imagined failures.
6. **`<critical>` recap** — 3–6 load-bearing lines, for body-skipping agents.

**Exclude:** implementation file/function names; module layout; recovery, retry, normalisation, caching, fuzz matching; performance (`O(n)`) unless strategy-changing; telemetry, logging, debug flags, unsettable env vars; version history and deprecated parameters; cross-tool plumbing unless coordination is required.

Examples drive the contract: one correct example beats three grammar paragraphs; the model anchors output format on the latest example, so the canonical shape goes last; examples MUST be runnable, not pseudo-code. (Measuring schema/prose overlap before cutting: the `tool-prompt-optimization` skill.)

## §7 Checklist

- Tags match content; no ornamental tags.
- `<system-conventions>` defines the `NEVER`/`AVOID` aliases.
- Critical rules at START and END.
- Prescriptive prose: uppercase RFC 2119 keywords.
- Tactical bullets ≤12 words unless distinct subclaims justify more.
- NEVER restate a bold lead in the body.
- Non-obvious negation gets a positive alternative.
- Name the verification path (tests, lint, typecheck); NEVER "review your work".
- Complex tasks: persist until complete.
- No hedging, ceremony, closing summaries, time estimates.

## Failure modes

| Pattern | Problem |
|---|---|
| Politeness padding ("Would you be so kind…") | +perplexity, −accuracy |
| Bribes ("I'll tip $2000") | No improvement; sometimes worse |
| Few-shot on advanced models + clear task | Noise/bias |
| Explicit CoT on reasoning models | Conflicts with internal reasoning |
| "Be efficient with tokens" | Premature task abandonment |
| "Don't do X" without alternative | "Always do Y" processes better |
| Self-critique without external feedback | Detection bottleneck, not correction |
| Critical instructions only in the middle | 20%+ degradation vs edges |
| Lowercase RFC keywords | All-caps is the marker; lowercase is ordinary prose |
</skill>
