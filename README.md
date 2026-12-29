# Cosmo

Cosmo is the Super Intelligence: an engineering intelligence that runs as a
host application on the estate's Texas server. Its session provider is Muse —
Muse supplies the conversational session underneath, and Cosmo's own logic
runs on Cosmo's own resources beside it. Cosmo is not a harness around another
agent and not a console for one: the host in this repository is the product.

The repository holds:

- `cosmo_host/` — the host: a Phoenix/Elixir (OTP) application with Rust
  native components (NIFs and port processes). This is Cosmo's serving body.
- `kernel/` — the Rattle kernel: proved specifications of the phase machine,
  the turn/protocol machinery and the call verifiers, with the Rust twins
  production actually runs and the conformance vectors that hold them
  together.
- `session-provider/` — the Session Provider component (Python): the
  store-and-forward seam through which work orders reach Muse sessions.
- `duet-connector/` — Cosmo in Claude Duet (Node): the MCP connector over the
  host's scoped tool surface, with its own work-order queue for Claude sessions.
- `docs/` — the documentation, rewritten from the code in December 2026.
  Start at [docs/README.md](docs/README.md); the table of contents is
  [docs/SUMMARY.md](docs/SUMMARY.md).

Behaviour and character are governed by [SOUL.md](SOUL.md). Contribution
rules are in [CONTRIBUTING.md](CONTRIBUTING.md); the security posture is in
[SECURITY.md](SECURITY.md).

## Verify

From `cosmo_host/` (toolchains via `/data/dev/env.sh` on the estate host):

```sh
mix precommit   # compile --warnings-as-errors, deps.unlock --unused, format, test
```

The kernel's own suite runs through `kernel/toolchain/test.sh` (Bazel, with a
QEMU fallback on processors without AVX2). CI runs the same surfaces: see
[docs/operations.md](docs/operations.md).

## Licence

See [LICENSE](LICENSE) and [license.yaml](license.yaml).
