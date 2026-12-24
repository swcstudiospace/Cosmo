# The skills system

Cosmo's skills are **data, not code**. The host carries skill,
prompt and command definitions as files, loads them from
`cosmo_host/priv/skills/`, and serves them (through
`CosmoHost.Skills` and the `skill_read` kept tool); nothing in the
host reimplements a skill as a function.

> Visual documentation planned: none assigned to this document in
> the visual wave list; the SKILL.json anatomy render is assigned
> to [Quantum Rainforest](quantum-rainforest.md).

## Format — `SKILL.json`, XML-tagged

Every carried skill is one file:

```
cosmo_host/priv/skills/<pack>/<name>/SKILL.json
```

A `SKILL.json` carries (fields as found in the tree):

| Field | Content |
|---|---|
| `schema_version` | e.g. `1.0.0` |
| `id` | Pack-scoped: `<pack>/<name>` — must be globally unique, and the file's directory must match its id |
| `name` | The skill's bare name — **no `omega-` prefix** (dropped across the whole carry in cosmo-superlean-deepening W2) |
| `pack` | The pack the skill belongs to |
| `description` | What the skill is for |
| `body` | The skill's content as **XML-tagged sections** (e.g. `<content>`, `<instruction>`) |
| `provenance` | Where the skill was converted/carried from, with source hash |

There are no `SKILL.md` files in the carry: at census (2026-12-24)
the tree held 115 `SKILL.json` and 0 `SKILL.md`. **Unverified from
this PR alone** — no recount receipt is included here; reproduce
with `find cosmo_host/priv/skills -name SKILL.json | wc -l` (and
`mix skills.build --check`) before relying on the count. The six-pack
shape is asserted by `cosmo_host/test/skills_test.exs` ("the carry
manifest loads with all six packs"), which was not re-run for this PR.

## Packs

At census (2026-12-24), the manifest recorded 115 skills in six
packs (`CosmoHost.Skills`, subject to the unverified note above):

| Pack | Content |
|---|---|
| `core` | The 28 copied core skills + the router |
| `redteam` | The 47-skill red-team pack — its gateway stays off by default |
| `prime-agent` | 13 skills, upstream PrimeIntellect-ai, carried as data only |
| `prompts` | Seat prompt + core directives |
| `commands` | Definitions backing the kept tool surface + help |
| `roster` | The historical roster YAML |

A seventh pack, `quantum-rainforest`, is specified but **not yet
landed** — see [Quantum Rainforest](quantum-rainforest.md).

Residual, recorded honestly: skill *content* still includes skills
*about* unsupported languages (e.g. `core/python`, `core/deno-typescript`).
That is content carried as data, not host code — the host-proper
language rule is about what the host is written in.

## The manifest — generated, never hand-edited

`cosmo_host/priv/skills/manifest.json` records every carried file's
pack, path, sha256 and byte size, with `carry_version` (2.0.0) and
`carried_in`. Its only writer is the Mix task:

```bash
cd cosmo_host
mix skills.build           # regenerate the manifest from the tree
mix skills.build --check   # validate + compare, write nothing
mix skills.build --force   # explicit escape hatch for an intentional recount
```

Discipline wired into the task (`Mix.Tasks.Skills.Build`):

- entries are sorted by id; ids must be globally unique and match
  their directories — the task **raises** rather than writing a
  manifest that disagrees with the tree;
- without `--force`, a manifest whose recorded count disagrees with
  the tree on disk is refused — a partial checkout must not
  silently truncate it;
- output is deterministic: two runs over an unchanged tree produce
  byte-identical manifests.

A read through `CosmoHost.Skills` is a read of the carried bytes,
and its hash can be checked against the manifest.

## Serving

- `skill_read` (one of the three bounded-action kept tools) reads
  one carried skill by manifest id — it serves only what the
  manifest lists.
- Skill invocations are recorded as telemetry (a `tele-` row, tool
  `skill:<key>`), so carried skills are not inert data: their use
  feeds the Learning Continuum's episode join like any other
  invocation.
