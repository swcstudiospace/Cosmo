# Cosmo tool re-port — SCOPING programme

- Commissioned: Ove, 2026-12-29 06:58 AEDT ("Scope the re-port of the lost tools into the Elixir host"), following the four-lineage audit of 2026-12-29 06:57 AEDT (~/memory/2026-12-29.md, "AUDIT — four-lineage tool access DISCONFIRMED").
- Scope: SCOPING ONLY — no build. Deliverables: INVENTORY.md (W1), TRIAGE.md (W2), SCOPE.md (W3).
- Tracked board: parent goal_67a626f0d3ea; W1 goal_8590f27bcfdf; W2 goal_1b537c00db78; W3 goal_3201696c194b.
- Agent Tasks Space: task 139 (follow 000-000-123).

## Ground rules (standing architecture)

- Provider-in-Reverse: the host holds no model-provider wires; Muse is the session provider. Provider implementations from the lineages are candidate NOT-RESTORED — reasoned, not assumed.
- Superlean: no Python in the host proper. A re-port = Elixir/Rust reimplementation informed by the Python source; the Python runtime is never resurrected.
- Licence: Hermes + oh-my-pi ports carried MIT notices; Evot is clean-room pattern reimplementation only (owner ruling 2026-12-18) — no Evot code copying, ever.
- Skills are data (SKILL.json); tools are code. Prime Agent's question is its runtime (ipython, RLM kernel + rlm.*, autonomous/messaging); its 13 skills already survive as data.
- Source of truth for what was lost: the shelved build at git tag `python-build-final-2026-12-23` in swcstudiospace/Cosmo. The 155-row port matrix file is missing — reconstruct from archive source + research dossiers (.wt/_ref/research/) + PythonPort.md module inventory; where sources disagree, say so.
- Port target shape (Ove, 2026-12-29 07:04 AEDT): port the tools into **Rust and NIF them into Elixir**, ideally — the default restoration vessel per tool, consistent with superlean (bulk logic in Rust crates). Where NIF does not fit (long-running/blocking work, crash-isolation needs, huge state), the alternative vessel is the estate's framed-JSON **port** pattern (as the kernel twins use), with the reasoning named per item. Any systematic NIF-vs-port split is surfaced as an owner decision with a recommended default — never a silent deviation.
- The four source projects (Hermes Agent, Omp/oh-my-pi, Evot, Prime Agent) are on Texas — the port works from the local checkouts; their paths/state are recorded in the inventory (W1 addendum). Licence postures unchanged: Evot clean-room patterns only, even into Rust.
