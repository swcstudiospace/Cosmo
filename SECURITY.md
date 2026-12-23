# Security Policy

## Reporting a vulnerability

**Do not open a public issue.** Report through a private GitHub
Security Advisory on this repository
(`Security` tab → `Report a vulnerability`). Include:

- What is affected (tool, transport, prompt, workflow)
- Steps to reproduce, with the smallest possible example
- What you expected to happen vs. what happened

We aim to acknowledge reports promptly, keep the fix quiet until a
release is cut, and credit reporters who want credit.

## Supported versions

Only `main` — the Phoenix/Elixir + Rust host in `omega_host/` — is
supported. The Python build was shelved on 2026-12-23 and is
archive-only (tag `python-build-final-2026-12-23`; see
[ARCHIVE.md](ARCHIVE.md)); it receives no fixes.

## Secrets posture

- The host holds **no model-provider credentials** and runs no model
  itself; its model is the session provided to it. The one credential
  the host surface uses — the connector bearer token — lives on the
  estate server in a mode-0600 file, is read at call time, and is
  never printed, logged or committed.
- Secrets resolve from the host environment or mode-0600 token
  files. Refer to a credential by its variable name or file path,
  never by value, in any example, diagnostic, log or saved output.
- Tool arguments and results are recorded as ledgered receipts with
  payload bodies excluded by design; secrets are scrubbed before
  anything is stored.
- Tests are hermetic — no live credentials exist in CI.
- If you find a secret committed anywhere in history, report it as
  above so it can be rotated and purged; do not quote it in an issue
  or PR.

## Surface boundaries

- The host binds loopback only. Its connector surface answers only
  with the bearer token: no token file, no surface (404); a wrong
  token is refused (401).
- The kept-tool surface is closed: exactly the fourteen kept tools
  are served; archived tool names are refused by name, with no
  fallback to any other surface.
- The five connections (Core, Ultrathink, Substrate, Swarm, Realm)
  are used at their admitted scopes only. No connection's scope is
  widened by code in this repo.

## Approvals and authorization boundaries

- Gated operations cannot self-approve: a continuum node lands only
  on resolving evidence (a verifier or gate outcome), and refusals
  are ledgered, not bypassed.
- Approval records name the approving principal; a recorded approval
  in one system is never presented as another system's approval.
- Nothing in this repository's docs grants approval, and not every
  mutation waits for a person — the gates that exist are the ones
  the host's contracts declare.
