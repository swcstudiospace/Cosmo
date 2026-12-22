# Rattle MCP

MCP tools for writing [Rattle](https://github.com/anthropics/rattle): read its documentation by heading, search the library and examples, scaffold crates, check open goals, build for a verdict, test, run and format.

Rattle is a research preview. It targets x86-64 Linux only, has no package manager, and its compiler has to be bootstrapped from source before any build tool here does real work.

## Tools

| Tool | What it does | Needs the compiler |
|---|---|---|
| `rattle_status` | Says whether the checkout, the compiler, Bazel and your workspace are in place | no |
| `rattle_docs` | Lists 21 documents, returns one's outline, or one section by heading | no |
| `rattle_search` | ripgrep over the docs, library, examples, tests, compiler, logic or AnTT library | no |
| `rattle_find_lemma` | Finds public AnTT lemmas by the start of their name | no |
| `rattle_contract` | Shows a library function with its `requires` and `ensures` | no |
| `rattle_new_workspace` | Writes `MODULE.bazel` for your own crates, pointing at the checkout | no |
| `rattle_new_crate` | Scaffolds a crate, in the Rust dialect (no contracts) or plain Rattle (with `specs/` and `proofs/`) | no |
| `rattle_check` | `bazel run //PKG:NAME.dev`, with the error and goal lines pulled out | yes |
| `rattle_build` | `bazel build //PKG:NAME`; exit 0 is the verdict that every proof checks | yes |
| `rattle_test` | `bazel test //PKG:NAME` | yes |
| `rattle_run` | `bazel run //PKG:NAME -- ARGS`, with optional standard input | yes |
| `rattle_build_unproved` | `rattle build --unproved`, with no guarantees, and optionally runs the result | yes |
| `rattle_format` | Formats `.rt` files in place with the repository's formatter | yes |

No tool runs a shell. Package and crate names are checked, and every file path has to stay inside the workspace, also through symlinks.

## Settings

| Variable | Meaning |
|---|---|
| `RATTLE_REPO` | A checkout of the Rattle repository (the folder that holds `rattle/`, `antt/` and `skills/`) |
| `RATTLE_WORKSPACE` | The Bazel module that holds your own crates |
| `RATTLE_BAZEL` | Bazel's name or path, if it isn't `bazel` |

## Connecting it

**In Claude Code on the machine that has the checkout:**

```sh
cd rattle-mcp && npm ci --omit=dev
claude mcp add rattle \
  -e RATTLE_REPO=/path/to/rattle -e RATTLE_WORKSPACE=/path/to/your/module \
  -- node /path/to/rattle-mcp/src/stdio.mjs
```

**Inside a server you already run, such as the VPS coding connector.** The tools are one function, so they can ride on a connector that is already connected, behind its sign-in. It uses the two libraries that connector already has (`@modelcontextprotocol/sdk` and `zod`), so nothing new is installed. In that server's setup, next to `registerTools(server)`:

```js
import { registerRattleTools } from '/opt/rattle-mcp/src/rattle-tools.mjs';

registerRattleTools(server, {
  repoDir: '/path/to/rattle',
  workspaceDir: '/path/to/your/module',
  env: childEnv(),   // the same environment the connector gives its commands, without its secrets
});
```

Restart the service, and the 13 tools appear under that connector.

## Testing

```sh
RATTLE_REPO=/path/to/rattle node test/smoke.mjs
```

This starts the stdio server and calls all 13 tools through a real MCP client. The documentation, search, lemma and contract tools run against the real checkout. The build tools run against `test/fake-bazel.sh`, which records each call, so the test covers the commands, folders, timeouts, output cuts and refusals. It does not cover the Rattle compiler: until `rattle/build/rattle` exists, no build tool has run a real build, and `rattle_new_workspace` follows the repository's own `rattle/tests/outside` module without having been built.

## Building the compiler

From the repository's `rattle/README.md`: bootstrapping takes four to six hours on 12 cores with 32 GiB of memory and about 10 GB of disk. It needs rustup with the `x86_64-unknown-linux-musl` target, gcc, Bash 4.4 or later, and Bazelisk installed as `bazel`.

```sh
(cd antt && rustup target add x86_64-unknown-linux-musl)
cd rattle && ./bootstrap.sh
```
