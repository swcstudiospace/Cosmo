# Cosmo kernel

The proved specification of the kernel, written in Rattle. Production runs its Rust twin in
[`cosmo_host/native/cosmo_kernel`](../cosmo_host/native/cosmo_kernel); see
[`docs/kernel.md`](../docs/kernel.md). The tool and skill call verifiers, their wire contract and
proved properties are in [`docs/verification.md`](../docs/verification.md).

## Layout

| Path | Contents |
|---|---|
| `core/turn`, `core/protocol`, `core/edit`, `core/main` | Turn loop, its protocol, the edit check and the `forge_core` port |
| `core/phase`, `core/cycle`, `core/kernel_port` | Phase and cycle machines and the `cosmo_kernel_port` port |
| `core/evidence`, `core/tool_call`, `core/skill_call`, `core/verify_port` | Tool and skill call verifiers and the `cosmo_verify_port` port |
| `conformance/` | `run.exs`, turn transcripts (`turn/`), step vectors (`phase.jsonl`, `cycle.jsonl`, `verify.jsonl`) |
| `toolchain/` | Pinned Rattle commit, fetch and test scripts, pinned Erlang/Elixir |
| `FORGE_COMMIT`, `NOTICE` | Provenance |

## Build and test

You need x86-64 Linux, Bazelisk, and a Rattle compiler built from the commit in
`toolchain/RATTLE_COMMIT`. On a processor without AVX2 you also need `qemu-x86_64`.

```sh
cd kernel
toolchain/fetch-rattle.sh                      # or RATTLE_SRC=/path/to/rattle-checkout
toolchain/use-rattle.sh /path/to/rattle        # writes local/
toolchain/test.sh                              # bazel test //..., under QEMU without AVX2
bazel build //core/main:forge_core //core/kernel_port:cosmo_kernel_port //core/verify_port:cosmo_verify_port
```

## Compare the proved core with the Rust twin

Both sides must pass the same files. `run.exs` needs Elixir on OTP 27 or newer.

```sh
(cd ../cosmo_host/native/cosmo_kernel && cargo build --release --bins)
cd conformance
rust=../../cosmo_host/native/cosmo_kernel/target/release

elixir run.exs --port ../bazel-bin/core/main/forge_core turn/*.jsonl
elixir run.exs --port $rust/cosmo_turn_port turn/*.jsonl
elixir run.exs --port ../bazel-bin/core/kernel_port/cosmo_kernel_port phase.jsonl cycle.jsonl
elixir run.exs --port $rust/cosmo_kernel_port phase.jsonl cycle.jsonl
elixir run.exs --port ../bazel-bin/core/verify_port/cosmo_verify_port verify.jsonl
elixir run.exs --port $rust/cosmo_verify_port verify.jsonl
```

Add `--qemu` for the Rattle binaries on a processor without AVX2. The exit status is 1 if any
case fails, and each failing file, line and step is named.
