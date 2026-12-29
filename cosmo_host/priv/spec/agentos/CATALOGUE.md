# rivet.dev catalogue: what Cosmo takes

Read from rivet.dev on 2026-12-29. "Rust" says whether the pages read describe a
Rust way in. A disposition is a proposal until the owner says otherwise.

| Product | Rust | Disposition | Why |
|---|---|---|---|
| agentOS library | yes (`agentos-client`) | **adopted** | The side machine and shared file store (this directory's SPEC). |
| agentOS Hosted | HTTP | not taken | Runs on Rivet's side; the point is a machine on Cosmo's own server. |
| Actors and their SQLite | yes (`rivetkit`) | **deferred** | Needs a control plane running as a new service. Taken when bots need durable shared state that files do not serve. |
| Self-hosted control plane | the engine is Rust | deferred | Goes with Actors. Another project on this server already runs one; it is not Cosmo's to use. |
| Rivet Workflows | none documented | not taken | The continuum already gives durable, receipted steps. |
| Durable Streams | none documented | not taken | NATS and the continuum ledger cover streaming and replay. |
| Pi Durable, Flue, Vercel Eve, Vercel Workflows SDK | no | not taken | Agent harnesses; Cosmo is its own harness. |
| Secure Exec, Sandbox Agent | not stated | deferred | `agentos_exec` covers running commands; revisit if Cosmo must drive other coding agents. |
| OpenOrange | no (Node.js) | not taken | Cosmo targets no Cloudflare Workers code. |
| E2B, Daytona, Freestyle, Turso, Jazz | no | not taken | Third-party services; no paid or external dependency without the owner's say. |
| Docker sandboxes | no | not taken | The host already runs its own guests. |
| Rivet Cloud, BYOC, Enterprise, WarpDrive | n/a | not taken | Managed or paid. |
| React, Next.js, Swift, Effect, TypeScript SDKs | no | not taken | No part of the host consumes them. |
| Rivet MCP (documentation) | n/a | not taken | A developer aid, not part of the running system. |

## Design patterns

- **One owner per piece of state.** Rivet's actor is an isolated process with its
  own database. OTP already gives Cosmo this; no second actor system is added.
- **Durable replayable steps.** The continuum's receipted transitions are the
  estate's form of it.
- **A computer per agent.** agentOS gives one; Cosmo starts with a single shared
  one. A per-bot folder inside it separates bots without a VM each.
