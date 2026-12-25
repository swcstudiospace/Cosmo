<!-- openwiki:v1 {"module":"bazel","sourcesHash":"6fe42e7c0e3fbec37e213508b9cab307ef1d1801d2739bccd62e218300b60bcc","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["bazel/smoke_test.sh"]} -->
# bazel

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase is a shell script in `bazel/smoke_test.sh` that reports success based on its execution environment.

## Interface

`bazel/smoke_test.sh` defines no functions, variables, or other exported names. Its interface is execution as a Bash script: it reads the `TEST_SRCDIR` environment variable and writes either an error message to standard error or a success message to standard output.

No caller is shown in the source.

## Contracts

The script enables Bash modes `set -euo pipefail`. If `TEST_SRCDIR` is unset or empty, it writes `TEST_SRCDIR is unset: this script must run under bazel test` to standard error and exits with status `1`.

Otherwise, it writes `bazel smoke ok on <​system>/<​machine>` to standard output, where those values come from `uname -s` and `uname -m`. Under the enabled shell modes, failure of those commands causes a non-zero exit.

## Connections

The script depends on Bash via `#!/usr/bin/env bash`, the `TEST_SRCDIR` environment variable, and the external `uname` command. It uses Bash built-ins for conditional testing and output.

## Review notes

Check that changes preserve the handling of both unset and empty `TEST_SRCDIR`, the error destination and exit status, and the output format. Also check that `set -euo pipefail` remains effective and that changes do not make the printed success message depend on additional unchecked external state.

<!-- openwiki:generated -->

## Files

- `bazel/smoke_test.sh`
