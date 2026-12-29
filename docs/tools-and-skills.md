# Tools and skills

## The kept tool surface

The host serves exactly the tools in `CosmoHost.KeptTools` — enumerable live
via `KeptTools.tools()`. Anything not on the list is refused, by name, with
the refusal as the answer; archived tools do not come back by being asked
for. The surface is seventeen tools in four groups:

**Quality gates** — `qua_gates_run`, `qua_secret_scan`,
`qua_supply_chain_check`.

**Desk reads** — `lead_roster_status`, `lead_doctor`, `lead_brief`,
`lead_receipt_check`, `omega_capacity`, `durable_status`, `cron_jobs_list`.

**Ultrathink reads** — `ult_status`, `ult_ship_assess`, `ult_sessions_list`,
`ult_session_get`.

**Bounded actions** — `skill_read`, `forge_run`, `dispatch`:

- `skill_read` serves a carried skill by id, with its manifest metadata,
  sha256-verified against the manifest (see *Skills* below).
- `forge_run` runs a forge trial that stays shadow/quarantined — it never
  promotes.
- `dispatch` originates a work order through the Session Provider seam:
  in-flight bound 3, idempotency-deduplicated, store-and-forward.

Reads that disclose findings, session contents or host state are served to
primary sessions only. Every invocation writes invocation telemetry before
it returns. Every served invocation returns through the structured-output
envelope described in [Architecture](architecture.md).

### The connector surface

The web layer routes the surface for the Muse connector at
`GET /tools` and `POST /tools/run` (`CosmoHostWeb.ConnectorController`,
behind the `ConnectorAuth` plug). Admission is narrower than the host
surface: the `COSMO_CONNECTOR_ALLOW` allowlist (set in the host environment)
admits the fourteen read tools to the connector. The three bounded actions
are served by the host but are not in the connector allowlist. Tool names
are host-native and predate the Cosmo naming — `omega_capacity` is a served
name, kept because renaming a wire identifier breaks its consumers.

### Skill writing, harness entries and deferred tools

`skill_manage`, `manage_skill` and `skill_view` keep skills written at run
time under `~/.omega-host/skills`. Carried skills stay read-only and their
names cannot be reused. `harness_upsert`, `harness_get`, `harness_list`,
`harness_delete`, `harness_refine` and `harness_rollback` keep supplemental
entries under `~/.omega-host/harness-state`: per session by default, shared
with `global_`. A refinement needs evidence quoted from its trajectory and can
be rolled back. Every write is approval-required. Nothing here is added to the
system prompt.

The agent does not load every served tool. `tool_search` and `tool_describe`
look through the rest (`CosmoHost.ToolCatalogue`), and `tool_call` runs one.
Every `tool_call` asks the operator and works only in the operator's primary
session. It takes only catalogued arguments and none that says who acted.
`qua_receipt_approve`, `qua_contract_ack` and `store_tags_set` are not
callable that way, because their records say a person approved or confirmed.

### Agent protocols

`mcp_tools` lists and `mcp_call` calls the tools of an MCP server named in
`COSMO_MCP_SERVERS`. `a2a_discover`, `a2a_task` and `a2a_send` are a client of
the Agent2Agent protocol (1.0) for the peers named in `COSMO_A2A_AGENTS`, a JSON
object of name to `{"url", "token_env"}`. With neither set, none of them reaches
anything. `mcp_tools`, `mcp_call` and `a2a_send` are approval-required. Cosmo
does not serve A2A or ACP, and has no ACP client.

## Skills

Cosmo's skills are **data**: `SKILL.json` files under
`cosmo_host/priv/skills/`, with XML-tagged body sections, carried in packs:

| Pack | Skills |
| --- | --- |
| commands | 19 |
| core | 33 |
| prime-agent | 13 |
| prompts | 2 |
| quantum-rainforest | 25 |
| redteam | 47 |
| roster | 1 |
| trading | 7 |

147 entries in total, recorded in `cosmo_host/priv/skills/manifest.json`
(carry version 2.0.0) with each file's sha256 and byte size. The manifest is
regenerated — never hand-edited — by `mix skills.build`, which also
validates: a commands-pack skill's body must contain the exact positive call
form (the `omega_command` tool of the cosmo MCP server, with `command` set
to its `/omega-<name>` command), outside HTML comments and not under a
negation, or the build raises. Carried data stays honest: edit a skill and
the manifest must be regenerated in the same change, or verification fails.

The loader (`CosmoHost.Skills`) also carries the estate's history: legacy
omega-prefixed skill ids are de-prefixed on load, so old references resolve
to the same skills. Those strings are the legacy data itself, not current
naming.

The quantum-rainforest pack's 25 entries carry the 21 Quantum Rainforest
foundation levels of CognitiveOS, together with the pack's cognitiveos,
ETD, foundations and tag-registry entries — carried as JSON/XML data like
every other skill: reference material the host serves, not code it
executes.

## A naming note: the two Forges

This repository contains a **tool forge**: `CosmoHost.Forge` (`forge.ex` with
`forge/registry`, `store`, `spec`, `trial`, `runs`, `verifier`, and the
runner in `priv/forge/`) — Cosmo's own machinery for drafting, trialling and
registering new tools, whose records live in the ledger's
`continuum_forge_registry` and `continuum_forge_runs` tables, and whose
served face is `forge_run`. It is not the estate's separate Forge **review**
product, and it is not named after it; the shared word is a collision the
estate lives with, recorded here so the documentation never conflates them.
Provenance strings from the forge-bot lineage (`FORGE_COMMIT`, the
`kernel/sources.toml` record) are historical facts and are kept as written.
