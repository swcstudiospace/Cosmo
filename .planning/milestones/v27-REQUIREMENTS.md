# v27 Agent basics — requirements

Every agent session died and could only be restarted through Plane; runs on GitHub could not be unblocked. v27 closes 50 verified agent-basics gaps, led by session durability and unblocking.

## Owner decisions and defaults

- Scope: fifty improvements, evidence-backed by a ten-area audit and adversarially verified against `main` eef03afc (2026-12-30).
- Ship: one PR per wave; merge only with required checks green; Muse review is not required (owner, 2026-12-30).
- GitHub Actions is billing-locked (HTIL htil-bd3262a06fb5). Default: hold merges until checks run.
- Deploy: not without the owner (HTIL htil-fdf97e31b422). Scratch clones reconciled 2027-01-02 per owner instruction (45 of 46 Cosmo clones removed, active `tool-report-w1p/cosmo` kept; unique refs preserved under `refs/scratch-reconciled/...`).
- Tracker: Plane project COSMO, programme key `cosmo-v27-agent-basics`; PRDs live in the phase plans.

## Requirements

| ID | Phase | Wave | Pri | Requirement |
| --- | --- | --- | --- | --- |
| AGB-01 | 231 | A | P0 | Journal each session's model provider so revival, restarts, children and goal judging keep it |
| AGB-02 | 231 | A | P0 | Classify bridge dispatch statuses case-insensitively so completed model turns complete |
| AGB-03 | 231 | A | P0 | Monitor and deadline every turn's model request so a dead provider task cannot hang a turn |
| AGB-15 | 231 | A | P0 | Cancel abandoned bridge dispatches so orphans cannot wedge every session |
| AGB-16 | 231 | A | P0 | Give each Grok Bot retry a fresh idempotency key |
| AGB-35 | 231 | A | P1 | Bounded, jittered capacity retries that honour Retry-After |
| AGB-36 | 231 | A | P1 | Classify provider errors as transient or permanent |
| AGB-05 | 232 | A | P0 | Retry failed crash-revivals and boot recoveries instead of abandoning the session |
| AGB-08 | 232 | A | P0 | Isolate the agent tree so its restart intensity cannot stop the application |
| AGB-28 | 232 | A | P1 | A short shared fault must not give up every session within seconds |
| AGB-09 | 233 | A | P0 | Restart and alert a host unit that systemd has given up on |
| AGB-10 | 233 | A | P0 | Run the live service as a release environment, not a Mix dev server |
| AGB-17 | 233 | A | P0 | Bound shell and job jails: memory, processes, file size, tmpfs |
| AGB-18 | 233 | A | P0 | Sandbox language servers and strip host secrets from them |
| AGB-44 | 234 | A | P1 | Operator deny rules apply to bridged tools |
| AGB-45 | 234 | A | P1 | Refuse workspaces that contain host secrets or the journal |
| AGB-49 | 235 | A | P1 | Idempotent board writes the deployed host can actually make |
| AGB-04 | 236 | B | P0 | Given-up sessions stay readable, cancellable and revivable without replaying the poison turn |
| AGB-07 | 236 | B | P0 | Load journals outside Session.init so one slow load cannot block every session start |
| AGB-11 | 236 | B | P0 | Journal background jobs and tell the session about jobs lost to a restart |
| AGB-12 | 236 | B | P0 | Journal a session's work links (project, issue, PR, repo, branch) and open-or-resume by them |
| AGB-21 | 236 | B | P1 | Status says why a session is stalled or held |
| AGB-24 | 236 | B | P1 | Retry or resume a failed or refused turn |
| AGB-25 | 236 | B | P1 | Halt and resume a session without starting the next queued input |
| AGB-26 | 236 | B | P1 | Reading a stopped session must not resume its turn |
| AGB-30 | 236 | B | P1 | Idempotency keys for runtime and operator inputs |
| AGB-06 | 237 | B | P0 | Surface and bulk-resume interrupted sessions that boot recovery skips |
| AGB-20 | 237 | B | P1 | Operator inbox of every stuck session: questions, failures, given-up, held, needs_user |
| AGB-22 | 237 | B | P1 | Unreadable journals and listing failures are visible in every operator view |
| AGB-23 | 237 | B | P1 | Operator repair for a corrupt journal |
| AGB-13 | 238 | B | P0 | Report session progress to Plane and GitHub through a tracker client |
| AGB-43 | 239 | B | P1 | External commands inherit no host secrets and die with their process group on cancel |
| AGB-31 | 240 | B | P1 | Readiness reflects whether the agent engine can run a turn, journal included |
| AGB-32 | 240 | B | P1 | Alert when a session is given up, held or waiting for approval |
| AGB-33 | 240 | B | P1 | Metrics for stuck, held, given-up and crash-looping sessions |
| AGB-19 | 241 | C | P1 | Journal the model dispatch id and reattach after restart without duplicates |
| AGB-37 | 241 | C | P1 | Recover from malformed model replies and never drop tool calls silently |
| AGB-39 | 241 | C | P1 | Keep the compaction threshold inside the prompt's transcript room |
| AGB-40 | 241 | C | P1 | Never mark records summarised that the summariser never saw |
| AGB-41 | 241 | C | P1 | Keep the operator's latest request protected from runtime messages |
| AGB-14 | 242 | C | P0 | Signed GitHub/Plane webhook that unblocks a session from the tracker |
| AGB-48 | 242 | C | P1 | An operator reply on a board task reaches its session |
| AGB-42 | 243 | C | P1 | Goals survive failed turns, lost events and refused submits |
| AGB-47 | 243 | C | P1 | Schedules survive restarts, one-shots are not lost, and submitting never blocks the scheduler |
| AGB-50 | 243 | C | P1 | Orphaned work orders expire and free their slots |
| AGB-27 | 244 | D | P1 | Move a session to another provider and resume after provider_failed |
| AGB-29 | 244 | D | P1 | Cancel planning and queued inputs |
| AGB-34 | 244 | D | P1 | Graceful drain on shutdown: finish or checkpoint turns, start nothing new, no false failures |
| AGB-38 | 244 | D | P1 | Fair admission for model slots (no circuit breaker: the verified design dropped it) |
| AGB-46 | 244 | D | P1 | Redact secrets before they reach the journal, ledger, operator views and crash logs |

## Waves

```mermaid
graph LR
  A[Wave A survive: 231-235] --> B[Wave B unblock: 236-240]
  B --> C[Wave C robust: 241-243]
  C --> D[Wave D graceful: 244]
  D --> Z[245 close-out]
```
