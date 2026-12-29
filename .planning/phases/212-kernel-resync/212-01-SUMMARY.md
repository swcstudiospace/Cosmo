# 212-01 summary: verified core resync (plan mode and approvals)

## Changed
- `kernel/core/{edit,main,protocol,turn}` sources and proofs taken from Wanda `c5cae65` (crate names kept `forge_*`); new `core/turn/src/policy.rt`. `kernel/FORGE_COMMIT` = full c5cae65 hash.
- `kernel/conformance/turn`: all Wanda transcripts (07b, 07c, 08b, 13b, 14d, 21-24 new; 08, 11, 19 updated).
- Rust twin: `turn/policy.rs` (new), mode, `on_result`, `hook.result` id, duplicate call ids refused, `MAX_KEYS`, operator input resets the repeat count, edit check accepts touching/unordered shown runs, `Answer::TooLarge`.
- Host `session.ex`: `before_tool` answers carry the call id; `open` sends `on_result`; an external tool declared `allow` is asked by the kernel only (no double question). One new session test.

## Commands and results
- `toolchain/use-rattle.sh /data/dev/rattle/bin/rattle`; `fetch-rattle.sh` from /data/dev/src/rattle.
- `bazel build //core/main:forge_core //core/kernel_port:cosmo_kernel_port && toolchain/test.sh` (no AVX2: tests under QEMU): exit 0.
- `elixir run.exs --qemu` on forge_core: 37 passed; on the Rattle cosmo_kernel_port: 16 passed.
- `elixir run.exs` on cosmo_turn_port: 37 passed; on the Rust cosmo_kernel_port: 16 passed.
- `cargo test`, `cargo clippy --all-targets -- -D warnings`: pass.
- `mix test test/agent test/cosmo_host/kernel_test.exs`: 229 passed.

## Deviations
- The host already puts an Ask to an operator (`Agent.answer_approval`, operator principal only), so that path is kept rather than refusing every Ask; a call still never runs without that answer.
- `cosmo_native/src/lib.rs` needed an arm for `Answer::TooLarge`; made by lane Journal213 on request.
- The kernel `mode` field and event are not yet sent by the host (the host plan mode stays guard-enforced).

## Remains
- Phase 215.4: send `mode` to the kernel so guards and core agree.
- Full `mix test` at the join (orchestrator).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-39 `mode` not sent to the kernel: **fixed** — 3488f59b (#319); `session.ex` sends `kernel_mode/1` at open and on switch.
