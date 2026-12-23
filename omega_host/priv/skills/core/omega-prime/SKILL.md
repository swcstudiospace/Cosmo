# Omega Prime

## When to use Omega Prime

- Use this skill when the user sends a bare `/omega-...` message, asks what Omega Prime can run, or asks to run one of its checks, skills or routines from the local checkout at `~/workspace/Omega-Prime`.
- Omega Prime is Ove's single Python programming bot, originally built as a Grok Bot template. In Muse it runs as a local MCP tool host, not as a connected Grok account.

## How the slash commands work

- The `/omega-...` commands are not standalone prompts. Each one calls the `omega_command` tool on the `omega-prime` MCP server with the slash text verbatim, arguments included, and reports the tool result. Do not reimplement a command by calling underlying tools yourself.
- Besides the curated commands, every checked-in Omega Prime skill and routine has a generated command: `/omega-<skill>` loads that skill, `/omega-<routine>` runs or loads that routine, with `-skill` / `-routine` suffixes on name clashes. `/omega-help` lists every name.
- A sentence that merely mentions a command is prose, not a command. Only a message that is only the slash command (plus its arguments) goes to `omega_command`.
- An unknown name returns `unknown_command`; offer `/omega-help` instead of guessing a near name.

## Run a command through the connector

- Use the [Omega Prime connector](~/workspace/custom-connectors/custom.omega-prime/CONNECTOR.md): `list-tools` to prove the host is up, and `call-tool --name omega_command` with arguments `{"command": "/omega-..."}` to run one.
- Useful first commands: `/omega-help` (catalog), `/omega-onboard` (first run), `/omega-connectors` (what is not configured — never ask the user to paste a token), `/omega-python` (ruff + compileall check), `/omega-gates` (full suites), `/omega-desk` (desk status), `/omega-doctor` (doctor alone).

## Integrated skills, commands and routines

- All Omega Prime skills are integrated as Muse custom skills under `~/workspace/custom-skills/`, copied verbatim from the checkout on 2026-11-29 (manifest: `references/integration-manifest.json` in this skill's folder):
  - 28 core skills as `omega-<name>` — from `omega_prime/skills/` (for example `omega-code-review`, `omega-debugging`, `omega-python`, `omega-ultrathink`, `omega-gotxcot-uplift`, `omega-trackplan-dispatch`).
  - 47 Red Team pack skills as `omega-<name>` — from `omega_prime/redteam/pack/skills/` (`omega-black-*`, `omega-blue-*`, `omega-white-*`, `omega-tempest-*`, `omega-dark-purple`). The pack stays a distinct pack, as in the repo; its gateway family is off by default.
  - 13 prime-agent skills as `omega-prime-agent-<name>` — from `prime-agent/skills/`; these describe the Prime Agent / RLM harness surface and apply when the native runtime is in play.
- The full slash-command catalog (62 commands, with a one-line description each) and the 7 routines (connectors, desk-lead, nightly, onboard, python-clean, sweep, ultrathink) are indexed in `references/commands-and-routines.md` in this skill's folder.
- When a copied skill and the live checkout disagree, the checkout wins: re-copy from `~/workspace/Omega-Prime` rather than editing the copy.

## Limits

- Prime capability families (harness, goals, heartbeat, autonomous, kernel, rlm, messaging) are off by default and stay off unless the user turns a family on in `omega-prime.json` in the checkout.
- Grok account attachment, model providers and the X / Telegram / Discord seats need their own credentials and configuration on the seat side. A local `/omega-help` result proves the tool host, not a live provider.
- The native Rust / Prime runtime (`prime-agent/` submodule, PyO3 bridge) is optional for the core Python host. Do not present Rust parity tests as a local gate.

## Available connectors

- [Omega Prime](~/workspace/custom-connectors/custom.omega-prime/CONNECTOR.md) for the local MCP tool host, its verified commands and its allowlist.

- Use `muse.connector_search` to find other connectors and `muse.skill_search` to find related skills.
