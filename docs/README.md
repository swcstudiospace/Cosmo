# Introduction

Cosmo is the Super Intelligence — an engineering intelligence that observes,
reasons and acts through a host application it owns. The host is this
repository: a Phoenix/Elixir (OTP) application with Rust native components,
running on the estate's Texas server.

Cosmo's session provider is **Muse**. Muse supplies the session — the
conversation, the model, the surface the user talks to. Cosmo supplies
everything else: the tool surface, the phase machinery that governs units of
work, the ledger that records what happened, the skills it carries, and the
delegation clients it works through. The provider relationship runs one way:
Cosmo's logic executes on Cosmo's own non-token-driven resources, never on
scheduled chat machinery.

Four ideas organise the codebase:

1. **The Graph Phase Continuum.** Work is a graph of nodes, each in exactly
   one of five phases, moving only by named events, landing only with
   evidence. There are no loops in the governing machinery — state advances
   through the continuum and the record is the history. See
   [The Graph Phase Continuum](continuum.md).
2. **A proved kernel, honestly scoped.** The phase machine and the call
   verifiers are specified in Rattle and proved there — panic-freedom and
   termination of the Rattle programmes. Production runs Rust twins of those
   programmes, held to the specification by conformance vectors, not by the
   proof. See [The Rattle kernel](kernel.md).
3. **A kept tool surface.** The host serves a small, enumerable set of tools
   and refuses everything else by name. What is served is a decision recorded
   in code, and every invocation writes telemetry. See
   [Tools and skills](tools-and-skills.md).
4. **A ledger, not a log.** Receipts and transitions are written to a
   Databend ledger and projected onto JetStream; divergence between the
   ledger, the flow and the host's own state is reconciled and reported, not
   smoothed over. See [The dataplane](dataplane.md).

Cosmo also delegates: to **Wanda**, the user-facing half of the estate's
software factory, through a fail-closed MCP client (see
[The Wanda delegation client](wanda.md)); and to Muse sessions, through the
[Session Provider](session-provider.md) seam. A paper-only
[Trading](trading.md) component examines markets under a governor that alone
can permit execution.

This documentation was rewritten from scratch in December 2026, from the code
as it stands. Where a behaviour lives in another repository of the estate,
the text says so rather than describing it as Cosmo's own.
