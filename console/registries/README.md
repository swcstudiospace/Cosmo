# Vendored command registries (Wave 75)

This directory holds **vendored, pinned copies** of the command/tool
registries the console's command palette draws on — one
`commands.manifest.json` per project, extracted mechanically from that
project's registry of record at a **pinned commit**. No submodules: the
manifests are ordinary committed files in this repo.

A vendored pin is **not** the live deployed version of anything. It is the
version this console build ships with, and the palette labels it exactly
that way, per source: repo, pinned commit, entry count, extraction date.

## Layout

- `pins.json` — the pins of record: per project, the source repo, the
  pinned commit, the registry path, and the extraction method with its
  detail. This file is the input; everything else here is generated.
- `index.json` — generated provenance index (one row per project: repo,
  pin, status, entry count, extraction time). The console server bundles
  this file and serves it via `getVendoredRegistries`; the palette's
  pinned-version display is rendered from it.
- `<project>/commands.manifest.json` — generated per-project manifest:
  provenance (repo, pin, registry path, method, extraction time, observed
  HEAD and any drift note) plus the entries themselves
  (`name`, optional `description`, optional `meta`).

## Projects

| Project           | Registry of record                                                           | Method                                         |
| ----------------- | ---------------------------------------------------------------------------- | ---------------------------------------------- |
| Omega Prime       | `omega_prime/grokbot/plugin/commands/*.md` in this repo                      | frontmatter read at the pin via git            |
| Core (gsd-pstack) | `omp-plugin/registry/tools.json`                                             | `git show` at the pin over the VPS SSH wrapper |
| Ultrathink        | `commands/*.md` in the claude-ultrathink clone                               | frontmatter read at the pin via git            |
| Agent Realm       | the custom.realm connector tool list (37 tools)                              | connector helper `list-tools`, read live       |
| Agent Substrate   | the Substrate MCP server's `tools/list`                                      | connector helper `list-tools`, read live       |
| Agent Swarm       | the custom.swarm connector tool list (12 tools)                              | connector helper `list-tools`, read live       |
| Code Actions      | `.github/workflows/*.yml` + `actions/*/action.yml` in swcstudiospace/.github | GitHub API tree + contents at the pin          |

Recorded gaps and caveats live in each manifest's own provenance (and in
`pins.json`): Core's registry records carry no descriptions, so none are
invented; Substrate's `tools/list` returns names only; Swarm's internal
contract-generated registry is not published as a single machine-readable
manifest, so only its wired connector surface is vendored; the Realm
in-sandbox MCP catalogue is a separate surface from the connector tool
list vendored here.

## Refreshing a pin

1. Update the project's `pinnedCommit` in `pins.json`.
2. From `console/`: `bun run vendor-registries`
   (`scripts/vendor-registries.mjs`). It re-extracts every project,
   rewrites the manifests and `index.json`, and exits non-zero if any
   extraction fails — a failed run writes nothing for the failed project
   and never fabricates entries.
3. Commit the regenerated files with the pin change in the same PR.

The connector-based extractors read their surface live, so they need this
machine's connector helpers and VPS access; the git- and API-based
extractors are content-addressed at the pin and reproduce anywhere with
repo access.
