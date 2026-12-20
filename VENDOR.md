# Vendored behavior

Hermes and Omp remain behavior ports: their ignored checkouts are not imported
at runtime. Ported modules retain their upstream MIT notices. Prime Agent was
retired by the three-agent port (Wave 7): its submodule, pin file, native
bridge and kernel-coupled tool families are deleted, and the OP-native
behaviour-port families it inspired (harness, goals, heartbeat, autonomous,
messaging) remain as Omega Prime's own code.

## Hermes Agent

- Remote: https://github.com/NousResearch/hermes-agent.git
- Commit: `1a4508e2aff2db5f50409893a2115be777bd5643`
- Modules adapted: `agent/conversation_loop.py`, `agent/turn_iteration_prep.py`, `agent/turn_tool_round.py`, `agent/turn_final_response.py`, `agent/turn_finalizer.py`, `agent/prompt_builder.py`, `agent/iteration_budget.py`, `agent/interrupt_control.py`, `agent/turn_facade_lease.py`, `agent/agent_runtime_helpers.py` (`apply_pending_steer_to_tool_results`), `agent/turn_preflight.py`, and `agent/conversation_compression.py` from commit `1a4508e2aff2db5f50409893a2115be777bd5643`.
- Tool modules adapted: `tools/registry.py`, `tools/file_operations.py`, `tools/patch_parser.py`, `tools/file_operations_search.py`, `tools/terminal_tool.py` (local argv backend only), `tools/todo_tool.py`, `tools/clarify_tool.py`, `tools/web_tools.py`, and `tools/vision_tools.py` from commit `1a4508e2aff2db5f50409893a2115be777bd5643`.
- Growth modules adapted: `tools/skill_manager_tool.py`, `tools/skills_tool.py`, `agent/skill_utils.py`, `tools/memory_tool.py`, `tools/memory_tool_store.py`, `agent/memory_provider.py`, `agent/memory_manager.py`, `tools/session_search_tool.py`, and `agent/curator.py` from commit `1a4508e2aff2db5f50409893a2115be777bd5643`.
- Delegation and cron tick adapted: `tools/delegate_tool.py` and `cron/scheduler_tick.py` from commit `1a4508e2aff2db5f50409893a2115be777bd5643`.
- Platform modules adapted: `tools/code_execution_tool.py`, `tools/mcp_tool.py`, `tools/browser_tool.py`, `tools/approval.py`, and plugin `register` (`hermes_cli/plugins.py` `register_tool`) from commit `1a4508e2aff2db5f50409893a2115be777bd5643`.
- License: MIT
- Copyright: Copyright (c) 2025 Nous Research
- What is adapted: the agent runtime. Conversation loop and turn phases, session, budget, interrupt, prompt builder, compression, tool registry and toolsets, skills and curator, memory and session search, delegation, cron, and plugin registration for tools, memory, and model providers.
- What is not adapted: TUI, desktop, website, UI locales, nix and docker packaging, messaging gateways, Feishu, Yuanbao, Home Assistant, Spotify, and the kanban UI. A later phase may pull a piece in only if that phase cannot pass its own tests without it.

## oh-my-pi (Omp)

- Remote: https://github.com/can1357/oh-my-pi.git
- Commit: `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`
- Harness modules adapted: `packages/agent/src/agent-loop.ts` (turn events, `beforeModelCall`), `packages/agent/src/live-steering.ts`, `packages/agent/src/pause.ts`, `packages/agent/src/output-budget.ts` (`fitOutputTokensToContextWindow`), `packages/agent/src/compaction/pruning.ts`, and `packages/agent/src/speculative-execution.ts` from commit `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- Edit modules adapted: `packages/coding-agent/src/edit/schemas.ts` (patch op), `packages/coding-agent/src/edit/settings.ts` (`edit.fuzzyMatch`), `packages/coding-agent/src/edit/normalize.ts` (line endings), and the repair-after-failure shape of `packages/coding-agent/src/edit/auto-repair.ts` (deterministic passes, no model call) from commit `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- IDE modules adapted: `packages/coding-agent/src/jsonrpc/message-framing.ts`, `packages/coding-agent/src/lsp/client.ts` (initialize, didOpen, publishDiagnostics, shutdown), and `packages/coding-agent/src/dap/session.ts` plus `client.ts` (launch, breakpoints, stop, threads, stackTrace) from commit `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- Mode and learning modules adapted: `packages/coding-agent/src/session/agent-storage.ts` (versioned documents), `packages/coding-agent/src/plan-mode/plan-protection.ts` (plan refusal), `packages/coding-agent/src/extensibility/hooks/runner.ts` (first stop wins), `packages/coding-agent/src/autolearn/controller.ts` (capture after a substantive turn), `packages/coding-agent/src/goals` (objective plus steps), `packages/coding-agent/src/advisor/advise-tool.ts` (advisory blocks), `packages/coding-agent/src/exec/exec.ts` (argv jobs), and `packages/coding-agent/src/security/preflight.ts` (check before action) from commit `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- Memory modules adapted: `packages/coding-agent/src/memory-backend/tool-names.ts` (retain/recall verbs), `packages/coding-agent/src/hindsight/client.ts` (bank retain/recall), and `packages/mnemopi/src/core/memory.ts` (remember/recall/get/forget) from commit `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- Provider modules adapted: `providers/base.py` (declarative profile) and `packages/ai/src/providers` (`xai-base-url.ts`, `openai-completions.ts`, `anthropic-client.ts`, `google.ts`, `ollama.ts`, `mock.ts`) from commits `1a4508e2aff2db5f50409893a2115be777bd5643` and `0e2411c0df59fce8c56dc03a5f1c9afffcb0d746`.
- License: MIT
- Copyright: Copyright Mario Zechner 2025, Can Bölük 2025-2026, Stencil Labs 2026
- What is adapted: `packages/agent` behavior, the coding-agent tool and edit pipeline, LSP, DAP, sessions, tasks, MCP, capabilities, extensions, modes and plan mode, memories, hindsight, mnemopi, autolearn, goals, advisor, exec job control, agent-side security, and the `packages/ai` provider surface. The port is Python inside the same Omega Prime agent. TypeScript tests are the spec.
- What is not adapted: `packages/tui`, collab web, stats site, CLI gallery and install chrome, Rust crates, and bazel or nix packaging. Same exception as Hermes: pull a piece in only when a phase's tests cannot pass without it.

## T3MP3ST red team pack

- Remote: https://github.com/swcstudiospace/purple-team.git
- Commit: `53152314ba4e2305770c81252657dfe72d912884` (branch `omega-pin/c7b9ae4-audit-20261029`: upstream **v1.7** `c7b9ae4` plus a lockfile-only audit bump. `d1a2209` moved body-parser 1.20.8 → 1.20.9 and 2.3.0 → 2.4.0 (GHSA-27r3-jxmh-p828), undici 8.11.2 → 8.12.3 (GHSA-4qv8-2p9j-2685 et al.), fast-uri 3.1.8 → 3.1.9, and overrides.qs ^6.15.2 → ^6.16.1 (GHSA-6pq8-jhm2-2vcw). Nested zod under `@ag-ui/core` (War Room UI only; no fix on the zod 3 line) is triaged in `scripts/redteam-audit-triage.py`, scoped to advisory GHSA-mrhx-c7xc-m3w5 on `node_modules/@ag-ui/core/node_modules/zod` and its three dependents' paths; top-level zod 4.6.7 is not triaged. Lockfile-only is checked against upstream: `gh api repos/swcstudiospace/purple-team/compare/c7b9ae4...d1a2209 --jq '{status, ahead_by, behind_by, files: [.files[].filename]}'` exited 0 on 2026-10-29 with `status` `ahead`, `ahead_by` 1, `behind_by` 0, and files `package-lock.json` and `package.json` only. Audit at this pin: `npm ci --ignore-scripts` (exit 0), then `npm audit --omit=dev --audit-level=high --json` (exit 1, advisories present, JSON written) piped into `AUDIT_JSON=… python3 scripts/redteam-audit-triage.py` exited 0 (`4 high+ findings, 0 untriaged`). Not on upstream main; the branch keeps it reachable.)
- Root `redteam/` submodule: was a tracked gitlink at the same pin; the three-agent port (Wave 7) deleted both gitlinks, so the pin above survives as the vendored pack's provenance record only.
- License: MIT
- Copyright: 2026 SWC Studio Space
- What is vendored: the declarative Grok Bot pack — the seat templates, the roster, and the 47 saved skills — copied verbatim under `omega_prime/redteam/pack/`, plus a registry tool family (`omega_prime/tools/redteam.py`) that mirrors the upstream MCP gateway proxy surface against the upstream loopback HTTP API. The Python package, the adapter, and the vendored pack are ordinary parent content.
- What is not adapted: the TypeScript runtime (agent loop, arsenal execution, server), the War Room UI, and the `bench/` benchmark corpora. The backend is separately versioned upstream source (its own `t3mp3st` package contract), reached through the `redteam/` gitlink and started separately — never ported, never auto-launched. The corpora carry upstream and per-challenge licenses (upstream `THIRD-PARTY.md`) and are excluded from the vendored pack; nothing here implies benchmark content becomes Omega-licensed (AGPL-3.0-only). A later phase may pull a piece in only if that phase cannot pass its own tests without it.
- Authorized use only: the pack and its tools exist for engagements against systems you own or have explicit written permission to test; nothing here authorizes testing anyone else's systems.

## Merge rule

One Python process. One `OmegaPrimeAgent`. Where the upstreams implement the same concern, one Omega Prime implementation has to satisfy all invariants. Temporal is not the merge. It can become a durability adapter after cron and delegation exist.
