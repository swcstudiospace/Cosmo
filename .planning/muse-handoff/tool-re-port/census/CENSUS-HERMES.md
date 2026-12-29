# Census — Hermes Agent (from source)

## Provenance / observed state

| Item | Value (as observed on Texas) |
|---|---|
| Repo | `/home/administrator/src/repos/hermes-agent` (Texas, via `~/workspace/vps-ssh/texas-ssh.sh`) |
| Origin | `https://github.com/NousResearch/hermes-agent.git` |
| Branch | `main` |
| HEAD | `110042b2e12d77f5cc069a0c19311c8105ae614d` (short `110042b2e12`), 2026-12-25 15:18:40 +0530, "fix(relay): respect explicit failed=False deferrals and fallback empty Codex exception messages" |
| Working tree | Clean (`git status --porcelain` = 0 lines); branch reported behind `origin/main` by 607 commits, fast-forwardable — census is of this pinned HEAD, not of upstream tip |
| Language | Python |
| Method | Static source census: `tools/registry.py` (`_TOOL_MODULES`, `registry.register()`), `tools/toolsets.py` (`TOOLSETS`, `_HERMES_CORE_TOOLS`), the tool modules themselves, `plugins/**/plugin.yaml` + `ctx.register_tool()` call sites, `plugins/platforms/*/adapter.py`, and `find -name SKILL.md`. `python3 scripts/check_tool_discovery.py` was run and returned `OK` (the repo's own guard that `_TOOL_MODULES` and the modules that register at import agree). No runtime import was possible (system python3 lacks `ruamel.yaml` etc., no venv present), so no count below rests on a live registry dump. |
| Date of census | 2026-12-29 (Australia/Sydney) |

## Headline counts

| Count | Number | What it counts |
|---|---|---|
| **Built-in registry tools** | **60** | Distinct tool names registered by `registry.register()` in the 38 modules listed in `tools/registry.py::_TOOL_MODULES` |
| **In-tree plugin tools** | **8** | Distinct tool names registered by `ctx.register_tool()` in bundled plugins under `plugins/` (code present in this repo) |
| **Total tools defined in this source tree** | **68** | 60 + 8. This is the headline tool count. It excludes the 3 tool-search bridge tools, all runtime MCP tools, and all external plugin-catalog tools (see "Non-tool / tool-like surfaces" — listed separately, never folded in) |
| Registry toolsets (distinct `toolset=` values on built-in registrations) | 28 | See §1 note |
| Static toolsets (`tools/toolsets.py::TOOLSETS`) | 49 | Named groups/bundles a session or platform selects; includes composites and platform bundles that contain no new tools. See §2 |
| `_HERMES_CORE_TOOLS` | 41 | The shared core list most platform bundles are built from (`tools/toolsets.py`) |
| Platform adapters under `plugins/platforms/` | 21 | See §3 |
| Skills, bundled (`skills/**/SKILL.md`) | 43 | See §4 |
| Skills, optional (`optional-skills/**/SKILL.md`) | 142 | See §4 |
| **Skills, total in tree** | **185** | 43 + 142; verified by `find . -name SKILL.md -not -path './.git/*' \| wc -l` = 185, with no `SKILL.md` anywhere else in the tree |

"Tools" and "toolsets" count different things: a *tool* is one named function schema registered in the registry; a *toolset* is a named selection of tools (several toolsets are aliases, subsets, composites of other toolsets, or per-platform bundles of the same core tools).

---

## 1. Tools — built-in registry tools (60)

Registration machinery: each module in `tools/registry.py::_TOOL_MODULES` (38 modules) calls `registry.register(name=…, toolset=…, schema=…, handler=…)` at import. Grouped below by the registry `toolset=` value actually passed at registration (which does not always equal the static toolset name in §2 — see Ambiguities).

| Tool | Function (one line) | Registry toolset | Defining source file |
|---|---|---|---|
| `web_search` | Search the web | web | `tools/web_tools.py` |
| `web_extract` | Extract readable content from web URLs | web | `tools/web_tools.py` |
| `vision_analyze` | Analyse an image with a vision model | vision | `tools/vision_tools.py` |
| `video_analyze` | Analyse/understand a video | video | `tools/vision_tools.py` |
| `browser_cdp` | Raw Chrome DevTools Protocol access to the browser | browser-cdp | `tools/browser_cdp_tool.py` |
| `browser_dialog` | Handle browser dialogs (alert/confirm/prompt) | browser-cdp | `tools/browser_dialog_tool.py` |
| `browser_exec` | Drive a real browser with Python over CDP (navigate, click, type, extract, screenshots) | browser-use | `tools/browser_use_cli.py` |
| `browser_vault` | Browser credential vault logins (e.g. 1Password/Bitwarden-backed fill/enter_code) | browser | `tools/browser_vault_tool.py` |
| `read_file` | Read a file | file | `tools/builtin/files/tool.py` |
| `write_file` | Write/create a file | file | `tools/builtin/files/tool.py` |
| `patch` | Patch a file (with fuzzy matching) | file | `tools/builtin/files/tool.py` |
| `search_files` | Search file contents and file names | file | `tools/builtin/files/tool.py` |
| `terminal` | Execute terminal commands | terminal | `tools/terminal_tool.py` |
| `process_manage` | Manage background processes | terminal | `tools/process_manage_tool.py` |
| `skills_list` | List available skills | skills | `tools/skills_tool.py` |
| `skill_view` | View one skill's full content | skills | `tools/skills_tool.py` |
| `skill_manage` | Create, edit and manage skill documents | skills | `tools/skill_manager_tool.py` |
| `memory` | Persistent memory across sessions (personal notes + user profile) | memory | `tools/memory_tool.py` |
| `session_search` | Search and recall past conversations, with summarisation | session_search | `tools/session_search_tool.py` |
| `delegate_task` | Spawn a subagent with isolated context for a subtask | delegation | `tools/delegate_task_tool.py` |
| `execute_code` | Run a Python script that calls tools programmatically | code_execution | `tools/code_execution_tool.py` |
| `cronjob_manage` | Create, list, update, pause, resume, remove and run scheduled cron jobs | cronjob | `tools/cronjob_tools.py` |
| `todo_list` | Plan and track tasks for multi-step work | todo | `tools/todo_tool.py` |
| `text_to_speech` | Convert text to speech audio | tts | `tools/tts_tool.py` |
| `image_generate` | Generate/edit an image | image_gen | `tools/image_generation_tool.py` |
| `video_generate` | Generate a video (text-to-video / image-to-video / reference-to-video) | video_gen | `tools/video_generation_tool.py` |
| `computer_use` | Desktop control via cua-driver (screenshot, mouse, keyboard, scroll, drag) | computer_use | `tools/computer_use_tool.py` |
| `clarify` | Ask the user a clarifying question (multiple-choice or open-ended) | clarify | `tools/clarify_tool.py` |
| `manage_connections` | Discover remote connectors, check/connect accounts, authorisation links | connections | `tools/connectors/tool.py` |
| `manage_catalog` | Desktop catalog plugin/skill install requests via the approval card | catalog | `tools/connectors/tool.py` |
| `desktop_project` | Create/switch named Desktop Projects workspaces (GUI sessions only) | project | `tools/project_tools.py` |
| `setup_beat` | First-run onboarding card beat (onboarding chat only) | onboarding | `tools/setup_beat_tool.py` |
| `read_terminal` | Read the desktop in-app terminal pane | desktop_ui | `tools/read_terminal_tool.py` |
| `close_terminal` | Close the desktop in-app terminal pane | desktop_ui | `tools/close_terminal_tool.py` |
| `read_window_below` | Read the window below the current desktop window | desktop_ui | `tools/read_window_tool.py` |
| `focus_pane` | Reveal/focus a desktop pane | desktop_ui | `tools/focus_pane_tool.py` |
| `desktop_preview` | Open a preview in the desktop app | desktop_ui | `tools/preview_tool.py` |
| `drive_preview` | Interact with (drive) a desktop preview | desktop_ui | `tools/drive_preview_tool.py` |
| `annotate_preview` | Annotate a desktop preview element | desktop_ui | `tools/annotate_preview_tool.py` |
| `react_to_message` | Add a reaction to a message (desktop UI) | desktop_ui | `tools/react_to_message_tool.py` |
| `gui_tour` | Run a guided GUI tour | desktop_ui | `tools/tour_tool.py` |
| `show_tip` | Show a tip in the desktop UI | desktop_ui | `tools/tip_tool.py` |
| `set_theme` | Set the desktop UI theme/appearance | desktop_ui | `tools/set_theme_tool.py` |
| `discord` | Discord read/participate (fetch messages, search members, create threads, …) | discord | `tools/discord_tool.py` |
| `discord_admin` | Discord server management (list channels/roles, pin messages, assign roles, …) | discord_admin | `tools/discord_tool.py` |
| `kanban_show` | Show one kanban task | kanban | `tools/kanban_tools.py` (table `_TOOLS`; schemas `tools/kanban_tools_schemas.py`) |
| `kanban_list` | List kanban tasks (orchestrator-only) | kanban | `tools/kanban_tools.py` |
| `kanban_complete` | Mark a kanban task complete with a structured handoff | kanban | `tools/kanban_tools.py` |
| `kanban_block` | Block a kanban task for human input | kanban | `tools/kanban_tools.py` |
| `kanban_schedule` | Schedule a kanban task | kanban | `tools/kanban_tools.py` |
| `kanban_request_review` | Put a kanban task into first-class review | kanban | `tools/kanban_tools.py` |
| `kanban_request_changes` | Return a kanban task from review with requested changes | kanban | `tools/kanban_tools.py` |
| `kanban_heartbeat` | Heartbeat a kanban task during a long operation | kanban | `tools/kanban_tools.py` |
| `kanban_comment` | Comment on a kanban task thread | kanban | `tools/kanban_tools.py` |
| `kanban_attach` | Attach a file to a kanban task | kanban | `tools/kanban_tools.py` |
| `kanban_attach_url` | Attach a URL to a kanban task | kanban | `tools/kanban_tools.py` |
| `kanban_attachments` | List a kanban task's attachments | kanban | `tools/kanban_tools.py` |
| `kanban_create` | Create a kanban task (orchestrator fan-out) | kanban | `tools/kanban_tools.py` |
| `kanban_unblock` | Unblock a kanban task (orchestrator-only) | kanban | `tools/kanban_tools.py` |
| `kanban_link` | Link kanban tasks (parent/child dependency) | kanban | `tools/kanban_tools.py` |

Count check: 43 single registrations + 15 kanban (one `registry.register()` inside a loop over the `_TOOLS` table in `tools/kanban_tools.py`) + 2 discord (one `registry.register()` inside a loop in `tools/discord_tool.py`) = **60**. Distinct registry `toolset=` values across these registrations: browser, browser-cdp, browser-use, catalog, clarify, code_execution, computer_use, connections, cronjob, delegation, desktop_ui, discord, discord_admin, file, image_gen, kanban, memory, onboarding, project, session_search, skills, terminal, todo, tts, video, video_gen, vision, web = **28**.

## 1b. Tools — in-tree plugin tools (8)

Registered via `PluginContext.register_tool()` (`hermes_cli/plugins_context.py`) when the bundled plugin loads; not in `_TOOL_MODULES`. These are part of the 68 total.

| Tool | Function (one line) | Toolset | Defining source file |
|---|---|---|---|
| `x_search` | Search X (Twitter) posts/threads via xAI's built-in x_search Responses tool | x_search | `plugins/web/xai/__init__.py` (schema/handler `plugins/web/xai/x_search.py`) |
| `xai_video_edit` | Edit a video with xAI video generation | video_gen | `plugins/video_gen/xai/__init__.py` |
| `xai_video_extend` | Extend a video with xAI video generation | video_gen | `plugins/video_gen/xai/__init__.py` |
| `a2a_discover` | Fetch another A2A agent's Agent Card / discover a peer agent | a2a | `plugins/platforms/a2a/tools.py` (table `_TOOLS`; declared in `plugins/platforms/a2a/plugin.yaml: provides_tools`) |
| `a2a_call` | Send a task/message to an A2A peer agent over JSON-RPC | a2a | `plugins/platforms/a2a/tools.py` |
| `a2a_list` | List configured A2A peers, persisted conversations and metrics | a2a | `plugins/platforms/a2a/tools.py` |
| `a2a_history` | Recall a persisted A2A conversation by context id | a2a | `plugins/platforms/a2a/tools.py` |
| `a2a_orchestrate` | Fan a task out to multiple A2A peers and aggregate replies | a2a | `plugins/platforms/a2a/tools.py` |

A generic mechanism also exists for out-of-tree / SDK plugins to register tools (`hermes_cli/plugin_sdk/activation.py` calls `ctx.register_tool()` for each tool in a plugin declaration) — it defines no tool names itself in this tree.

---

## 2. Toolsets — static `TOOLSETS` in `tools/toolsets.py` (49)

Counted by parsing the `TOOLSETS = {…}` dict literal (49 keys). Plugin, MCP and user-created toolsets are added to this at runtime and are not in this count.

| # | Toolset | Kind / note |
|---|---|---|
| 1 | `web` | web_search, web_extract |
| 2 | `search` | web_search only (subset of `web`) |
| 3 | `x_search` | plugin tool `x_search` (§1b) |
| 4 | `vision` | vision_analyze |
| 5 | `video` | video_analyze (opt-in) |
| 6 | `image_gen` | image_generate |
| 7 | `video_gen` | video_generate, xai_video_edit, xai_video_extend |
| 8 | `computer_use` | computer_use |
| 9 | `terminal` | terminal, process_manage |
| 10 | `skills` | skills_list, skill_view, skill_manage |
| 11 | `browser` | the `browser_*` core tools |
| 12 | `cronjob` | cronjob_manage |
| 13 | `file` | read_file, write_file, patch, search_files |
| 14 | `tts` | text_to_speech |
| 15 | `todo` | todo_list |
| 16 | `memory` | memory |
| 17 | `context_engine` | No static tools — runtime tools of the active context engine |
| 18 | `session_search` | session_search |
| 19 | `connections` | manage_connections |
| 20 | `project` | desktop_project (client-surface toolset) |
| 21 | `bot_room` | No static tools listed — verified Group Chat turn capabilities |
| 22 | `desktop_ui` | read_terminal, close_terminal, desktop_preview, drive_preview, annotate_preview, read_window_below, focus_pane, react_to_message, gui_tour, show_tip, set_theme (client-surface) |
| 23 | `onboarding` | setup_beat (desktop-platform only) |
| 24 | `catalog` | manage_catalog (desktop-platform only; client-surface) |
| 25 | `clarify` | clarify |
| 26 | `code_execution` | execute_code |
| 27 | `delegation` | delegate_task |
| 28 | `kanban` | the `kanban_*` core tools (see Ambiguity A2) |
| 29 | `discord` | discord (default-off) |
| 30 | `discord_admin` | discord_admin (default-off) |
| 31 | `debugging` | Composite: terminal/process_manage + includes web, file |
| 32 | `safe` | Composite: includes web, vision, image_gen; no terminal |
| 33 | `coding` | Posture: `_CODING_TOOLS` (core minus image_generate, text_to_speech, cronjob_manage, computer_use and all kanban) |
| 34 | `hermes-acp` | Coding posture minus clarify (editor integration) |
| 35 | `hermes-api-server` | Core minus text_to_speech, clarify, computer_use, kanban |
| 36 | `hermes-cli` | Platform bundle: all 41 `_HERMES_CORE_TOOLS` |
| 37 | `hermes-cron` | Platform bundle: core tools |
| 38 | `hermes-telegram` | Platform bundle: core tools |
| 39 | `hermes-discord` | Platform bundle: core tools + discord, discord_admin |
| 40 | `hermes-whatsapp` | Platform bundle: core tools |
| 41 | `hermes-slack` | Platform bundle: core tools |
| 42 | `hermes-signal` | Platform bundle: core tools |
| 43 | `hermes-bluebubbles` | Platform bundle: core tools |
| 44 | `hermes-email` | Platform bundle: core tools |
| 45 | `hermes-mattermost` | Platform bundle: core tools |
| 46 | `hermes-matrix` | Platform bundle: core tools |
| 47 | `hermes-sms` | Platform bundle: core tools |
| 48 | `hermes-webhook` | Only web_search, web_extract, vision_analyze, clarify (`_HERMES_WEBHOOK_SAFE_TOOLS`) |
| 49 | `hermes-gateway` | Composite: includes all `hermes-*` platform bundles above |

Also in the same file, outside `TOOLSETS`: `RETIRED_CORE_BUNDLES = {hermes-weixin, hermes-qqbot}` (2, deliberately not in `TOOLSETS` or any listing), and legacy alias groups in code (`web_tools`, `terminal_tools`, `vision_tools`, `image_tools`, `skills_tools`, `cronjob_tools`, `file_tools`, `tts_tools`).

`_HERMES_CORE_TOOLS` (41 names, verified by AST literal count): web_search, web_extract, terminal, process_manage, read_file, write_file, patch, search_files, vision_analyze, image_generate, skills_list, skill_view, skill_manage, browser_exec, browser_cdp, browser_dialog, browser_vault, text_to_speech, todo_list, memory, session_search, clarify, execute_code, delegate_task, cronjob_manage, kanban_show, kanban_list, kanban_complete, kanban_block, kanban_request_review, kanban_request_changes, kanban_heartbeat, kanban_comment, kanban_create, kanban_link, kanban_unblock, kanban_attach, kanban_attach_url, kanban_attachments, computer_use, manage_connections.

Top-level `toolsets.py` (repo root, 34 lines) and `model_tools.py` are shims/forwarders, not separate definitions.

---

## 3. Platform adapters — `plugins/platforms/` (21)

Every directory below contains both `adapter.py` and `plugin.yaml` (`kind: platform`); the list was verified with `find plugins/platforms -maxdepth 2 -name adapter.py` = 21 files. This settles the prior record's "12 of a claimed 21": **the real in-tree count is 21**.

| # | Adapter (directory = platform value) | Label (from `plugin.yaml`) | Location |
|---|---|---|---|
| 1 | `a2a` | A2A | `plugins/platforms/a2a/adapter.py` |
| 2 | `bluebubbles` | BlueBubbles (iMessage) | `plugins/platforms/bluebubbles/adapter.py` |
| 3 | `buzz` | Buzz | `plugins/platforms/buzz/adapter.py` |
| 4 | `discord` | Discord | `plugins/platforms/discord/adapter.py` |
| 5 | `email` | Email | `plugins/platforms/email/adapter.py` |
| 6 | `google_chat` | Google Chat | `plugins/platforms/google_chat/adapter.py` |
| 7 | `irc` | IRC | `plugins/platforms/irc/adapter.py` |
| 8 | `line` | LINE | `plugins/platforms/line/adapter.py` |
| 9 | `matrix` | Matrix | `plugins/platforms/matrix/adapter.py` |
| 10 | `mattermost` | Mattermost | `plugins/platforms/mattermost/adapter.py` |
| 11 | `ntfy` | ntfy | `plugins/platforms/ntfy/adapter.py` |
| 12 | `photon` | iMessage via Photon | `plugins/platforms/photon/adapter.py` |
| 13 | `raft` | Raft | `plugins/platforms/raft/adapter.py` |
| 14 | `signal` | Signal | `plugins/platforms/signal/adapter.py` |
| 15 | `simplex` | SimpleX Chat | `plugins/platforms/simplex/adapter.py` |
| 16 | `slack` | Slack | `plugins/platforms/slack/adapter.py` |
| 17 | `sms` | SMS (Twilio) | `plugins/platforms/sms/adapter.py` |
| 18 | `teams` | Microsoft Teams | `plugins/platforms/teams/adapter.py` |
| 19 | `telegram` | Telegram | `plugins/platforms/telegram/adapter.py` |
| 20 | `whatsapp` | WhatsApp | `plugins/platforms/whatsapp/adapter.py` |
| 21 | `whatsapp_cloud` | WhatsApp Business (Cloud) | `plugins/platforms/whatsapp_cloud/adapter.py` |

Not counted above (not under `plugins/platforms/`): the gateway's own non-plugin platform surfaces in `gateway/config.py::Platform` — `local`, `api_server`, `webhook`, `msgraph_webhook`, `relay` (relay adapter at `gateway/relay/adapter.py`) — and the 14-entry core platform registry in `hermes_cli/platforms.py::PLATFORMS` (cli, telegram, discord, slack, whatsapp, whatsapp_cloud, signal, bluebubbles, email, mattermost, matrix, webhook, api_server, cron), which is a toolset-binding table, not adapters.

---

## 4. Skills (185 total: 43 bundled + 142 optional)

Format for every skill below: **`SKILL.md`** — Markdown with YAML frontmatter (`name:`, `description:`, `version:`, …; verified on samples in both trees). Skill name = directory name, which matches the frontmatter `name:` in the samples checked. Category `DESCRIPTION.md` files in the category folders are category descriptions, not skills, and are not counted.

### 4a. Bundled skills — `skills/` (43)

| Skill | Location |
|---|---|
| `apple-notes` | `skills/apple/apple-notes/SKILL.md` |
| `apple-reminders` | `skills/apple/apple-reminders/SKILL.md` |
| `findmy` | `skills/apple/findmy/SKILL.md` |
| `imessage` | `skills/apple/imessage/SKILL.md` |
| `claude-code` | `skills/autonomous-ai-agents/claude-code/SKILL.md` |
| `codex` | `skills/autonomous-ai-agents/codex/SKILL.md` |
| `computer-use` | `skills/autonomous-ai-agents/computer-use/SKILL.md` |
| `hermes-agent` | `skills/autonomous-ai-agents/hermes-agent/SKILL.md` |
| `architecture-diagram` | `skills/creative/architecture-diagram/SKILL.md` |
| `ascii-video` | `skills/creative/ascii-video/SKILL.md` |
| `baoyu-infographic` | `skills/creative/baoyu-infographic/SKILL.md` |
| `claude-design` | `skills/creative/claude-design/SKILL.md` |
| `humanizer` | `skills/creative/humanizer/SKILL.md` |
| `manim-video` | `skills/creative/manim-video/SKILL.md` |
| `p5js` | `skills/creative/p5js/SKILL.md` |
| `popular-web-designs` | `skills/creative/popular-web-designs/SKILL.md` |
| `songwriting-and-ai-music` | `skills/creative/songwriting-and-ai-music/SKILL.md` |
| `sdlc-review` | `skills/devops/sdlc-review/SKILL.md` |
| `email-inbox-triage` | `skills/email/email-inbox-triage/SKILL.md` |
| `himalaya` | `skills/email/himalaya/SKILL.md` |
| `youtube-content` | `skills/media/youtube-content/SKILL.md` |
| `obsidian` | `skills/note-taking/obsidian/SKILL.md` |
| `document-to-action-items` | `skills/productivity/document-to-action-items/SKILL.md` |
| `maps` | `skills/productivity/maps/SKILL.md` |
| `meeting-action-items` | `skills/productivity/meeting-action-items/SKILL.md` |
| `microsoft-office` | `skills/productivity/microsoft-office/SKILL.md` |
| `pdf` | `skills/productivity/pdf/SKILL.md` |
| `product-price-monitor` | `skills/productivity/product-price-monitor/SKILL.md` |
| `teams-meeting-pipeline` | `skills/productivity/teams-meeting-pipeline/SKILL.md` |
| `weekly-review-planning` | `skills/productivity/weekly-review-planning/SKILL.md` |
| `arxiv` | `skills/research/arxiv/SKILL.md` |
| `competitor-news-monitor` | `skills/research/competitor-news-monitor/SKILL.md` |
| `grounded-citations` | `skills/research/grounded-citations/SKILL.md` |
| `xurl` | `skills/social-media/xurl/SKILL.md` |
| `codebase-inspection` | `skills/software-development/codebase-inspection/SKILL.md` |
| `dogfood` | `skills/software-development/dogfood/SKILL.md` |
| `github` | `skills/software-development/github/SKILL.md` |
| `requesting-code-review` | `skills/software-development/requesting-code-review/SKILL.md` |
| `simplify-code` | `skills/software-development/simplify-code/SKILL.md` |
| `spike` | `skills/software-development/spike/SKILL.md` |
| `systematic-debugging` | `skills/software-development/systematic-debugging/SKILL.md` |
| `test-driven-development` | `skills/software-development/test-driven-development/SKILL.md` |
| `blocked-page-recovery` | `skills/web/blocked-page-recovery/SKILL.md` |

### 4b. Optional skills — `optional-skills/` (142)

All locations are `optional-skills/<path>/SKILL.md`; the table gives the full path.

| Skill | Location |
|---|---|
| `agent-merge-conflict-arbiter` | `optional-skills/autonomous-ai-agents/agent-merge-conflict-arbiter/SKILL.md` |
| `antigravity-cli` | `optional-skills/autonomous-ai-agents/antigravity-cli/SKILL.md` |
| `blackbox` | `optional-skills/autonomous-ai-agents/blackbox/SKILL.md` |
| `dynamic-workflow` | `optional-skills/autonomous-ai-agents/dynamic-workflow/SKILL.md` |
| `grok` | `optional-skills/autonomous-ai-agents/grok/SKILL.md` |
| `opencode` | `optional-skills/autonomous-ai-agents/opencode/SKILL.md` |
| `openhands` | `optional-skills/autonomous-ai-agents/openhands/SKILL.md` |
| `evm` | `optional-skills/blockchain/evm/SKILL.md` |
| `hyperliquid` | `optional-skills/blockchain/hyperliquid/SKILL.md` |
| `solana` | `optional-skills/blockchain/solana/SKILL.md` |
| `one-three-one-rule` | `optional-skills/communication/one-three-one-rule/SKILL.md` |
| `ai-presenter-video` | `optional-skills/creative/ai-presenter-video/SKILL.md` |
| `anatomy` | `optional-skills/creative/anatomy/SKILL.md` |
| `archify` | `optional-skills/creative/archify/SKILL.md` |
| `ascii-art` | `optional-skills/creative/ascii-art/SKILL.md` |
| `auteur` | `optional-skills/creative/auteur/SKILL.md` |
| `baoyu-article-illustrator` | `optional-skills/creative/baoyu-article-illustrator/SKILL.md` |
| `baoyu-comic` | `optional-skills/creative/baoyu-comic/SKILL.md` |
| `brag` | `optional-skills/creative/brag/SKILL.md` |
| `brag-slim` | `optional-skills/creative/brag-slim/SKILL.md` |
| `comfyui` | `optional-skills/creative/comfyui/SKILL.md` |
| `concept-diagrams` | `optional-skills/creative/concept-diagrams/SKILL.md` |
| `creative-ideation` | `optional-skills/creative/creative-ideation/SKILL.md` |
| `design-md` | `optional-skills/creative/design-md/SKILL.md` |
| `draw-your-font` | `optional-skills/creative/draw-your-font/SKILL.md` |
| `dream-loop` | `optional-skills/creative/dream-loop/SKILL.md` |
| `excalidraw` | `optional-skills/creative/excalidraw/SKILL.md` |
| `heartmula` | `optional-skills/creative/heartmula/SKILL.md` |
| `hyperframes` | `optional-skills/creative/hyperframes/SKILL.md` |
| `impeccable` | `optional-skills/creative/impeccable/SKILL.md` |
| `ip-as-logo` | `optional-skills/creative/ip-as-logo/SKILL.md` |
| `kanban-video-orchestrator` | `optional-skills/creative/kanban-video-orchestrator/SKILL.md` |
| `meme-generation` | `optional-skills/creative/meme-generation/SKILL.md` |
| `mono-color` | `optional-skills/creative/mono-color/SKILL.md` |
| `pixel-art` | `optional-skills/creative/pixel-art/SKILL.md` |
| `pretext` | `optional-skills/creative/pretext/SKILL.md` |
| `simple-english` | `optional-skills/creative/simple-english/SKILL.md` |
| `sketch` | `optional-skills/creative/sketch/SKILL.md` |
| `social-media-content-calendar` | `optional-skills/creative/social-media-content-calendar/SKILL.md` |
| `system-atlas` | `optional-skills/creative/system-atlas/SKILL.md` |
| `tldraw-offline` | `optional-skills/creative/tldraw-offline/SKILL.md` |
| `unreal-mcp` | `optional-skills/creative/unreal-mcp/SKILL.md` |
| `jupyter-notebook` | `optional-skills/data-science/jupyter-notebook/SKILL.md` |
| `actual-setup` | `optional-skills/devops/actual-setup/SKILL.md` |
| `docker-management` | `optional-skills/devops/docker-management/SKILL.md` |
| `hermes-s6-container-supervision` | `optional-skills/devops/hermes-s6-container-supervision/SKILL.md` |
| `inference-sh-cli` | `optional-skills/devops/inference-sh-cli/SKILL.md` |
| `pinggy-tunnel` | `optional-skills/devops/pinggy-tunnel/SKILL.md` |
| `setup-wizard-generator` | `optional-skills/devops/setup-wizard-generator/SKILL.md` |
| `watchers` | `optional-skills/devops/watchers/SKILL.md` |
| `adversarial-ux-test` | `optional-skills/dogfood/adversarial-ux-test/SKILL.md` |
| `agentmail` | `optional-skills/email/agentmail/SKILL.md` |
| `3-statement-model` | `optional-skills/finance/3-statement-model/SKILL.md` |
| `comps-analysis` | `optional-skills/finance/comps-analysis/SKILL.md` |
| `dcf-model` | `optional-skills/finance/dcf-model/SKILL.md` |
| `excel-author` | `optional-skills/finance/excel-author/SKILL.md` |
| `lbo-model` | `optional-skills/finance/lbo-model/SKILL.md` |
| `merger-model` | `optional-skills/finance/merger-model/SKILL.md` |
| `polymarket` | `optional-skills/finance/polymarket/SKILL.md` |
| `pptx-author` | `optional-skills/finance/pptx-author/SKILL.md` |
| `stocks` | `optional-skills/finance/stocks/SKILL.md` |
| `minecraft-modpack-server` | `optional-skills/gaming/minecraft-modpack-server/SKILL.md` |
| `pokemon-player` | `optional-skills/gaming/pokemon-player/SKILL.md` |
| `fitness-nutrition` | `optional-skills/health/fitness-nutrition/SKILL.md` |
| `neuroskill-bci` | `optional-skills/health/neuroskill-bci/SKILL.md` |
| `fastmcp` | `optional-skills/mcp/fastmcp/SKILL.md` |
| `mcp-oauth-remote-gateway` | `optional-skills/mcp/mcp-oauth-remote-gateway/SKILL.md` |
| `mcporter` | `optional-skills/mcp/mcporter/SKILL.md` |
| `gif-search` | `optional-skills/media/gif-search/SKILL.md` |
| `songsee` | `optional-skills/media/songsee/SKILL.md` |
| `accelerate` | `optional-skills/mlops/accelerate/SKILL.md` |
| `chroma` | `optional-skills/mlops/chroma/SKILL.md` |
| `evaluating-llms-harness` | `optional-skills/mlops/evaluation/evaluating-llms-harness/SKILL.md` |
| `faiss` | `optional-skills/mlops/faiss/SKILL.md` |
| `flash-attention` | `optional-skills/mlops/flash-attention/SKILL.md` |
| `llama-cpp` | `optional-skills/mlops/inference/llama-cpp/SKILL.md` |
| `serving-llms-vllm` | `optional-skills/mlops/inference/serving-llms-vllm/SKILL.md` |
| `lambda-labs` | `optional-skills/mlops/lambda-labs/SKILL.md` |
| `modal` | `optional-skills/mlops/modal/SKILL.md` |
| `segment-anything-model` | `optional-skills/mlops/models/segment-anything-model/SKILL.md` |
| `nemo-curator` | `optional-skills/mlops/nemo-curator/SKILL.md` |
| `obliteratus` | `optional-skills/mlops/obliteratus/SKILL.md` |
| `peft` | `optional-skills/mlops/peft/SKILL.md` |
| `pytorch-fsdp` | `optional-skills/mlops/pytorch-fsdp/SKILL.md` |
| `pytorch-lightning` | `optional-skills/mlops/pytorch-lightning/SKILL.md` |
| `dspy` | `optional-skills/mlops/research/dspy/SKILL.md` |
| `saelens` | `optional-skills/mlops/saelens/SKILL.md` |
| `simpo` | `optional-skills/mlops/simpo/SKILL.md` |
| `slime` | `optional-skills/mlops/slime/SKILL.md` |
| `tensorrt-llm` | `optional-skills/mlops/tensorrt-llm/SKILL.md` |
| `torchtitan` | `optional-skills/mlops/torchtitan/SKILL.md` |
| `axolotl` | `optional-skills/mlops/training/axolotl/SKILL.md` |
| `unsloth` | `optional-skills/mlops/training/unsloth/SKILL.md` |
| `stripe-link-cli` | `optional-skills/payments/stripe-link-cli/SKILL.md` |
| `stripe-projects` | `optional-skills/payments/stripe-projects/SKILL.md` |
| `box` | `optional-skills/productivity/box/SKILL.md` |
| `canvas` | `optional-skills/productivity/canvas/SKILL.md` |
| `decision-questionnaire` | `optional-skills/productivity/decision-questionnaire/SKILL.md` |
| `google-workspace` | `optional-skills/productivity/google-workspace/SKILL.md` |
| `here-now` | `optional-skills/productivity/here-now/SKILL.md` |
| `live-dashboard` | `optional-skills/productivity/live-dashboard/SKILL.md` |
| `memento-flashcards` | `optional-skills/productivity/memento-flashcards/SKILL.md` |
| `property-listings` | `optional-skills/productivity/property-listings/SKILL.md` |
| `shop` | `optional-skills/productivity/shop/SKILL.md` |
| `siyuan` | `optional-skills/productivity/siyuan/SKILL.md` |
| `telephony` | `optional-skills/productivity/telephony/SKILL.md` |
| `bioinformatics` | `optional-skills/research/bioinformatics/SKILL.md` |
| `blogwatcher` | `optional-skills/research/blogwatcher/SKILL.md` |
| `darwinian-evolver` | `optional-skills/research/darwinian-evolver/SKILL.md` |
| `domain-intel` | `optional-skills/research/domain-intel/SKILL.md` |
| `drug-discovery` | `optional-skills/research/drug-discovery/SKILL.md` |
| `gitnexus-explorer` | `optional-skills/research/gitnexus-explorer/SKILL.md` |
| `llm-wiki` | `optional-skills/research/llm-wiki/SKILL.md` |
| `osint-investigation` | `optional-skills/research/osint-investigation/SKILL.md` |
| `parallel-cli` | `optional-skills/research/parallel-cli/SKILL.md` |
| `qmd` | `optional-skills/research/qmd/SKILL.md` |
| `research-paper-writing` | `optional-skills/research/research-paper-writing/SKILL.md` |
| `rss-feeds` | `optional-skills/research/rss-feeds/SKILL.md` |
| `scrapling` | `optional-skills/research/scrapling/SKILL.md` |
| `1password` | `optional-skills/security/1password/SKILL.md` |
| `godmode` | `optional-skills/security/godmode/SKILL.md` |
| `oss-forensics` | `optional-skills/security/oss-forensics/SKILL.md` |
| `sherlock` | `optional-skills/security/sherlock/SKILL.md` |
| `unbroker` | `optional-skills/security/unbroker/SKILL.md` |
| `web-pentest` | `optional-skills/security/web-pentest/SKILL.md` |
| `openhue` | `optional-skills/smart-home/openhue/SKILL.md` |
| `reddit-reading` | `optional-skills/social-media/reddit-reading/SKILL.md` |
| `ast-grep` | `optional-skills/software-development/ast-grep/SKILL.md` |
| `code-wiki` | `optional-skills/software-development/code-wiki/SKILL.md` |
| `grill-me` | `optional-skills/software-development/grill-me/SKILL.md` |
| `hermes-agent-skill-authoring` | `optional-skills/software-development/hermes-agent-skill-authoring/SKILL.md` |
| `inspecting-hermes-desktop-dom` | `optional-skills/software-development/inspecting-hermes-desktop-dom/SKILL.md` |
| `node-inspect-debugger` | `optional-skills/software-development/node-inspect-debugger/SKILL.md` |
| `pr-lens` | `optional-skills/software-development/pr-lens/SKILL.md` |
| `python-debugpy` | `optional-skills/software-development/python-debugpy/SKILL.md` |
| `rest-graphql-debug` | `optional-skills/software-development/rest-graphql-debug/SKILL.md` |
| `subagent-driven-development` | `optional-skills/software-development/subagent-driven-development/SKILL.md` |
| `cloudflare-temporary-deploy` | `optional-skills/web-development/cloudflare-temporary-deploy/SKILL.md` |
| `har-derived-api-client` | `optional-skills/web-development/har-derived-api-client/SKILL.md` |
| `page-agent` | `optional-skills/web-development/page-agent/SKILL.md` |
| `publish-site` | `optional-skills/web-development/publish-site/SKILL.md` |
| `scrollcraft` | `optional-skills/web-development/scrollcraft/SKILL.md` |

---

## 5. Non-tool / tool-like capability surfaces (NOT in the 68 count)

| Surface | What it is | Source |
|---|---|---|
| Tool-search bridge tools: `tool_search`, `tool_describe`, `tool_call` | 3 model-visible bridge schemas injected by the deferral layer in place of deferred tools; they are **not** `registry.register()` tools — they search/describe/invoke other tools | `tools/deferral.py::bridge_tool_schemas()`; names in `tools/tool_labels.py::BRIDGE_TOOL_NAMES` |
| MCP client (dynamic external tools) | At runtime, tools from configured external MCP servers are registered into the same registry under toolset `mcp-<server>` (alias via `registry.register_toolset_alias`); their names/count depend entirely on the user's configured servers, so no static count exists in this source | `tools/mcp/handlers.py` (`registry.register(...)` at line ~1341), `tools/mcp_tool_discovery.py`, `tools/mcp/` |
| Hermes-tools MCP server (Hermes as MCP server) | Exposes a curated subset of Hermes tools over stdio MCP to a Codex runtime, server name `hermes-tools`. `EXPOSED_TOOLS` = 19 names, all already counted in §1: web_search, web_extract, vision_analyze, image_generate, skill_view, skills_list, text_to_speech, kanban_complete, kanban_block, kanban_schedule, kanban_request_review, kanban_request_changes, kanban_comment, kanban_heartbeat, kanban_show, kanban_list, kanban_create, kanban_unblock, kanban_link | `agent/transports/hermes_tools_mcp_server.py` |
| ACP adapter surface | Agent Client Protocol server surface (editor integration; the `hermes-acp` toolset) — a protocol surface, not additional tools | `acp_adapter/` |
| External plugin catalog | 3,334 YAML manifests in `plugin-catalog/*.yaml` describing **external** plugins (code lives in other repos, e.g. `spotify` → `NousResearch/hermes-official-plugins`, declaring 7 `spotify_*` tools). Manifests only — no tool code in this tree, so none of their declared tools are counted. `_DEFAULT_OFF_TOOLSETS` in `tools/toolsets.py` still names a `spotify` toolset for such a catalog plugin | `plugin-catalog/` (3,334 `.yaml` files; 3,335 entries in the directory incl. non-YAML) |
| Bundled non-tool plugins | 95 `plugin.yaml` manifests under `plugins/` in total, most of which register providers, not tools: model-providers (38), web search providers, image_gen / video_gen providers, browser providers, dashboard_auth, memory providers, context_engine, cron_providers, delegation, etc. Only the 3 plugins in §1b register tools | `plugins/**/plugin.yaml` |
| Context-engine / memory-provider runtime tools | The `context_engine` toolset (§2) and memory plugins can expose tools supplied by the active engine/provider at runtime; no static names in this tree beyond the forwarding shim in `plugins/memory/__init__.py` | `tools/toolsets.py`, `plugins/context_engine/`, `plugins/memory/` |

---

## 6. Ambiguities flagged (not silently counted or dropped)

- **A1 — Registry toolset ≠ static toolset for browsers.** Registration uses three toolsets (`browser`, `browser-cdp`, `browser-use`) for browser_cdp/browser_dialog/browser_vault/browser_exec, while `TOOLSETS` has a single `browser` toolset. Both numbers are reported (28 registry toolsets vs 49 static toolsets).
- **A2 — `kanban_schedule` discrepancy.** `tools/kanban_tools.py` registers `kanban_schedule` (15 kanban tools), but `_HERMES_CORE_TOOLS` lists only 14 `kanban_*` names and omits `kanban_schedule`; the static `kanban` toolset is defined as "the `kanban_*` core tools", so `kanban_schedule` is registered but not in the core list. It *is* in the MCP server's `EXPOSED_TOOLS`. Counted as a tool (it is registered); flagged here.
- **A3 — `discord` / `discord_admin` registration shape.** Each registers with `toolset=` equal to its own tool name, inside a loop with dynamically built schemas (core vs admin action sets, intent/config-filtered at runtime). Counted as 2 tools.
- **A4 — Toolset-only names with no tool in this tree.** Static toolsets `x_search` and `video_gen` reference plugin tools (§1b); toolset `spotify` is named only in `_DEFAULT_OFF_TOOLSETS` and the external catalog — **no `spotify_*` tool is defined in this tree** and none is counted. Toolsets `context_engine` and `bot_room` list no static tools.
- **A5 — Retired bundles.** `hermes-weixin` and `hermes-qqbot` exist only in `RETIRED_CORE_BUNDLES`, explicitly excluded from `TOOLSETS` and listings; not counted in the 49.
- **A6 — Duplicate / shadow registrations.** `registry.register()` allows a same-name, same-toolset duplicate to overwrite silently (noted in `tools/registry.py` itself); no duplicate name was found among the registrations read. Test/eval-only registrations (`evals/tool_search/tool_search_livetest*.py`) and the plugin-validator stub (`hermes_cli/plugin_validate.py`) were excluded — they are not shipped tools.
- **A7 — Dynamic-schema tools.** `computer_use` and `discord`/`discord_admin` (and `delegate_task`'s description) use dynamic schema overrides, so their advertised schema varies at runtime; the tool names and counts do not.
- **A8 — HEAD is not upstream tip.** The clone is 607 commits behind `origin/main`; all counts are for HEAD `110042b2e12` only and will differ at upstream tip.
