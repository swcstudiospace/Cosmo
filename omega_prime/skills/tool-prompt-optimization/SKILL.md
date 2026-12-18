---
name: tool-prompt-optimization
description: "Optimize the description prompts an AI agent reads to learn its built-in tools. Two halves: (1) measure how much of a prompt is already inferable from the tool's JSON parameter schema + name, to prune redundancy with evidence; (2) house authoring rules for what belongs in a tool prompt vs what stays in code. Use when auditing, trimming, writing, or reviewing tool prompts, deciding what schema field descriptions already cover, or testing schema-vs-prompt overlap before deleting prompt lines."
bots: [bot-00-omega-prime]
---
<skill name="tool-prompt-optimization" version="1">
# Tool Prompt Optimization

Attribution: content-ported from the oh-my-pi bundled skill of the same name (MIT source, `.omp/skills/tool-prompt-optimization/SKILL.md` in oh-my-pi). The source's probe scripts (`scripts/probe.ts`, `scripts/probe-builtin.ts`, driven by the oh-my-pi runtime) are described, not ported: they depend on that runtime's model panel and have no equivalent runner in this repo.

## L1 — Summary

Prompt/schema overlap: content reconstructible from `(name, JSON schema, blank outline)` is a *prune candidate*, never an automatic delete. Probe the overlap for evidence, not vibes: predict the prompt body from those inputs alone. Reliably recovered lines: candidates. No-model recovery: load-bearing — keep.

**Decision tree:**

```
Auditing a tool prompt?
├─▶ Probe: predict the body from (name, wire schema, blank outline),
│   several samples × several models.
├─▶ Bucket every real-prompt line: prune candidate vs keep (§2).
├─▶ Before EVERY deletion: check the line's history (§3 caveats).
└─▶ Verdict by tool kind: self-documenting flag tools prune heavily;
    DSL/capability tools barely prune.
```

**Verification:** a line is deleted only when it is stably recovered across samples *and* models, is a schema restatement, and its history clears it.

---

## L2 — Method

### §1 Run the probe

The probe asks a panel of models to reconstruct a tool prompt's body given only the tool name, its wire JSON schema, and a blank outline (the prompt's structure with bodies replaced by `...`). In the source repo this is `scripts/probe.ts` (generic schema + template inputs) and `scripts/probe-builtin.ts` (preferred there: it instantiates the live tool and takes its exact wire schema, description, and derived outline; a `--show` mode inspects those inputs without spending tokens, and a `--no-summary` mode runs the summary-line-blank ablation).

Inputs, in any runtime that reproduces the method:

- **Schema:** the wire schema the model actually sees, never hand-sketched. Include `required` and `additionalProperties: false`; omission makes usage appear looser than reality.
- **Template:** the actual prompt structure with bodies blanked — one-line summary, then each section containing `...`.
- **Panel:** more than one model, several samples each. One sample is noise.

### §2 Interpret

Bucket each real-prompt line:

- **Prune candidate:** stable across samples **and** models; a schema restatement — parameter names/types, `required`, field-description value examples, stated clamp ranges.
- **Keep:** no model recovers it — defaults and their direction (a `gitignore` default of true); routing/escalation (NEVER shell out to `find` → use this tool; broad exploration → a subagent); exact output shape (sort order, grouping, truncation scheme); worked anti-patterns; type-invisible constraints (AST metavariable grammar, trailing-`;` rules).

Predictions usually recover schema-covered parameter mechanics and generic usage, not defaults, output shape, routing, anti-patterns, or domain grammar.

### §3 Caveats — before every deletion

- **Check each cut line's history first; read its commit/issue.** Many lines are incident scar tissue: a hallucinated flag, a shell-out, a repo-root scan, a fabricated anchor. Keep scar tissue. History distinguishes schema restatement from incident prevention. Inferability is necessary, NEVER sufficient.
- **Memorisation ≠ inference:** public repos may be training data. Repo-specific prediction absent from the schema — exact tool names, internal URI schemes — is recitation; discount it.
- **Outline leaks:** the summary and section names hint. For schema-alone inference, run a second pass with no summary and generic section tags. Content surviving only the summary is summary-inferable, not schema-inferable.

MUST NOT delete on inferability alone.

### §4 Tool prompt authoring

Tool prompts are not API docs: teach when to choose a tool, its input shape, and agent-owned failures. Engine internals, recovery heuristics, fallback chains, performance tuning: code.

**Surface, not machinery.** Agents choose from prose, not source: tell WHEN/WHY, NEVER internal HOW.

- Enumerate every covered source (file/dir/archive/database/URL) so the agent avoids shelling out to generic tools; omit the chunker, binary sniffer, cache layer.
- State the preference rule ("You MUST use the language-server tool whenever a server is available — safer than text-based alternatives"); omit the wire protocol, server lifecycle, capability negotiation.
- Teach a DSL's syntax and workflow ("Loosest existence check: pattern `executeBash` with narrow paths"); omit the AST engine, query compilation, grammar selection.
- Teach a patch grammar — anchors, ops, payloads, ranges — and successful edit shapes; hide the recovery functions, fuzz factors, and matching tables. The agent sees only "the tool resolved your typo" or "the anchor was stale, re-read".

If a detail cannot change agent behaviour, it does NOT belong. Each sentence MUST shift an agent decision. (House style for the prose itself: the `system-prompts` skill; re-encoding mechanics: `semantic-compression`.)

**Good prompt anatomy:**

1. **One-line purpose:** the agent-vocabulary problem; not "wraps libfoo with X", but "compact, line-anchored edit format".
2. **Input grammar/surface:** operators, parameters, selectors; concrete emitted syntax.
3. **Worked examples:** 3–8 common shapes. The example IS the explanation; do not narrate twice.
4. **Agent-owned failure shapes:** input-fixable stale anchors, missing payload prefix, fabricated hash; omit silently recovered failures.
5. **Anti-patterns:** real-failure WRONG/RIGHT pairs for retry-causing mistakes, never imagined ones.
6. **`<critical>` recap:** 3–6 load-bearing lines for agents skipping the body.

**Exclude:**

- Implementation file/function names, module layout.
- Recovery, retry, normalisation, caching, fuzz matching.
- Performance characteristics such as "this is O(n)", unless strategy-changing.
- Telemetry, logging, debug flags, unsettable env vars.
- Version history, deprecated parameters, "previously this worked differently".
- Cross-tool plumbing such as "this calls `read` under the hood", unless coordination is required.

## Failure modes

| Mode | Symptom | Fix |
|---|---|---|
| Deleting on inferability alone | Scar tissue removed; the incident recurs | History check per line, §3 |
| One-sample verdict | Noise mistaken for signal | Cross-sample, cross-model stability |
| Hand-sketched schema | Usage looks looser than the wire reality | Use the exact wire schema |
| Summary-assisted recovery | Line credited to schema that the summary leaked | No-summary ablation pass |
| Prompt as API doc | Agent reads machinery, still picks the wrong tool | Surface, not machinery, §4 |
</skill>
