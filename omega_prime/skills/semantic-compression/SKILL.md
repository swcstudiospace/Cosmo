---
name: semantic-compression
description: Re-encode verbose prose into a dense telegraphic register — punctuation as connectives, label frames, verbless assertions — without losing normativity or precision. Use when compressing system prompts, tool/function descriptions, skill bodies, or agent instructions; reducing token count or context bloat; making documentation token-efficient for LLM input; or rewriting text in compressed notation.
bots: [bot-00-omega-prime]
---
<skill name="semantic-compression" version="1">
# Semantic Compression

Attribution: content-ported from the oh-my-pi bundled skill of the same name (MIT source, `.omp/skills/semantic-compression/SKILL.md` in oh-my-pi).

## L1 — Summary

Compression: **re-encoding, not word deletion**. Filtering function words out of an English sentence leaves a damaged English sentence. Re-frame each claim in a register whose grammar is punctuation and layout — then the function words have no work left and drop out on their own.

Target texts are load-bearing: tool descriptions, system prompts, skills. A model executes them cold, with no author present to disambiguate. Compression that forces a guess: a bug, not a saving.

**Procedure:**

```
0. Density gate — check BEFORE touching anything.
   Articles/copulas already near-absent, or a test section compresses <~10%?
   └─▶ STOP. Already dense; keep the original. On already-dense text the
       remaining words ARE the payload.
1. Split source into atomic claims: one definition, obligation, default, fact each.
2. Inventory the payload FIRST: identifiers, error names, throw conditions,
   defaults + units, bounds, every MUST/NEVER/PREFER line.
3. Cut what the model already knows. Keep only tool/repo/domain-specific claims.
4. Cut restatements: merge duplicates into one canonical line. Two statements
   of one rule with DIFFERENT scope are not duplicates.
5. Frame each claim (table below); the frame picks the construction.
6. Hoist repeated qualifiers into one scope line, up top.
7. Re-encode, then run Verification.
```

---

## L2 — Method

### §1 Frames

| frame | English | compressed |
|---|---|---|
| definition | "The `name` field is the stable launch identifier." | `name: stable launch id.` |
| obligation | "You must call open before you can run code." | `MUST open before run.` |
| default | "If no value is given, the timeout defaults to 30 seconds." | `Default 30s.` |
| condition→consequence | "Navigation re-renders the page, so refs become stale; snapshot again." | `Navigation invalidates refs → re-snapshot.` |
| enumeration | "The action may be open, close, or run." | `action: open, close, run.` |
| exclusion | "any triple that is neither (1,1,1) nor (1,1,2)" | `triple ≠ (1,1,1),(1,1,2)` |
| verdict | "Claim A is true, and claim B is false as stated." | `A true; B false as stated.` |
| precondition | "This requires that the branch has already been checked out." | `Requires prior checkout.` |

Constructions: **verbless assertion** (`X true` / `X required`); **label frame** (`X: value`, one colon per line, never nested); **subject elision across a run** (name the subject once, chain bare predicates); **asyndeton** (parallel items, no conjunction); **scope declaration** (one line retypes everything after it: `All paths repo-relative.`); **lazy specification** (state only enough to decide; name the bound); **metonymy** (only where exactly one reading exists).

### §2 Operators

Punctuation carries the connective: `:` announce/define · `→` yields/becomes · `⇒` therefore · `—` gloss · `/` equivalently · `;` next step, same topic · `,` inference chain · `≠` neither/nor over a list · `✓` verified · `>` precedence (`arg > env > default`) · `|` alternatives in an enum.

Ambiguity is the only disqualifier, never unfamiliarity. Where a glyph takes a second reading *in its slot* (`—` as a parenthetical dash, `/` as a path separator), write the word instead. **Symbols do not save tokens; structure does** — a one-for-one word→glyph swap saves nothing and costs clarity; substitute a glyph only where it eats a *multi-word phrase*. Never invent private glyphs: a bespoke one needs a legend that costs more than it saves.

### §3 Deletion

**Always delete:** articles; copulas; expletive there/it; complementizer `that`; relative pronouns; intensifiers; filler ("in order to"→to, "it is important to note that"→∅); politeness; hedged framing.

**Delete unless load-bearing:** auxiliaries; pronouns with an obvious referent; prepositions; conjunctions where the list is obvious; adverbs already implied by the verb.

**Never delete — this is the payload:**

- Normative modals: MUST, NEVER, SHOULD, MAY. The RFC 2119 word *is* the instruction.
- Negation and exception: not, no, never, without, none, except, unless.
- Numbers, units, bounds, quantifiers: "at least 5", "≤100", "max 1 MiB", "1-indexed".
- Conditionals and causality: if, unless, because, since, so.
- True hedges: "approximately", "usually", "appears" — deleting one asserts certainty the source did not have.
- Exact strings: identifiers, API names, flags, paths, regexes, format literals, error text.
- Examples that demonstrate a shape. Compressing an example destroys the thing it demonstrates.
- Prepositions where the relation flips meaning: "read from X" ≠ "read to X".
- Throw/failure conditions and warnings about silent failure. They read like padding and are behavioural.
- Scar tissue: a line that exists because someone already made that mistake. It looks redundant *because* it now prevents the error. Check history before cutting anything that looks obvious.

### §4 Private register — never ship

Strip scratchpad features that work only while writer and reader are the same person: external deixis (`A`, "the claim above" — shipped text names the thing); scratchpad residue (`Hmm`, `Actually`, abandoned clauses); layered corrections (a wrong value beside its fix — delete the loser); dead branches (an abandoned approach a model may execute); ambiguous `...` and `?`; nested colons; unmarked instruction-vs-data (keep instructions in a marked channel: heading, tag, or MUST line); revisiting instead of rewriting (one canonical statement per rule).

### §5 Tool and skill descriptions

The body compresses hard. The trigger does not.

- A `description` field is **retrieval surface**, not documentation: it is matched against the user's own phrasing. Keep natural, keyword-redundant alternatives even though a reader needs only one. Compress the body; NEVER compress the trigger.
- Params: drop type/enum/default from prose ONLY when the wire schema the model actually sees exposes it and (with the `tool-prompt-optimization` probe) the probe recovered it from schema alone. **Defaults are the trap:** wire schemas frequently omit `default`, and a present default carries no direction or semantics. Preserve the default, its unit, and any precedence rule. Prose always keeps what no schema can express: interaction, precedence, failure mode.
- Imperative for actions (`open before run`); label frames for facts (`Default 30s.`).
- Scope split: this skill owns the *re-encoding mechanics* only. What belongs in a tool prompt at all → `tool-prompt-optimization`. House style → `system-prompts`. Compress after those two have decided *what* ships.

### §6 Worked example

Source (55 words): "The `timeout` parameter controls how long the tool will wait for the process to become ready. If you do not provide a value, it defaults to 30 seconds. Note that if you have specified both a log pattern and a port, then both of these conditions must be satisfied before the process is considered ready."

Compressed: `Readiness timeout: default 30s. Log pattern + port both supplied ⇒ BOTH must pass.`

Rejected as over-compressed — `timeout 30 log+port both`: loses the unit, loses that 30 is a *default* rather than a fixed value, loses the obligation, leaves `both` dangling.

## Verification

1. **Declare every loss, then judge the draft against that list.** Name each dropped claim, qualifier, default, example, or exact string, and why the text is still correct without it. An undeclared loss is a silent regression.
2. **Ambiguity scan.** For every `:` `→` `—` `/`: can a reader assign a second reading? Fix it. Watch for a dropped receiver and a singular silently pluralised.
3. **Measure the pair with the target tokenizer.** Word counts do not predict token savings. Under ~10% saving is the signal to stop, revert, and keep the original.
4. **Stop rule.** Stop deleting when the next deletion makes the reader guess. Correctness beats ratio, always.
</skill>
