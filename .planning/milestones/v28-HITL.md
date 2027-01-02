# v28 HITL cards and default answers (2027-01-02)

Questions were enqueued to `.gsd/_hitl/queue.jsonl` with `hitl_queue.py batch` and
answered with their recommended (default) option via `hitl_queue.py answer` the
same day. The queue is the record; this file is the human-readable summary.

| Card key | Scope | Question | Default answer |
|---|---|---|---|
| `513bc0a179140bef` | `cosmo:v28-scope` | Is the three-pillar programme the default scope? | `three-pillars` |
| `3d9061e82c523022` | `cosmo:v28-genui-provider` | Thesis.dev API with BYO key, fail-closed, markdown fallback? | `thesis-byo-key` |
| `4c9eb88ac33c8674` | `cosmo:v28-tool-vm` | Dedicated Nomad/Kata Ubuntu VM only, no host fallback? | `kata-vm-only` |
| `d23212d0eb5f1926` | `cosmo:v28-seat-presence` | Keep store-and-forward; commissioned seat claims; UI shows state and retries? | `seat-required` |
| `e54d5ade7610c061` | `cosmo:v28-genui-artifacts` | Tool outputs become typed GenUI artifacts with markdown fallback? | `typed-artifacts` |
| `93989c233f29507a` | `cosmo:v28-ci-merge` | Merge with all CI checks green, skipping Muse review/code actions? | `green-ci-skip-muse` |
| `2578771dc728afc7` | `cosmo:v28-dialyzer-red` | Fix all 48 dialyzer findings at root cause, no new ignores? | `fix-root-cause` |
| `1311e6e748c27a38` | `cosmo:v28-sdk-anchor` | Re-vendor the platform space-sdk.tgz via PR, then re-run Path B? | `sync-platform-sdk` |

Earlier open cards answered with their recommended defaults the same day:
`1a259c98d3d5c4fc` → `fix-ourselves`; `f31441a0a60c432c` → `stack-order`;
`ede6e7dbfea8b086` → `touched-code`.
