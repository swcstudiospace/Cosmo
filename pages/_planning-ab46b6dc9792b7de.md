<!-- openwiki:v1 {"module":".planning","sourcesHash":"d2fc455aaa9d0d26f3d5f0aeb9d45af8b014b01854d9b951b73757bb6d06aee2","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":[".planning/spikes/001-substrate-streamable-http/run_token_server.sh"]} -->
# .planning

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides a standalone script for starting a second substrate MCP server process with a token environment variable configured.

## Interface

- Entry point is the executable script `.planning/spikes/001-substrate-streamable-http/run_token_server.sh`, with a `#!/usr/bin/env bash` shebang and no functions or exported names defined in the shown source.
- No caller is shown in the given source.
- Input is through environment variables only; no command-line arguments are read.
- `PORT` selects the listen port, defaulting to `17411`.
- `SUBSTRATE_REPO` selects the working directory, defaulting to `/root/src/repos/agent-substrate`.
- The process is started with `exec`, so the server process replaces the script process.

## Contracts

- `set -euo pipefail` is enabled, so failing commands, unset variable expansion, and failing pipeline elements cause the shell to exit.
- If a TCP connection to `127.0.0.1:${PORT}` succeeds, the script writes a port-in-use message to stderr and exits with status `1` before changing directory or starting the server.
- The server is started only after `cd "${SUBSTRATE_REPO}"` succeeds.
- The server command is run through `env -i`, so its environment contains only the variables explicitly listed in the `exec` invocation: `PATH`, `HOME`, `SUBSTRATE_HOST`, `SUBSTRATE_PORT`, and `SUBSTRATE_TOKEN_GROK_BOT`.
- `SUBSTRATE_HOST` is fixed to `127.0.0.1`, and `SUBSTRATE_PORT` is fixed to the resolved `PORT` value.
- `DUMMY_TOKEN` is assigned in the script but is not referenced by the later `exec` line; the `SUBSTRATE_TOKEN_GROK_BOT` value is supplied as a separate literal in that line.

## Connections

- Depends on `bash`, including its `/dev/tcp` redirection support for the port probe.
- Depends on a `bun` executable found on the current `PATH`, captured as `BUN="$(command -v bun)"`.
- Depends on the directory named by `SUBSTRATE_REPO` being present and containing `packages/mcp-server/src/index.ts`.
- Runs that file as `bun --no-env-file packages/mcp-server/src/index.ts` from within `SUBSTRATE_REPO`.
- Depends on `PATH` and `HOME` being set in the invoking environment, because both are expanded under `set -u` before `env -i` is invoked.

## Review notes

- Check any change to the `env -i` list closely: adding a variable changes exactly what the server process inherits, and removing `PATH` or `HOME` changes how `bun` and the server resolve their runtime environment.
- Check `DUMMY_TOKEN` and `SUBSTRATE_TOKEN_GROK_BOT` together; as shown, editing `DUMMY_TOKEN` alone does not change the value passed to the server.
- Check the port probe for ordering and race behaviour: it tests the port before `cd` and `exec`, and no file descriptor is kept open in the main shell after the probe subshell.
- Check changes to `PORT`, `SUBSTRATE_REPO`, `SUBSTRATE_HOST`, and the relative entry path together, because the bind address, working directory, and server entry point are all fixed by this one script.
- Do not infer server behaviour after `exec` from this file; the shown source only sets up the environment and replaces itself with the `bun` process.

<!-- openwiki:generated -->

## Files

- `.planning/spikes/001-substrate-streamable-http/run_token_server.sh`
