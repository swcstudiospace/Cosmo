# ADR 0003: A Rattle core around a guest machine

- **Status:** proposed (2026-12-21)
- **Deciders:** Spectrum Web Co
- **Supersedes, if accepted:** the one-process rule of [ADR 0001](0001-prime-merge-architecture.md) and [ADR 0002](0002-prime-runtime-integration.md), for the rewritten core only. The Python tool host is unchanged by this record.
- **Specification:** [Rattle core specification](../rattle-core-spec.md)

## Context

Omega Prime is one Python process whose loop ports Hermes Agent's conversation loop and oh-my-pi's harness behavior. Its tools run commands on the machine that hosts it, and a turn emits no output until a command has finished.

The goal is a rewrite of the agent logic in [Rattle](https://github.com/anthropics/rattle), merged with the agent logic of Evot, Hermes Agent and oh-my-pi, with tool calls running on a machine that Omega Prime owns: an [Asterinas](https://asterinas.github.io/book/index.html) kernel in a virtual machine, with output streamed to the Space as it is produced.

Reading Rattle's repository changed two assumptions behind that goal:

- Rattle does not start virtual machines. The demonstration in which Linux boots a second Linux runs on a formal model of an x86 processor, written in Lean, and takes minutes. A Rattle program cannot start a virtual machine or any other process.
- Rattle's library has sockets, files and threads, but no TLS, no JSON and no package manager. A Rattle program cannot call a model API over HTTPS by itself.

Rattle is also a research preview that its authors do not maintain, and it builds for x86-64 Linux only.

## Decision

Rewrite the agent logic as a Rattle program, the core, and give it three small helpers that are not Rattle:

1. A **model gateway** on loopback that adds TLS and the provider's key.
2. A **guest machine**, Asterinas under QEMU, started by a service, with an **executor** inside that runs file and command requests and streams their output.
3. An **event relay** that ships the core's event file to the Space.

The core holds the loop, the tools' logic, context management, skills, memory, delegation and all state. It holds no secret and runs no command.

The Python loop stays the reference. The port is tested against it script by script, and replaces it only when the transcripts match apart from the fixes that the specification lists.

## Alternatives considered

1. **Everything in Rattle.** Not possible today: no TLS and no way to start a process or a virtual machine.
2. **Call C from Rattle for TLS and processes.** Possible, but a program that calls foreign code gets no theorem, which gives up the reason for choosing Rattle.
3. **Boot the guest on Rattle's processor model.** The model can boot Linux, but at a speed that suits proofs, not tool calls, and its runner says that it is not a security sandbox.
4. **Keep Python and move only tool execution into a guest.** The smallest change, and it would fix the pauses during long commands. It gives up the verified core. It remains the fallback if Rattle proves too immature, since the executor protocol is the same.
5. **Write the core in Rust.** Mature, with every library the core lacks. It gives memory safety but not proofs of the loop's rules.

## Consequences

- There are four processes to deploy and watch where there was one. A service file and a health check for each are part of the work.
- The core can be proved against stated rules: every tool call gets exactly one result, a turn never ends on a tool row, budgets hold, compaction keeps rounds whole.
- A fault in the core cannot leak a key or run a command on the host, because it has neither.
- Tool calls run where the bot's own files are, and their output is streamed as events.
- The port carries its own JSON, HTTP and event-stream code, which is new code to test.
- The work depends on a compiler that takes hours to build and on a language that may not be developed further. The parity tests and alternative 4 bound that risk.
- Speed depends on the host. Without hardware virtualization the guest runs under software emulation, which Asterinas' documentation calls much slower.
