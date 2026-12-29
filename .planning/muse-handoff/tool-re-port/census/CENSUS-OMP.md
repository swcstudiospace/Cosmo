# Census — oh-my-pi (Omp) — from source

## Source identification (read / listed 2026-12-29)

| Item | Value |
|---|---|
| Checkout (the ONLY source used) | `/data/vps-staging/src/repos/oh-my-pi` on Texas |
| Branch | `main` |
| HEAD | `16d329db66903ffacaf09dbe5855d89d45025f6b` (short `16d329db66`, matches the commissioning record) |
| Origin | `https://github.com/can1357/oh-my-pi.git` (`can1357/oh-my-pi`) |
| Language / layout | TypeScript monorepo (`packages/*`, Bun workspaces) + Rust crates (`crates/`, `Cargo.toml`) + `python/robomp` |
| Working tree | 2 untracked entries, no tracked modifications seen in `git status --porcelain`: (1) `packages/browser-relay/scripts/e1-dom-probe.mjs`, (2) `python/robomp/.ruff_cache/` (a directory/cache, not a single file). This matches the prior record's "2 dirty files" in count, with the caveat that both are untracked, not edited tracked files. |
| Version divergence — FLAG | Source `package.json` workspace catalog pins all `@oh-my-pi/*` packages at **19.6.1**. The installed running binary reports **`omp/19.8.15`** (`~/.local/bin/omp --version`, home `~/.omp`). The binary is visibly NEWER than this source checkout. This census is of the **source tree (19.6.1) only**, per instructions; tool/skill counts below must not be read as the 19.8.15 binary's surface. |
| Excluded, per instructions | `~/src/vps-merge/oh-my-pi` (dirty merge workspace) — not used. Vendored `THIRD_PARTY/oh-my-pi` subsets in other repos — not used. |

Method: tool registry read directly — `packages/coding-agent/src/tools/builtin-names.ts`
(`BUILTIN_TOOL_NAMES`, `HIDDEN_TOOL_NAMES`, `BUILTIN_TOOL_HELP`) and
`packages/coding-agent/src/tools/registry.ts` (`BUILTIN_TOOLS`, `HIDDEN_TOOLS` factory maps,
lines 637–675), cross-checked against every `readonly name = "…"` declaration in
`packages/coding-agent/src`. All paths below are relative to
`packages/coding-agent/src/` unless stated otherwise.

---

## 1. Registered tools

### 1a. Built-in tools — `BUILTIN_TOOL_NAMES` / `BUILTIN_TOOLS` — **30**

One-line functions are the verbatim summaries from `BUILTIN_TOOL_HELP` in `tools/builtin-names.ts`.
`defaultState` is from the same record: `on` = on by default, `off` = registered but off by
default, `detected` = only when its condition holds.

| # | Tool name | Function (verbatim help summary) | Default | Defining source file |
|---|---|---|---|---|
| 1 | `read` | Read files, directories, URLs, archives, and databases | on | `tools/read.ts` |
| 2 | `bash` | Execute shell commands | on | `tools/bash.ts` |
| 3 | `edit` | Edit files in place | on | `edit/index.ts` |
| 4 | `ast_grep` | Search code with AST patterns | off | `tools/ast-grep.ts` |
| 5 | `ast_edit` | Rewrite code with AST patterns | on | `tools/ast-edit.ts` |
| 6 | `ask` | Ask the user questions (interactive mode only) | on | `tools/ask.ts` |
| 7 | `debug` | Debug a running process over DAP | on | `tools/debug.ts` |
| 8 | `eval` | Run Python/JS cells with browser, computer, and binary-analysis helpers | on | `tools/eval.ts` |
| 9 | `github` | Query and act on GitHub repositories, issues, and PRs | off | `tools/gh.ts` |
| 10 | `gitlab` | Query and act on GitLab projects, issues, MRs, and CI pipelines | off | `tools/gl.ts` |
| 11 | `glob` | Find files by glob pattern | on | `tools/glob.ts` |
| 12 | `grep` | Search file contents by regex | on | `tools/grep.ts` |
| 13 | `find` | Find code by describing what it does | detected (a native judge model is available) | `tools/jfind/index.ts` |
| 14 | `lsp` | Language server queries (code intelligence) | on | `lsp/tool.ts` |
| 15 | `checkpoint` | Mark a conversation checkpoint before exploratory work | off | `tools/checkpoint.ts` |
| 16 | `rewind` | Rewind to a saved checkpoint | off | `tools/checkpoint.ts` (same file, second class) |
| 17 | `context_notes` | Read or replace the session's persistent context notes | off | `tools/context-notes.ts` |
| 18 | `new_context` | Request a fresh context window after the current turn | off | `tools/context-notes.ts` (same file, second class) |
| 19 | `security_scan` | Run security scans | off | `tools/security-scan.ts` |
| 20 | `task` | Launch subagents for parallel work | on | `task/index.ts` |
| 21 | `wait` | Wait for background jobs | on | `tools/wait.ts` |
| 22 | `todo` | Track a todo list | on | `tools/todo.ts` |
| 23 | `web_search` | Search the web | on | `web/search/index.ts` |
| 24 | `write` | Create or overwrite files | on | `tools/write.ts` |
| 25 | `memory_edit` | Edit or forget long-term memories | off | `tools/memory-edit.ts` |
| 26 | `retain` | Store facts in long-term memory | off | `tools/memory-retain.ts` |
| 27 | `recall` | Search long-term memory | off | `tools/memory-recall.ts` |
| 28 | `reflect` | Synthesize an answer from long-term memory | off | `tools/memory-reflect.ts` |
| 29 | `learn` | Capture reusable lessons in long-term memory | off | `tools/learn.ts` |
| 30 | `manage_skill` | Create, update, or delete managed skills | off | `tools/manage-skill.ts` |

Notes on this list:

- Several factories are conditional (`createIf` in `registry.ts`): `ask`, `debug`, `github`,
  `gitlab`, `lsp`, `checkpoint`, `rewind`, `context_notes`, `new_context`, `memory_edit`,
  `retain`, `recall`, `reflect`, `learn`, `manage_skill` may return no tool when their
  backend/setting is absent. They are still registered names in the canonical registry.
- Memory tools (`retain`/`recall`/`reflect`/`memory_edit`/`learn`) are additionally gated by
  the selected memory backend — see `memory-backend/tool-names.ts`
  (`MEMORY_BACKEND_TOOL_NAMES = ["retain","recall","reflect","memory_edit","learn"]`).
- `search` is **not** a tool: it is a legacy alias normalised to `grep`
  (`normalizeToolName` in `tools/builtin-names.ts`). Claude Code names (`WebFetch`, `LS`,
  `MultiEdit`, `TodoWrite`, etc.) are likewise aliases mapped onto the tools above, not
  separate tools.

### 1b. Hidden tools — `HIDDEN_TOOL_NAMES` / `HIDDEN_TOOLS` — **4**

Registered in the same registry, deliberately not listed in CLI help / `BUILTIN_TOOL_HELP`.

| # | Tool name | Function | Defining source file |
|---|---|---|---|
| 31 | `think` | Internal reasoning / thinking tool (`ThinkTool`) | `tools/think.ts` |
| 32 | `yield` | Terminate a structured subagent run / yield a result (`YieldTool`) | `tools/yield.ts` |
| 33 | `goal` | Goal-mode tool (`GoalTool`; active only when goal mode is enabled) | `goals/tools/goal-tool.ts` |
| 34 | `video_read` | Read/analyse video (`VideoReadTool`; active only for models supporting video read) | `tools/video-read.ts` |

### Headline registered count

| Count | Value |
|---|---|
| **Registered tools, total (built-in + hidden)** | **34** (30 built-in + 4 hidden) |
| …of which on by default | 15 (`read, edit, write, bash, grep, glob, eval, task, wait, todo, ask, web_search, lsp, ast_edit, debug`) — plus `find` conditionally "detected", and 14 off by default |

This 34 is the canonical registry count. Everything in §2 below is real tool-shaped
behaviour that is **not** in `BUILTIN_TOOLS`/`HIDDEN_TOOLS` and must not be folded into 34.

---

## 2. Unregistered tool-behaviour classes (NOT in the 34)

### 2a. The prior Python-port record's 6 classes — upstream counterparts

The prior record found 6 tool-like classes in the Python port that were not registered
tools. In this upstream TypeScript source, **four of the six have been promoted into the
registry** — a port-fidelity-relevant divergence, flagged, not smoothed over:

| Prior-port class | Upstream counterpart in this source | Registered upstream? |
|---|---|---|
| ast-grep search | `ast_grep` (`tools/ast-grep.ts`) | **Yes** — built-in #4 (off by default) |
| ast-grep rewrite | `ast_edit` (`tools/ast-edit.ts`) | **Yes** — built-in #5 |
| checkpoint | `checkpoint` (`tools/checkpoint.ts`) | **Yes** — built-in #15 (off by default) |
| rewind | `rewind` (`tools/checkpoint.ts`) | **Yes** — built-in #16 (off by default) |
| context notes | `context_notes` + `new_context` (`tools/context-notes.ts`) | **Yes** — built-ins #17, #18 (off by default) |
| managed skills | `manage_skill` (`tools/manage-skill.ts`) + the managed-skills subsystem (`autolearn/managed-skills.ts`, `/skills learned|forget`) | **Yes** — built-in #30 (off by default); the auto-learn/managed-skill store itself remains a subsystem, not a tool |

So upstream there is **no** residual unregistered class for those six: anyone re-porting
from the Python record should expect them as first-class registered tools here.

### 2b. Genuinely unregistered tool-behaviour classes in this source

| # | Class | Names / members (as read) | Where defined | Why not in the 34 |
|---|---|---|---|---|
| U1 | Special / staged-action tools | `resolve`, `reject`, `propose`, `report_issue` | `tools/resolve.ts` (`specialToolCommands()`), names in `tools/special-tools.ts` + `tools/details/resolve.ts` + `tools/report-issue-command.ts` | Run as **bash tool-commands** while `bash` is on; presented top-level only when `bash` is off / they apply. `report_issue` only when AutoQA is enabled. Never in `BUILTIN_TOOLS`. |
| U2 | Vibe-mode tools | `vibe_spawn`, `vibe_send`, `vibe_wait`, `vibe_kill`, `vibe_list` (5) | `tools/vibe.ts` (`createVibeTools()`) | Ephemeral tools installed only while `/vibe` mode is active (added in `registry.ts` createTools path, outside the factory maps). |
| U3 | Settings-gated custom tools | `generate_image`, `tts` (2) | `tools/image-gen.ts` (`imageGenTool`), `tools/tts.ts` (`ttsTool`); installed in `sdk.ts` (`reconcileSettingsGatedCustomTools`, gated by `generateImage` / `speechgen` settings) | `CustomTool` objects installed via the SDK path, not the built-in registry. |
| U4 | Advisor tool | `advise` (1) | `advisor/advise-tool.ts` (`AdviseTool`); instantiated in `session/session-advisors.ts` | Only ever given to the advisor (reviewer) session, never to the primary agent's registry. |
| U5 | Eval preludes (facades inside `eval`, not tools) | `browser`, `computer`, `dsm`, `ratchet`, `archive`, `commit` (6) | `tools/browser/prelude-definition.ts`, `tools/computer/prelude-definition.ts` (+ `tools/computer.ts`), `disasm/prelude-definition.ts`, `ratchet/prelude-definition.ts`, `archive/prelude-definition.ts`, `commit/selective/prelude-definition.ts`; assembled in `sdk.ts` `getEvalPreludes()` | Exposed as JS/Python globals inside `eval` cells, gated by settings (browser/computer are the two *mentionable* preludes, `eval/mentionable-preludes.ts`). This is how browser automation and desktop/computer control exist with **no** `browser` or `computer` tool in the registry. |
| U6 | Internal subagent tool sets | Autoresearch (4): `init_experiment`, `log_experiment`, `run_experiment`, `update_notes`. Commit-agentic (8): `analyze_files`, `git_file_diff`, `git_hunk`, `git_overview`, `propose_changelog`, `propose_commit`, `recent_commits`, `split_commit` | `autoresearch/tools/*.ts`; `commit/agentic/tools/*.ts` | Scoped to their own internal agentic loops (autoresearch / commit drafting); not offered to the main session. |
| U7 | Dynamic / external tool surfaces (class only, uncountable from source) | MCP server tools (`mcp__<server>_<tool>`), extension tools, custom tools (`extensibility/custom-tools`), plugin tools | `mcp/`, `extensibility/`, `tools/builtin-names.ts` (`isMCPToolName`) | Names/counts are runtime-determined by connected servers/extensions; no source-defined list exists to count. |

Also noted, not a tool class: **tool-commands transport** (`tools/tool-commands.ts`) —
discoverable built-ins can be *demoted* from top-level presentation and run as bare
commands inside `bash` (`<tool> --help`, `<tool> args…`). It changes presentation, not
the registry; `bash`, `todo`, `yield`, `ask`, `grep`, `web_search` are pinned top-level.

---

## 3. Skills / prompt / command packs

Upstream Omp does **not** ship a bundled product skill library in `packages/`. Skills are a
*discovery* mechanism: `SKILL.md` files (YAML frontmatter `name` + `description`, Markdown
body) loaded from filesystem providers, a registry (skills.omp.sh, via `skillshare/`), and
auto-learned "managed" skills (`autolearn/`) — see `extensibility/skills.ts`. What actually
exists **in this source tree** is:

### 3a. `SKILL.md` skills in-tree — **3 product/repo + 20 test-fixture = 23 files**

| # | Skill name | Location | Format |
|---|---|---|---|
| 1 | `semantic-compression` | `.omp/skills/semantic-compression/SKILL.md` | `SKILL.md` (YAML frontmatter + Markdown); no scripts |
| 2 | `system-prompts` | `.omp/skills/system-prompts/SKILL.md` (+ sibling `small-models.md`) | `SKILL.md` + 1 supporting `.md` |
| 3 | `tool-prompt-optimization` | `.omp/skills/tool-prompt-optimization/SKILL.md` (+ `scripts/probe.ts`, `scripts/probe-builtin.ts`) | `SKILL.md` + 2 TypeScript scripts |

These 3 live in the repo's own project `.omp/` directory — they are this repo's
development skills for working on Omp itself, **not** a shipped user skill pack.
That distinction is an ambiguity flag (§5), not a judgement call made silently.

Test-only `SKILL.md` files — **20, excluded from the skill count, listed so they are
neither padded into it nor silently dropped**:

| Group | Count | Location |
|---|---|---|
| Plain fixtures | 9 | `packages/coding-agent/test/fixtures/skills/` — `valid-skill`, `consecutive-hyphens`, `invalid-name-chars`, `long-name`, `missing-description`, `name-mismatch`, `no-frontmatter`, `unknown-field`, `nested/child-skill` (several are deliberately *invalid* skills for loader tests) |
| Collision fixtures | 10 | `packages/coding-agent/test/fixtures/skills-collision/` — repeated `calendar`, `foo`, `foo-raw`, `squat` skills designed to collide |
| Marketplace fixture | 1 | `packages/coding-agent/test/marketplace/fixtures/valid-marketplace/plugins/hello-plugin/skills/greet/SKILL.md` (`greet`) |

### 3b. Repo-local command packs — **5**

| Name | Location | Format |
|---|---|---|
| `cleanup` | `.omp/commands/cleanup.md` | Markdown prompt command |
| `fix-issues` | `.omp/commands/fix-issues.md` | Markdown prompt command |
| `release` | `.omp/commands/release.md` | Markdown prompt command |
| `review-prs` | `.omp/commands/review-prs.md` | Markdown prompt command |
| `triage` | `.omp/commands/triage.md` | Markdown prompt command |

Same caveat as 3a: project-local to this repo (`.omp/commands/`), in the user/project
command format the product loads, but authored for maintaining Omp itself.

### 3c. Bundled custom-command packs shipped in the product — **3**

| Name | Location | Format |
|---|---|---|
| `annotate` | `packages/coding-agent/src/extensibility/custom-commands/bundled/annotate/` (`command.ts`, prompts `file-review.md`, `text-review.md`, `text-summary.md`) | TypeScript command + Markdown prompts |
| `ci-green` | `packages/coding-agent/src/extensibility/custom-commands/bundled/ci-green/` (`index.ts`; template `prompts/ci-green-request.md`) | TypeScript command + Markdown prompt |
| `review` | `packages/coding-agent/src/extensibility/custom-commands/bundled/review/` (`index.ts`, prompt `prompts/annotations.md`) | TypeScript command + Markdown prompt |

### 3d. Agent-definition prompt packs — **7** (prompt packs, not skills)

`packages/coding-agent/src/prompts/agents/`, all Markdown: `frontmatter.md`, `init.md`,
`model-mention.md`, `reviewer.md`, `scout.md`, `security-reviewer.md`, `task.md`.
These define subagent personas for the `task` tool; they are not `SKILL.md` skills and are
counted separately.

### Skill count — headline

| Definition | Count |
|---|---|
| **In-tree `SKILL.md` skills, non-test** | **3** (all repo-local dev skills in `.omp/skills/`) |
| Bundled product `SKILL.md` skills shipped in `packages/` | **0** — skills are discovered/installed/managed at runtime, not bundled |
| Test-fixture `SKILL.md` (excluded above) | 20 |
| Command packs, for completeness | 5 repo-local (`.omp/commands/`) + 3 bundled product packs (§3c) |

Supporting (not skills): the skill *system prompts* `packages/coding-agent/src/prompts/skills/autoload.md`
and `user-invocation.md` (2 files, loader templates), and docs examples under
`docs/skills/examples/` (hello-extension, mini-marketplace, safety-hook — extension/
marketplace authoring examples, not skills).

---

## 4. Provider wires and other non-tool surfaces (named as classes only — NOT counted as tools)

| Class | Evidence in source |
|---|---|
| Provider wires (LLM APIs) — 18 `KnownApi` values | `packages/catalog/src/types.ts`: `openai-completions`, `openai-responses`, `openrouter`, `openai-codex-responses`, `azure-openai-responses`, `anthropic-messages`, `bedrock-converse-stream`, `google-generative-ai`, `google-vertex`, `google-interactions`, `kiro-api`, `ollama-chat`, `cursor-agent`, `factory-droid-agent`, `gitlab-duo-agent`, `devin-agent`, `antigravity-acp`, `apple-foundation-models`. Implementations in `packages/ai/src/providers/` (plus non-chat runners: embeddings, rerank, speech/TTS, transcription/STT, images, video, web-search grounding — `packages/ai/src/{embeddings,rerank,speech,transcription,images,video}` and catalog `MODEL_KINDS`). |
| MCP client surface | `packages/coding-agent/src/mcp/` — connects external MCP servers; their tools arrive dynamically (class U7). |
| Extensions / custom tools / hooks / plugins / marketplaces | `packages/coding-agent/src/extensibility/` (`custom-tools`, `custom-commands`, `extensions`, `hooks`, `plugins`) and the skillshare/marketplace subsystem (`skillshare/`). |
| Slash commands & CLI commands | `packages/coding-agent/src/slash-commands/` (builtin registry incl. `/skills`) and `packages/coding-agent/src/cli/commands/` + `commands/` (~60 CLI command files listed) — user/operator surfaces, not agent tools. |
| Internal URL schemes | `internal-urls/` — `help://` (incl. `help://eval/<prelude>`), `skill://`, `local://`, `history://` style resolvers feeding `read`. |
| Session / collab / daemon transports | `collab/`, `daemon/`, `irc/`, `ssh/`, ACP (`commands/acp.ts`, `tools/acp-bridge.ts`), browser-relay (`packages/browser-relay/`) — transport surfaces, not tools. |
| Memory backends | `memory-backend/`, `mnemopi/` (`packages/mnemopi`, incl. its own MCP tools file `src/mcp-tools.ts` — a separate package surface, not coding-agent tools), `hindsight/`, `memories/`. |
| Native / Rust layer | `packages/natives/`, `crates/` — performance/native helpers behind the TS tools. |

---

## 5. Ambiguities and flags

1. **Version skew (highest importance):** source is 19.6.1, installed binary is 19.8.15.
   Any re-port built from this census targets the older source, not the running binary.
2. **Prior-port 6 classes are registered upstream** (§2a) — the Python port's
   "unregistered" classification does not carry over. Conversely the genuinely
   unregistered upstream classes are U1–U7 (§2b), several of which (vibe, special,
   preludes) have no obvious counterpart in a naive registry-only census.
3. **Conditional registration:** 15 built-ins use `createIf` factories and the 5 memory
   tools are backend-gated; a live session's *active* tool set will usually be smaller
   than 34. 34 is the registry census, not a typical session's presented set — and with
   the tool-commands transport on, even active discoverable tools may be presented as
   bash commands rather than top-level tools.
4. **Skill count is definition-sensitive:** 3 is "non-test `SKILL.md` in this tree", and
   all 3 are the repo's own dev skills. If the commission intends "skills a user gets
   from the product", the honest source answer is **0 bundled** — the product discovers,
   installs (skills.omp.sh) and auto-learns skills at runtime. The 5 `.omp/commands/`
   packs have the same repo-local caveat.
5. **Duplicates / shared files, flagged not double-counted:** `checkpoint`+`rewind` share
   `tools/checkpoint.ts`; `context_notes`+`new_context` share `tools/context-notes.ts`.
   `search` and the Claude Code tool names are aliases, not tools. Test fixtures
   deliberately duplicate skill names (`calendar` ×4, `foo` ×3) — excluded as test-only.
6. **Dead/test-only check:** no second, dead tool registry was found — `tools/index.ts`
   re-exports the single `registry.ts`; `tools/essential-tools.ts` is a load-mode list
   (13 names, a subset of the 34), not another registry. Autoresearch/commit tool sets
   (U6) are live but loop-scoped. `packages/coding-agent/test/tools/` is test code and
   was not counted.
7. **Working tree:** the 2 untracked entries (§ header) include a cache directory
   (`python/robomp/.ruff_cache/`); calling both "dirty files" is the prior record's
   shorthand, not a literal description.
