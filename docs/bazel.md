# Bazel

This repository builds and tests with [Bazel](https://bazel.build) 9.4.0. Bazel is additive. The existing
tooling for Python, TypeScript and Rust keeps working unchanged, and Bazel targets are added one package at a time, next to the
code they build.

## Layout

| Path | Purpose |
| --- | --- |
| `.bazelversion` | The Bazel version. Bazelisk reads it, and CI does too. |
| `MODULE.bazel` | Module and dependency declarations (bzlmod). Versions are exact. |
| `MODULE.bazel.lock` | The resolved dependency graph. It is committed and CI checks it. |
| `.bazelrc` | Shared flags, plus the `ci` config. |
| `.bazelignore` | Directories Bazel never loads (`node_modules` and build output). |
| `BUILD.bazel` | Targets, one per package that adopts Bazel. |

## Run locally

Install Bazelisk (`brew install bazelisk`, or the `@bazel/bazelisk` npm package). It fetches the version in
`.bazelversion`, then:

```sh
bazel build //...
bazel test //...
```

Personal flags, such as a remote cache, go in `.bazelrc` in your home directory (`$HOME/.bazelrc`), which
Bazel reads automatically. Do not put a personal rc file in the workspace: Bazel loads rc files before any
target is reviewed, so a committed workspace rc file would run on every machine that checks the tree out.
CI refuses a committed `user.bazelrc`. For the same reason the committed `.bazelrc` imports no workspace
file at all, and `tools/bazel.rc` -- which Bazel auto-loads as a workspace rc file with no import needed --
must not be committed either; CI refuses both.

## Add a target

1. Add a `BUILD.bazel` next to the sources and load rules from their own module, for example
   `load("@rules_python//python:defs.bzl", "py_test")`.
2. If the rules need a new module, add `bazel_dep(name = ..., version = ...)` with an exact version to
   `MODULE.bazel`.
3. Run `bazel mod deps --lockfile_mode=update` and commit `MODULE.bazel.lock` with the change. (The
   command-line flag overrides the rc file's `--lockfile_mode=error` -- command-line options take
   precedence over rc options in Bazel -- which is what makes this one regeneration command work.)
4. Run `bazel test //path/to/package/...` before you push.

## Lockfile policy

`.bazelrc` sets `--lockfile_mode=error`, so a build never rewrites the lockfile: a stale or incomplete
committed lockfile fails the build instead. CI checks that `MODULE.bazel.lock` is committed without running
Bazel (resolving the module graph would execute module-extension code from the change under review), and
the build and test steps then enforce its freshness under `--lockfile_mode=error`.

## CI

`.github/workflows/bazel.yml` checks out with `persist-credentials: false`, sets up Bazel with a pinned
`bazel-contrib/setup-bazel`, checks that the lockfile is committed, then runs `bazel build //... --config=ci` and
`bazel test //... --config=ci`. Actions are pinned to full commit SHAs, as the organisation's pin policy
requires.

## Status

Seeded targets:
- `//:python_smoke` (hermetic Python 3.13 toolchain) and `//:bazel_smoke`.

Not migrated yet (these keep their existing tooling):
- The `omega_prime` package and its tests (pytest and the `requirements-lock.txt` pins).
- The `console` and `packages/*` TypeScript (npm workspaces).
- `omp-sandbox` (Cargo; a `crate_universe` migration is the next step).
