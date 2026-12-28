# v25 Verified calls — requirements

Every tool call and every skill load is checked byte for byte, by a proved Rattle specification and a Rust twin, and the host acts on the verdict. Specification: `docs/verification.md`.

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- The verifier knows no tool or skill by name; every request carries its descriptor. Gates are never weakened.

## Requirements

| ID | Phase | Requirement |
| --- | --- | --- |
| VER-01 | 220 | `cosmo_verify_port` speaks 4-byte big-endian length + one JSON object of at most 4,194,304 bytes, keeps no state, answers each request frame once, and exits 0, 2, 3 or 5 as the Port table of docs/verification.md says. |
| VER-02 | 220 | Requests are decoded strictly (lowercase even-length hex, uint32 numbers, unknown keys ignored, duplicated keys refused) and every malformed request answers its exact error reply; `RESET` answers accepted on both machines. |
| VER-03 | 220 | The delivery relation gives `verified`, `truncated` or `failed` (`output_length`, `output_changed`), cuts on a UTF-8 boundary, and `truncated` is proved to mean a prefix of the output followed by the marker. |
| VER-04 | 220 | Verdict replies carry `verdict`, `reason` and `sha256`; SHA-256 passes the published test vectors; building the Rattle crates proves no function panics or runs forever. |
| VER-05 | 221 | Tool `LOAD` fails with `descriptor` on any descriptor that is not valid per docs/verification.md, and its reply has no `sha256`. |
| VER-06 | 221 | Tool `GATE` checks `descriptor`, `name`, `approval`, `args_changed`, `args` in that order and reports the first failure. |
| VER-07 | 221 | Tool `CALL` runs the `GATE` checks, then (only when `call.ok`) `truncated_args`, `missing_argument`, `wrong_type`, then the delivery relation; `verified` is proved to mean decided equals executed and delivered equals output. |
| VER-08 | 221 | Tool `EFFECT` fails with `effect_mismatch` when the bytes read back differ from the bytes meant to be written. |
| VER-09 | 222 | Skill `LOAD` checks `descriptor`, `length`, `digest` against the manifest entry. |
| VER-10 | 222 | Skill `CALL` checks `descriptor`, `length`, `digest`, `output_length`, `wrong_skill`, `content`, then the delivery relation; `verified` is proved to mean delivered equals output, the unescaped content equals the file and the file has the manifest's length. |
| VER-11 | 221 | Every tool case in kernel/conformance/verify.jsonl gets the same reply from the Rattle port and the Rust twin. |
| VER-12 | 222 | Every skill case in kernel/conformance/verify.jsonl gets the same reply from the Rattle port and the Rust twin. |
| VER-13 | 223 | The host checks each seam: tool `LOAD` at tool list resolution, skill `LOAD` in `Skills.read` (agent, HTTP and connector), `GATE` before a call runs, `CALL` (tool, plus skill for `skill_read`) before a result is journalled, `EFFECT` for `workspace_write` and `workspace_edit`. |
| VER-14 | 223 | `:agent_verify_calls` is `:enforce` (default), `:record` or `:off`; under `:enforce` a failed verdict or a verifier that cannot answer fails the call (a `GATE` failure runs nothing); the journal outcome entry carries `verify: {verdict, reason, sha256}`. |
| VER-15 | 223 | A cut result carries the marker `"\n[... truncated ...]"` within the 65,536-byte cap. |
| VER-16 | 223 | `mix verify.carried` loads every carried skill and every default tool descriptor through the verifier with no failure. |
| VER-17 | 223 | CI builds both ports and runs verify.jsonl on each; the release builds the Rust port; `:agent_verify_binary` selects which binary the host runs (default `priv/native/cosmo_verify_port`). |

## Waves

```mermaid
graph LR
  A220[220 evidence core] --> B221[221 tool-call verifier]
  A220 --> B222[222 skill-call verifier]
  B221 --> C223[223 verified host]
  B222 --> C223
```
