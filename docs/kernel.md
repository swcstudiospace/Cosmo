# The kernel

Cosmo's kernel exists twice:

- **Specification:** [`kernel/`](../kernel), written in Rattle. Building it proves that its core
  functions neither panic nor run forever.
- **Production:** the Rust twin, `cosmo_host/native/cosmo_kernel`. Rattle is a research preview,
  so production does not run it.

The proofs cover the Rattle code, not the Rust code. The two are held together by shared
conformance files: a behaviour change lands in both, with a transcript or vector that shows it.

## Provenance

The turn core was copied from [`swcstudiospace/forge-bot`](https://github.com/swcstudiospace/forge-bot)
at the commit in `kernel/FORGE_COMMIT`. [Rattle](https://github.com/anthropics/rattle) is
licensed under Apache-2.0 and pinned in `kernel/toolchain/RATTLE_COMMIT`. See `kernel/NOTICE`.

## Ports

Each port reads and writes frames on standard input and output: a 4-byte big-endian length, then
one JSON object of at most 1 MiB (4 MiB for the verify port).

| Port | Rattle | Rust | Request |
|---|---|---|---|
| Turn loop | `forge_core` | `cosmo_turn_port` | `{"v":1,"seq","type","run_id","body"}` |
| Phase and cycle machines | `cosmo_kernel_port` | `cosmo_kernel_port` | `{"machine":"phase"\|"cycle","event",...}` |
| Tool and skill call verifiers | `cosmo_verify_port` | `cosmo_verify_port` | `{"machine":"tool"\|"skill","event",...}` |

The phase and cycle port answers `{"accepted", "state" or "stage", ...}`, or `{"error"}` for
malformed input. The `RESET` event restarts the named machine. The verify port keeps no state and
answers a verdict; see [`verification.md`](verification.md) for its contract. A skill check sends
the carried file and the `skill_read` result in one frame, so `mix skills.build` refuses a
`SKILL.json` over 262,144 bytes.

## Conformance

- **Turn transcripts** (`kernel/conformance/turn/`): `{"in": ...}` lines, each followed by the
  `{"out": ...}` frames that must answer it, exactly and in order.
- **Step vectors** (`phase.jsonl`, `cycle.jsonl`, `verify.jsonl`): one case per line,
  `{"name","machine","steps":[{"event",...,"expect"}]}`. Every field in `expect` must match.

[`kernel/README.md`](../kernel/README.md) has the build and comparison commands.

## CI

`.github/workflows/kernel.yml` runs on the self-hosted pool for pull requests from this
repository and for pushes to `main`. It runs the Bazel tests, builds all six ports and runs the
conformance files against each. `host-ci.yml` also runs `cargo test` for the Rust twin.
