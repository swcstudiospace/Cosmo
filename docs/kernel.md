# The Rattle kernel

`kernel/` holds Cosmo's kernel as **proved specifications written in
Rattle**, together with the Rust twins production runs and the conformance
material that binds the two.

## The programmes

Under `kernel/core/`, one directory per programme, each with its sources
(`src/*.rt`) and tests:

| Programme | Role |
| --- | --- |
| `phase` | The phase machine (1.3.0): seven states, eighteen events, a refused event changes nothing; `landed` is terminal and reached only from `active`, with evidence; `active` carries a heartbeat lease and a lapsed lease orphans the node; `dormant` is armed idleness with a recorded wake condition and check-in cadence, orphaned by the same lapse if the cadence dies |
| `turn` | The turn machine and its policy — the agent's per-turn core |
| `cycle` | The cycle machine (`observe` and its stages) |
| `protocol` | The wire protocol: envelope, body, effect, session, JSON |
| `evidence` | Evidence documents and SHA-256 |
| `edit` | Edit operations |
| `tool_call` | The tool-call verifier — what a tool call must prove before it runs |
| `skill_call` | The skill-call verifier — the same discipline for skill loads |
| `verify_port` | The verify port: framed-JSON verification as a standalone programme |
| `kernel_port` | The kernel port programme |
| `main` | The composed kernel entry |

Provenance is recorded, not implied: `kernel/sources.toml` lists every
upstream source Forge took from, at the pinned commit, with its licence and
whether files may be ported (`use = "code"`) or only behaviour re-implemented
(`use = "ideas"`); `kernel/FORGE_COMMIT` and `kernel/NOTICE` carry the rest
of the provenance record.

## The honest proof scope

The Rattle programmes are proved for **panic-freedom and termination**.
That is the whole claim, and it is a claim about the Rattle code.

Production does not run the Rattle code. It runs **Rust twins**:

- the phase and cycle steps as NIFs in `cosmo_native`
  (`CosmoHost.Native.phase_step`, `cycle_step`);
- the turn core and the verifier as standalone port processes built from
  `cosmo_kernel` (`cosmo_turn_port`, `cosmo_verify_port`), speaking framed
  JSON on stdio.

The twins are **not proved**. They are held to the specification by
**conformance**: `kernel/conformance/` carries vectors (`phase.jsonl`,
`cycle.jsonl`, `echo.jsonl`, `verify.jsonl`, and the `turn/` set) that the
runner (`run.exs`) executes against both sides, and the repository's kernel
conformance CI leg runs them on every change. A proved oracle is a testing
instrument of the strongest kind — it is not a proof about the twin, and
this documentation does not upgrade it into one.

## Byte-level verification of calls

Since the verified-calls build (phases 220–223), every tool call and every
skill load is checked byte for byte before it runs, by the verifier
programmes above: the specification in Rattle (`evidence`, `tool_call`,
`skill_call`, `verify_port`), the production twin in
`cosmo_host/native/cosmo_kernel/src/verify/`. Neither side knows a tool or a
skill by name — each request carries its descriptor, taken at run time from
the running tool list or the skill manifest. The full protocol is its own
chapter: [Verified tool and skill calls](verification.md).

## Toolchain

`kernel/toolchain/` holds the working tools: `fetch-rattle.sh` and
`use-rattle.sh` (the pinned Rattle toolchain — `RATTLE_COMMIT` records the
pin), and `test.sh`, which runs the kernel's Bazel suite (`bazel test //...`),
falling back to QEMU for the Rattle harness executables on processors
without AVX2. The kernel has its own Bazel module (`kernel/MODULE.bazel`,
`kernel/BUILD.bazel`).
