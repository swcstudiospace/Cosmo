# Census re-run against the finished host (Duet, 2026-12-30)

Run on main `8a801d38` by matching every row of `scoping/TRIAGE.md` by name
against `kept_tools.ex` and `agent/tools/`. A name match shows the tool exists,
not that it was run.

| Class in TRIAGE | Items | Result |
|---|---|---|
| RESTORE | 58 | 49 found. Missing: `app_tools_load` and the eight `app_*` backend tools. |
| DEFER | 37 | `skill_manage` and the six `harness_*` were built (PR #370). The other 30 are still deferred. |
| SUPERSEDED | 47 | Not re-checked. |
| NOT-RESTORED | 15 | Not re-checked. Platform adapters were ruled out by the owner. |

## Still open

- `app_tools_load` and `app_*`: the app backends they call are not running, so
  a pack would load nothing that works. Owner decision: build the pack
  machinery with test packs only, or close it as covered by `tool_search`.
- Added beyond the census: `manage_skill`, `skill_view`, `tool_search`,
  `tool_describe`, `tool_call` (PR #370).
