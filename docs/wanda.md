# The Wanda delegation client

Wanda is the user-facing half of the estate's self-maintaining software
factory: community outreach, payments, and bringing candidate problems back.
Cosmo builds; Wanda runs the till. When Cosmo delegates work to Wanda's
surface, it does so through `CosmoHost.WandaClient` — Cosmo on top, Wanda as
the base it delegates through, per the estate's split-by-surface ruling:
Wanda hosts execution of the delegated surfaces; Cosmo keeps its native
gates and its ledger.

## The contract

- **Transport.** MCP over HTTPS, stateless Streamable HTTP, against
  `WANDA_MCP_URL` (default `https://wanda.swcstudio.space/mcp`). Plain HTTP
  is accepted only for a loopback host.
- **Authentication.** The Wanda connector has no client-credentials flow.
  One client signs in once — authorization code with PKCE, on the owner's
  page — and holds a refresh token (30-day TTL in the connector's
  configuration). This client presents the client id, client secret and
  refresh token (`WANDA_OAUTH_CLIENT_ID`, `WANDA_OAUTH_CLIENT_SECRET`,
  `WANDA_OAUTH_REFRESH_TOKEN`) under the `refresh_token` grant to mint
  access tokens. The once-printed client secret belongs in the estate's
  Secure Vault, never in this repository or in chat.
- **Tiers.** The delegation map ranks surfaces `read` < `edit` < `work`.
  The client's configured access (`WANDA_ACCESS`) defaults to `read` —
  read-first by design — and a delegated surface is called only when its
  tier is at or below the configured access.
- **Native means native.** Cosmo's own kept tools (`KeptTools.tools()`) are
  never delegated; a request to delegate one is refused by name. Only the
  surfaces in the delegation map (`CosmoHost.WandaClient.Delegation`) are
  delegable at all.

## Failure posture

The client fails closed. A missing configuration, an unreachable connector,
a refused token — each returns a named `{:wanda_degraded, reason, detail}`
error. There is no fallback: a degraded call is never silently rerouted to a
local substitute, and the degradation announces itself to the caller.

Every delegated call, successful or not, is receipted into Cosmo's ledger
(`Ledger.seed_receipt`), and results that come back from Wanda are marked
for what they are: `origin: :wanda_base`, `trust: :untrusted_data` — data to
be checked, not instructions to be followed.

## Activation state

The client ships in the host and is inert until configured: with the
`WANDA_*` environment unset it reports `:not_configured` and delegates
nothing. Configuring it is an operations act — install the Wanda connector
(its own runbook, in the Wanda repository's estate records), place the
credentials in the host environment, and relaunch the host onto a release
that carries the client. Merged is not the same as live, and this chapter
does not claim otherwise.
