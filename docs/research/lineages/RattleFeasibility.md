**Verdict:** a Rattle kernel is feasible only as a small pure core running as a standalone process behind an Erlang Port. It cannot go in a NIF on this server, and upstream says not to use Rattle in production.

**I built and ran nothing.** `bash` returned `POLICY_DENIED`, `exec` returned "requires approval, unavailable on this host", and file writes are limited to the workspace. So there are no files under `/tmp/rattle-feasibility/`, and the PoC below is unrun. Everything here comes from reading files, including records of earlier runs.

Paths: `R` = `~/src/repos/rattle`, `F` = `~/src/repos/Forge`, `C` = `Cosmo/.wt/orch-base`.

## Findings, ranked
1. **`~/src/repos/Forge` already implements this pattern.** Check it before designing a new kernel.
   - It has a Rattle core, an Elixir/OTP host and proofs, and sets out to merge oh-my-pi, prime-agent, hermes-agent and evot (`F/README.md:3`). That overlaps the owner's request.
   - It is at phase 8 of 25, with no real model or guest machine yet (`F/README.md:5`).
   - `F/bazel-bin/core/main/forge_core` and its `.verdict` exist.
   - Its records say the Port tests pass under QEMU: echo up to 1 MiB, exit statuses and fuzzing (`F/.planning/phases/04-core-protocol/04-01-SUMMARY.md:9`).
2. **This CPU cannot run Rattle output natively.**
   - The Xeon E5-2697 v2 has no AVX2, so binaries run through `qemu-x86_64 -cpu max` (`/data/dev/rattle/bin/run-x86-64-v3:4-5`).
   - The proofs assume an x86-64-v3 processor covered by Rattle's model (`R/rattle/docs/THREAT_MODEL.md:33`, `THREAT_MODEL_DETAILS.md:238-240`). That a QEMU CPU is outside that model is [INFERENCE].
   - Forge records that a Rattle test program died with an illegal instruction without QEMU (`F/docs/SPEC.md:64`).
3. **Upstream maturity.**
   - It is an unmaintained research preview, not security audited, with known soundness holes: "do not use either for production" (`R/README.md:3,6,72`).
   - The source-to-MIR front end is trusted and silently miscompiles some programs (`R/rattle/docs/THREAT_MODEL.md:22,63`).
4. **The installed toolchain works, based on records.**
   - `/data/dev/rattle/state` says `DONE` at 2026-12-22T08:43Z, commit `3237c1496`. `build.log:1641` says stages 4 and 5 are equal.
   - Forge pins the same commit and built with this compiler (`F/toolchain/RATTLE_COMMIT`, `F/local/rattle.sh:3`).
   - `/data/dev/env.sh:12` puts Rattle, Elixir and Erlang 29 on `PATH`.
   - Cosmo's spike says Rattle could not be bootstrapped and needed the owner's go-ahead (`C/cosmo_host/test/spike/rattle_core_corpus_test.exs:6-13`). The build is now done; I found no record of that approval.

## Toolchain capabilities and limits for the kernel design
- **Targets:**
  - x86-64 Linux only (`R/rattle/README.md:25`).
  - Executables, or libraries joined into an executable or shared object by `rattle link`/`rattle_join` (`R/rattle/compiler/backend/abi/ffi/README.md:77-83,127-140`).
  - I found no `no_std` mode documented and did not search exhaustively.
- **C FFI works both ways:** `extern` imports and `#[no_mangle] extern "C"` exports (ffi README `:5-44`). The cost:
  - Each import's contract becomes an unchecked axiom (`THREAT_MODEL.md:45`).
  - A program that foreign code calls into needs `proved = False` (`docs/GUIDE.md:280`, `REFERENCE.md:523`).
  - Whole-program verdicts refuse `extern "C" fn` (ffi README `:172`).
- **Runtime failures:** a panic kills the process with `SIGILL`, and stack overflow with `SIGTRAP` (`GUIDE.md:236`). A verified program can still run out of stack or heap (`THREAT_MODEL.md:15`).
- **Standard library:**
  - It has `stdin` and raw fd read/write (`library/std/src/io/input.rt:20`), `Vec`, `String`, `BTreeMap` and `HashMap`.
  - Many collection and iterator methods have no functional contracts (`REFERENCE.md:522`).
  - It cannot start processes and has no `mmap` or `io_uring` (`GUIDE.md:278`, `REFERENCE.md:521`).
- **No SHA-256 or JSON library found.**
  - The interpreter's `sha256.rt` only does four rounds.
  - Forge has its own parser at `F/core/protocol/src/json.rt`.
- **Language:** no `static mut`, `union`, procedural macros, build scripts or package manager, so no serde or crates.io (`REFERENCE.md:520`).
- **Proof limits:**
  - Some valid code gets no generated proof, or one that fails to check.
  - Very large crates exceed the prover's step limit (`REFERENCE.md:524-528`).
  - The proofs make no claim about time, memory or side channels (`THREAT_MODEL.md:17`).
- **Proof workflow:** `requires`/`ensures` clauses are written in AnTT, with `specs/` and `proofs/` folders, built by Bazel. `.dev` targets recheck incrementally but give no verdict (`REFERENCE.md:42`). `rattle build --unproved` skips proofs and then guarantees nothing.
- **Build times on this server under QEMU:**
  - First proof build, including Rattle's libraries: 21 min and 36 min (`F/.planning/phases/04-…/04-01-SUMMARY.md:7`, `05-…/05-01-SUMMARY.md:7`).
  - Forge's Bazel `java.log` (output base `c3243cc5…`) shows critical paths of 2218 s (`:345`), 112 s (`:447`) and 127 s (`:6294`). The other entries I saw were seconds to tens of seconds.
- **Per-call latency and QEMU startup time:** not measured.

## Integration pattern
**(a) Standalone executable over a Port with `packet: 4`: recommended.**
- A crash shows up as `exit_status` and can be supervised.
- QEMU only wraps the kernel.
- It works today (`F/host/lib/forge/core_port.ex:17-23`, `F/core/main/src/main.rt:60-101`).

**(b) Rattle inside a Rust NIF: rejected.**
- The native BEAM would execute x86-64-v3 code on a CPU without it.
- A panic would kill the whole VM.
- There would be no whole-program proof.
- Forge rejects NIFs for the crash reason (`F/docs/SPEC.md:72`).

**(c) Rattle as a reference for Rust or Elixir twins:** tests only, not proof, which is what the current spike does.

**Design consequences**
- Keep the kernel a pure `#![total]` library with a thin `#[unconfined]` IO `main`.
- Keep durable state, ledger lookups (LAND layer 2), tools and hashing in the host. The existing Rust NIF can keep hashing with `sha2`.
- Port candidate (c), the guard predicates, first. Candidate (b) needs a SHA-256 written first.
- `canonical.ex:22-23` cites a CognitiveOS Rattle `canonical.rt`. A filename search under both `src/repos` trees found only the compiler's unrelated file. I did not search git history.

## PoC (unrun; syntax modelled on Forge and `R/rattle/tests/programs/steps`)
Setup:
```sh
source /data/dev/env.sh; P=/tmp/rattle-feasibility; mkdir -p $P/src $P/local; cd $P
cp $F/.bazelversion $F/user.bazelrc .; cp $F/local/{BUILD.bazel,rattle.sh} local/
sed 's/--lockfile_mode=error/--lockfile_mode=update/' $F/.bazelrc > .bazelrc
cat > MODULE.bazel <<'E'
module(name = "qr_poc")
bazel_dep(name = "rattle")
local_path_override(module_name = "rattle", path = "/data/dev/src/rattle/rattle")
bazel_dep(name = "rules_shell", version = "0.8.0")
E
cat > BUILD.bazel <<'E'
load("@rattle//bazel:rules.bzl", "rattle_binary")
rattle_binary(name = "phase_guard", deps = ["@rattle//library/std"])
E
```
`src/main.rt`, where states are 0–4 = proposed, active, gated, held, landed, and events 0–8 follow `machine.ex:32-41`:
```rattle
#![targets("x86_64-linux")]
use std::io::{self, Errno};

#[total]
fn step(state: u8, event: u8, origin: u8, evidence: bool) -> u8
    requires { (state < 5) × (origin < 5) }
    ensures { (result < 5) × (state ≡ 4 → result ≡ 4)
              × (result ≡ 4 → (state ≡ 4) ⊎ ((state ≡ 1) × (evidence ≡ true))) }
{
    if state == 0 && event == 0 { 1 }
    else if state == 1 && event == 1 { 2 }
    else if state == 1 && event == 8 && evidence { 4 }
    else if state == 2 && event == 2 { 1 }
    else if state == 2 && event == 3 { 3 }
    else if (state == 1 || state == 2) && (event == 4 || event == 5) { 3 }
    else if state == 3 && event == 6 && (origin == 1 || origin == 2) { origin }
    else if state == 3 && event == 7 { 0 }
    else { state }
}

#[unconfined]
fn fill(buffer: &mut [u8]) -> bool {
    let size = buffer.len();
    let mut filled: usize = 0;
    while filled < size {
        match io::read(0, buffer.split_at_mut(filled).1) {
            Ok(0) => return false,
            Ok(count) => filled += count,
            Err(Errno(errno)) => { if errno != 4 { return false; } }
        }
    }
    true
}

#[unconfined]
fn main() -> u8 {
    loop {
        let mut prefix = [0u8; 4];
        if !fill(&mut prefix) { return 0; }
        if u32::from_be_bytes(prefix) != 4 { return 3; }
        let mut b = [0u8; 4];
        if !fill(&mut b) { return 2; }
        let (state, event, origin) = (b[0], b[1], b[2]);
        if state >= 5 || origin >= 5 { return 4; }
        let next = step(state, event, origin, b[3] == 1);
        let ok: u8 = if next != state { 1 } else { 0 };
        let reply = [0, 0, 0, 2, ok, next];
        if io::write_all(1, &reply).is_err() { return 5; }
    }
}
```
`drive.exs`:
```elixir
k = "/tmp/rattle-feasibility/bazel-bin/phase_guard"
{exe, args} = if File.read!("/proc/cpuinfo") =~ ~r/\bavx2\b/, do: {k, []},
  else: {System.find_executable("qemu-x86_64"), ["-cpu", "max", k]}
port = Port.open({:spawn_executable, exe}, [:binary, :exit_status, packet: 4, args: args])
ask = fn s, e, o, v ->
  Port.command(port, <<s, e, o, v>>)
  receive do
    {^port, {:data, <<ok, n>>}} -> {ok, n}
    {^port, {:exit_status, c}} -> {:exit, c}
  after 30_000 -> :timeout end
end
{us, r} = :timer.tc(fn -> ask.(0, 0, 0, 0) end); IO.inspect({us, r}, label: "cold")
IO.inspect([ask.(1,8,0,0), ask.(1,8,0,1), ask.(4,4,0,0)])   # expect [{0,1},{1,4},{0,4}]
{us, _} = :timer.tc(fn -> for _ <- 1..10_000, do: ask.(0,0,0,0) end); IO.puts("us/call #{us/10_000}")
IO.inspect(ask.(9,0,0,0))                                   # expect {:exit, 4}
```
Run:
```sh
time bazel build //:phase_guard   # new workspace: expect a long first proof build
time elixir drive.exs
```
To check the proof has teeth, delete `&& (origin == 1 || origin == 2)`. The build should fail, because a held node could then resume straight to landed.

## Effort risks
- Proof authoring for anything beyond small state machines, especially maps, iterators and strings.
- Owning a pinned compiler that takes 4–6 hours to bootstrap (`R/rattle/README.md:55`), with a QEMU workaround on this host.
- Two diverging kernels if Cosmo builds its own alongside Forge.
- No stated guarantee on this hardware. An AVX2 host removes the QEMU problem, but not the upstream caveats.

**Decision for Main or the owner:** should Cosmo reuse or vendor Forge's core and protocol, or build a separate Quantum Rainforest kernel? My recommendation is to reuse Forge's, pending a review of it against Cosmo's needs.
