# Census — Evot (names and counts only)

> Licence / clean-room note: this census records tool and skill **names, counts, file paths and one-line functional descriptions in the census author's own words only**. No Evot source code, function bodies or implementation text are reproduced.

## Source state

| Item | Value |
|---|---|
| Clone | `/home/administrator/src/repos/evot` (Texas, via `texas-ssh.sh`) |
| Origin | `https://github.com/evotai/evot.git` (`evotai/evot`) |
| Branch | `main` |
| HEAD | `cebe8a5e530ac4206ed0304efbc8746d14f2061a` |
| Working tree | Clean — `nothing to commit, working tree clean` |
| Divergence | Local `main` and `origin/main` have diverged (3 local-only and 15 remote-only commits, per `git status`); census is of the local HEAD above |
| Language / layout | Rust workspace: `src/engine` (package `evotengine`), `src/app` (package `evot`), `cli/addon`; plus a TypeScript CLI under `cli/src` |

Method: tool names were taken from the name-returning definitions in the files listed, cross-checked against the tool-set assembly in `src/app/src/agent/tools/build.rs`, the turn assembly in `src/app/src/agent/turn_assembler.rs`, and the engine re-export list in `src/engine/src/tools/mod.rs`. Counts come only from those files actually read.

## 1. Tools

### 1a. Fixed-name tools defined in Rust — 16

#### Engine tools — 12 (`src/engine/src/tools/`)

| # | Exact tool name | Function (own words) | Module / file |
|---|---|---|---|
| 1 | `read` | Reads a text or image file, with offset/limit paging | `src/engine/src/tools/file/read.rs` |
| 2 | `bash` | Runs a shell command, foreground or background | `src/engine/src/tools/bash.rs` |
| 3 | `edit` | Edits one file by exact text replacement | `src/engine/src/tools/file/edit.rs` |
| 4 | `write` | Writes/creates a file, creating parent directories | `src/engine/src/tools/file/write.rs` |
| 5 | `grep` | Searches file contents recursively by regex pattern | `src/engine/src/tools/explore/grep.rs` |
| 6 | `glob` | Finds file paths matching glob patterns | `src/engine/src/tools/explore/glob.rs` |
| 7 | `semantic_code_search` | Finds code by meaning/concept and returns ranked snippets | `src/engine/src/tools/explore/search/tool.rs` |
| 8 | `manage_task` | Lists, inspects, feeds or stops background tasks and active schedules | `src/engine/src/tools/process/manage_task.rs` |
| 9 | `schedule` | Creates a one-shot timer or recurring cron schedule that wakes the agent with a prompt | `src/engine/src/tools/process/schedule.rs` |
| 10 | `update_steps` | Maintains the live step checklist for a run | `src/engine/src/tools/progress/update_steps.rs` |
| 11 | `web_fetch` | Fetches a URL and returns its body as text | `src/engine/src/tools/web_fetch.rs` |
| 12 | `search_transcript` | Searches the current session's full transcript and spilled tool outputs | `src/engine/src/tools/transcript_search.rs` |

#### App-layer tools — 4 (`src/app/src/`)

| # | Exact tool name | Function (own words) | Module / file |
|---|---|---|---|
| 13 | `invoke_subagent` | Spawns a child subagent in the same session | `src/app/src/agent/subagents.rs` |
| 14 | `manage_subagents` | Lists, inspects or kills subagents spawned in the session | `src/app/src/agent/subagents.rs` |
| 15 | `handoff_model` | Hands the current run over to a different configured model | `src/app/src/agent/model_handoff.rs` (name held in a `NAME` constant in that file) |
| 16 | `session_search` | Scans the archived past sessions and returns ranked session digests | `src/app/src/session/search/session_search_tool.rs` |

### 1b. Host-delegated tools defined in the TypeScript CLI — 3

These are not Rust tools: the host (TypeScript CLI) describes them as host tool specs and the engine executes them through the generic host-tool wrapper (see §2, HostBridge). They are counted separately from §1a.

| # | Exact tool name | Function (own words) | Module / file |
|---|---|---|---|
| 17 | `ask_user` | Asks the user a batched question with options or free-text input | `cli/src/features/host-tools.ts` (the default host tool spec list contains this one tool) |
| 18 | `sandbox_propose` | Proposes/creates a new personal cloud sandbox, with host-led confirmation | `cli/src/features/sandbox/guide.ts` |
| 19 | `sandbox_delete` | Deletes a named personal cloud sandbox | `cli/src/features/sandbox/guide.ts` |

### 1c. Tool-set assembly — which tools a run actually gets

Assembly point: `build_tools` in `src/app/src/agent/tools/build.rs`, plus additions in `src/app/src/agent/turn_assembler.rs`. Gating is **runtime policy, not Cargo features** — no `cfg(feature …)` gates were found in the tool, privacy or ACP files.

| Set | Tools included |
|---|---|
| Full (default) | `read`, `bash`, `edit`, `write`; plus, conditionally: `manage_task` + `schedule` (background processes enabled **and** a process manager present), `update_steps` (background processes enabled), `search_transcript` (a session directory exists), `web_fetch` (web-fetch policy on), host-delegated tools (host-tools policy on) |
| Read-only policy | `read`, `grep`, `glob`, `semantic_code_search`; plus `search_transcript` if a session directory exists. No shell, no mutation |
| Prompt/headless canonical set (`prompt_tools`) | `read`, `bash`, `edit`, `write` only (4) |
| Turn-assembly additions (Full, not tool-free, process manager present) | `invoke_subagent`, `manage_subagents` |
| Run-scoped extra tools (not in `build_tools`) | `handoff_model` (only when model handoff is allowed for the run); `session_search` (only attached for `/sessions`-command runs — explicitly never part of ordinary turns, per `src/app/src/agent/request.rs`) |
| Subagent (child) tool set | `read`, `grep`, `glob`, `semantic_code_search`, `search_transcript` (if session dir); plus `bash`, `edit`, `write` when not read-only. Children never receive the subagent-spawning tools |

### 1d. Wrappers / dynamic tools — NOT counted as separate tools

| Name | Why not counted | Location |
|---|---|---|
| Host tool wrapper (one instance created per host-registered spec) | Generic wrapper; its name is whatever the host spec says (§1b) | `src/engine/src/host/tool.rs` |
| MCP remote tool wrapper | Wraps tools exposed by external MCP servers over ACP; names are supplied dynamically by those servers, not defined in this source | `src/app/src/surface/acp/mcp.rs` |
| Approval wrapper | Delegates its name/description to the tool it wraps; adds an approval step only | `src/app/src/agent/tools/approval.rs` |
| Shared-tool adapter | Adapts an already-counted shared tool into a turn's tool list | `src/app/src/agent/tools/build.rs` |

### 1e. Confirmations for the names the commission asked about

| Asked about | Verdict |
|---|---|
| Core read/bash/edit/write/search family | Present: `read`, `bash`, `edit`, `write`; search family is `grep`, `glob`, `semantic_code_search` (plus `search_transcript` and `session_search` for transcript/archive search) |
| `schedule` | **Exists**, exact name `schedule` (§1a #9) |
| `manage_task` | **Exists**, exact name `manage_task` (§1a #8) |
| `web_fetch` | **Exists**, exact name `web_fetch` (§1a #11) |
| Subagent management | **Exists**, as two tools: `invoke_subagent` and `manage_subagents` (§1a #13–14). There is no tool named `spawn_session` or similar in the agent tool set |
| `update_steps` | Exists (§1a #10) — a checklist/progress tool, conditionally registered |

## 2. Non-tool surfaces

| Surface | Verdict | Evidence (names/paths only) |
|---|---|---|
| Masking / privacy provider | **PRESENT** | A `MaskingProvider` in `src/app/src/privacy/provider.rs`, exported from `src/app/src/privacy/mod.rs`; supported by a whole `src/app/src/privacy/` module (masker, rules engine/packs, scrub, scan, vault, service, stream, policy, record, request, notice, local prompt, known values) |
| ACP server | **PRESENT** | `src/app/src/surface/acp/` — `server.rs` (with stdio and stream serve entry points), `connection.rs`, `mcp.rs`, `permission.rs`, `prompt.rs`, `history.rs`, `models.rs`, `options.rs`, `projection.rs`, `config_reload.rs`, `mod.rs`; re-exported via `src/app/src/api.rs` |
| HostBridge | **PRESENT** | `src/engine/src/host/` — `bridge.rs` defines the `HostBridge` trait and the `SharedHost` shared-handle type; `protocol.rs` defines the host tool spec/call/response types; `tool.rs` is the generic host tool; `mod.rs` ties them together |

## 3. Skills

**Count in source: 4 built-in skills.**

Format: one directory per skill, each containing a single `SKILL.md` — Markdown with YAML frontmatter (`name`, `description`, optional `metadata`). The four files are compiled into the binary (via an include macro in the loader) and materialised to a `builtin-skills` directory under the state root at runtime.

| # | Skill name (frontmatter) | Location |
|---|---|---|
| 1 | `memory` | `src/app/builtin-skills/memory/SKILL.md` |
| 2 | `model-handoff` | `src/app/builtin-skills/model-handoff/SKILL.md` |
| 3 | `sandbox` | `src/app/builtin-skills/sandbox/SKILL.md` |
| 4 | `session-search` | `src/app/builtin-skills/session-search/SKILL.md` |

Skill loader: `src/app/src/agent/prompt/skill.rs` — loads the built-ins above plus any filesystem skills found in configured skill directories (later directories override earlier ones by name), and renders the skill index into the system prompt.

Not counted as skills in this repo:

- An external/on-demand skill catalogue is referenced in loader comments as the home for non-built-in skills; no catalogue skill definitions are present in this clone, so none are counted.
- `cli/src/features/skill-tools.ts` is not a skill or an agent tool: it is a small managed-binary registry (3 named command-line packages that skills may require). It is recorded here only to prevent a miscount.

## 4. Ambiguities and flags

1. **Explore tools are defined but not in the Full set.** `grep`, `glob` and `semantic_code_search` are fully defined (§1a #5–7) but the Full-mode assembly in `build.rs` deliberately does **not** register them (file-finding/search is expected to go through `bash` there); they appear in the Read-only set and in subagent tool sets. They are counted as defined tools, flagged here rather than silently treated as always-on.
2. **Conditional registration is the norm, not the exception.** Of the 16 Rust tools, only `read`, `bash`, `edit`, `write` are unconditional in Full mode. `manage_task`, `schedule`, `update_steps`, `web_fetch`, `search_transcript`, `invoke_subagent`, `manage_subagents`, `handoff_model` and `session_search` each depend on policy flags, a process manager, a session directory, or the specific command that started the run (§1c).
3. **Host-delegated tools (§1b) cross a language boundary.** `ask_user` is the only entry in the CLI's default host spec list; `sandbox_propose` / `sandbox_delete` are registered only when the sandbox feature extension is present. A Rust-only census would report 16 tools; a whole-repo census reports 19 fixed names. Both figures are stated, not blended.
4. **Dynamic names excluded.** MCP remote tools (via ACP) and any future host-registered specs have names supplied at runtime by external parties; they cannot be enumerated from source and are excluded from all counts.
5. **No test-only tools found.** Every `AgentTool` implementation found in non-test source is listed above; implementations found only under `tests/` directories were none. Test files (e.g. `src/engine/tests/tools/tool_sets.rs`) corroborate the names `read`, `bash`, `edit`, `write`, `web_fetch`, `grep`, `glob` but define no additional tools.
6. **Local HEAD ≠ origin.** The clone's local `main` has diverged from `origin/main` (see Source state); this census describes the local checkout at `cebe8a5e` exactly as commissioned, not the remote tip.
