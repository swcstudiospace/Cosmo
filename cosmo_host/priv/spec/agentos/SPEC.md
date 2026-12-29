# AgentOS side machine

One rivet agentOS VM over a persistent shared folder on the host. The folder is
the source of truth for files moving between Cosmo's bots.

## Parts

- `native/cosmo_agentos_port`: boots the VM (agentos-client, pinned) and answers
  one JSON request per `packet: 4` frame.
- `CosmoHost.AgentOs`: starts the port on first use and files receipts.
- `CosmoHost.KeptTools`: `agentos_fs_list`, `agentos_fs_read`, `agentos_fs_stat`,
  `agentos_fs_write`, `agentos_fs_move`, `agentos_fs_remove`, `agentos_exec`.

## Rules

- Reads are sensitive. Changes and commands need approval.
- Paths are relative to the shared folder; `.`, `..` and absolute paths are
  refused, and the folder itself is never a target for a change.
- The VM has no network and no host functions. It is V8 and WebAssembly in one
  process, not a full Linux, and not the only wall around hostile code.
- Read, write, output and frame sizes are capped; a command runs at most 120 s.
- A change or command files an `agentos.<op>` receipt: path and SHA-256, or the
  command's SHA-256 and exit code. Contents and command text are not stored.

## Settings

`COSMO_AGENTOS_SHARED`, `COSMO_AGENTOS_SIDECAR` and, optionally,
`COSMO_AGENTOS_SOFTWARE` (colon-separated packages). Unset, the tools refuse
with `agentos_not_configured`.

## Checked on the host

With the real sidecar: every tool, the host seeing what the VM wrote and the
reverse, the VM having its own `/etc` and no host paths, and no network from
inside (a name did not resolve; an outside address and the host's loopback port
could not be reached).

## Open

- The VM has no cgroup limit separate from the host service.
- The tools are not on the connector allowlist.
