# Verified tool and skill calls

Every tool call and every skill load is checked byte for byte. The checks exist twice, like the
rest of the kernel:

- **Specification:** Rattle, proved, under `kernel/core/` (`evidence`, `tool_call`,
  `skill_call`, `verify_port`).
- **Production:** the Rust twin, `cosmo_host/native/cosmo_kernel/src/verify/`, built as
  `cosmo_verify_port`.

Neither side knows a tool or a skill by name. Each request carries its descriptor, taken at run
time from the running tool list or from the skill manifest
(`cosmo_host/priv/skills/manifest.json`). A new tool or skill needs no verifier change.

The host can run either binary: `config :cosmo_host, :agent_verify_binary` (default
`priv/native/cosmo_verify_port`, the Rust twin).

## Port

`cosmo_verify_port` reads and writes frames on standard input and output: a 4-byte big-endian
length, then one JSON object of at most 4 MiB (4,194,304 bytes). It keeps no state between
requests. It answers each request frame with one reply frame.

| Input | Behaviour | Exit |
|---|---|---|
| End of input between frames | stop | 0 |
| End of input inside a frame, or a read error | stop | 2 |
| Announced length over 4 MiB | reply `{"error":"frame too large"}`, stop | 3 |
| Output cannot be written | stop | 5 |

### Encoding

- Byte strings are lowercase hex (`0-9a-f`, even length). Uppercase or odd length is a bad
  request.
- Numbers (`bytes`, `cap`, `output_len`) are decimal integers from 0 to 4,294,967,295, with no
  sign, fraction or exponent.
- Every JSON string is compared after unescaping.
- Unknown request keys are ignored. A repeated key that the verifier reads, or any repeated key
  of `types`, is a bad request.

### Requests and errors

A request is an object with `"machine"` (`"tool"` or `"skill"`) and `"event"`. A malformed
request answers one of these, exactly:

| Reply | When |
|---|---|
| `{"error":"invalid JSON"}` | the payload is not JSON |
| `{"error":"expected an object"}` | the payload is not an object |
| `{"error":"missing machine"}` | no string `machine` |
| `{"error":"unknown machine"}` | `machine` is neither `tool` nor `skill` |
| `{"error":"missing event"}` | no string `event` |
| `{"error":"unknown event"}` | the machine has no such event |
| `{"error":"bad request"}` | a required field is missing, mistyped, duplicated or not valid hex, or `cap` is under the marker length |

`RESET` (either machine) answers `{"accepted":true}`.

### Verdict reply

```json
{"accepted":true,"verdict":"verified","reason":"ok","sha256":"<64 hex>"}
```

- `verdict` is `verified`, `truncated` or `failed`.
- `reason` is `ok` for `verified`, `cut` for `truncated`, and for `failed` the first check that
  failed, in the order listed per event.
- `sha256` is the SHA-256 of the event's subject bytes (listed per event). It is present on every
  verdict, `failed` included, except for tool `LOAD`, which omits it.

## Delivery relation

Used by tool `CALL` and skill `CALL`. The host keeps text only, so it first replaces invalid UTF-8
in a tool's output with U+FFFD; that text is the output below. The request has `cap` (the largest
delivered size), `marker`
(hex, the note added to a cut result), `output_len` (the size of the tool's whole output),
`output` (hex, its first bytes) and `delivered` (hex, what the host keeps and shows the model).

- `output_len <= cap`: `output` must be the whole output, `len(output) == output_len`, else
  `output_length`. Then `delivered == output`, else `output_changed`. Verdict `verified`.
- `output_len > cap`: let `limit = cap - len(marker)`. `output` must hold at least `limit + 1`
  bytes and at most `output_len`, else `output_length`. Let `k` be the largest `k <= limit` such
  that `k == 0` or `output[k]` is not a UTF-8 continuation byte (`0x80..=0xBF`). Then
  `delivered == output[0..k] ++ marker`, else `output_changed`. Verdict `truncated`.

So a result is never reported whole when it was cut, and a cut result is exactly the prefix plus
the marker.

## Tool events

A tool descriptor:

```json
{"name":"workspace_read","class":"read","decision":"allow","required":["path"],
 "types":{"path":"string","offset":"integer","limit":"integer"}}
```

All five keys are needed. It is valid when:

- `name` is 1 to 128 bytes with no byte under `0x20`, no `"` and no `\`;
- `class` is `read`, `write`, `execute` or `external`;
- `decision` is `allow`, `ask` or `deny`;
- `required` is an array of at most 256 strings;
- `types` is an object of at most 256 members whose values are `string`, `integer`, `number`,
  `boolean`, `object`, `array`, `null` or `any`. A larger one is `descriptor` whatever its keys.

### `LOAD`

`{"machine":"tool","event":"LOAD","tool":<descriptor>}`. Fails with `descriptor`. No `sha256`.

### `GATE`

Checked before the call runs.

```json
{"machine":"tool","event":"GATE","tool":<descriptor>,
 "call":{"name":"shell_exec","approved":true},
 "decided":"<hex of the JSON arguments the gate or operator decided on>",
 "executed":"<hex of the JSON arguments about to run>"}
```

Checks in order: `descriptor`; `name` (`call.name` equals `tool.name`); `approval` (`decision`
is `deny`, or `class` is `external` and `approved` is false); `args_changed` (`decided` differs
from `executed`); `args` (`executed` is not a JSON object); then the checks of the arguments:

- `truncated_args`: `executed` has a top-level `"_truncated": true` and `class` is not `read`;
- `missing_argument`: a `required` name is absent or `null` in `executed`;
- `wrong_type`: a member of `executed` named in `types` has another JSON kind (`integer` and
  `number` both accept any number; `any` accepts anything; `null` is accepted for every type).

Subject: the `executed` bytes. A call that fails any check does not run.

### `CALL`

Checked after the call ran, before its result is journalled.

```json
{"machine":"tool","event":"CALL","tool":<descriptor>,
 "call":{"name":"workspace_read","approved":false,"ok":true},
 "decided":"<hex>","executed":"<hex>",
 "cap":65536,"marker":"<hex>","output_len":5,"output":"68656c6c6f","delivered":"68656c6c6f"}
```

Checks in order: `descriptor`, `name`, `approval`, `args_changed`, `args` (as `GATE`); then, only
when `call.ok` is true, `truncated_args`, `missing_argument` and `wrong_type` (as `GATE`), so that
a tool's own refusal is delivered as such; then the delivery relation. Subject: the `delivered` bytes.

### `EFFECT`

A write is read back and compared with what was meant to be written.

`{"machine":"tool","event":"EFFECT","expected":"<hex>","observed":"<hex>"}`. Fails with
`effect_mismatch`. Subject: the `observed` bytes.

`EFFECT` is detection, not prevention: the write has happened by the time it is read back. The
host does not roll it back, because the bytes found may be another writer's. The call fails, says
the file was left as found, and a later read shows what is there.

## Skill events

A skill descriptor is its manifest entry:

```json
{"id":"commands/audit","path":"commands/audit/SKILL.json","bytes":1034,"sha256":"<64 hex>"}
```

It is valid when `id` is 1 to 256 bytes with no byte under `0x20`, no `"` and no `\`, `path` is
`id` followed by `/SKILL.json`, and `sha256` is 64 lowercase hex digits. Extra keys are ignored.
The subject of both events is the file's bytes.

### `LOAD`

Checked every time a carried skill file is read.

`{"machine":"skill","event":"LOAD","skill":<descriptor>,"file":"<hex>"}`. Checks in order:
`descriptor`; `length` (`len(file)` differs from `bytes`); `digest` (SHA-256 of `file` differs
from `sha256`).

### `CALL`

Checked after `skill_read` ran, on what the model is given.

```json
{"machine":"skill","event":"CALL","skill":<descriptor>,"file":"<hex>",
 "cap":65536,"marker":"<hex>","output_len":1400,"output":"<hex of the whole result>",
 "delivered":"<hex>"}
```

Checks in order: `descriptor`, `length`, `digest`; `output_length` (`len(output)` differs from
`output_len`: the whole result is required); `wrong_skill` (`output` is not a JSON object holding
`id`, `path`, `sha256`, `bytes` and `content` exactly once each, or `id`, `path`, `sha256` or
`bytes` differ from the descriptor); `content` (the unescaped `content` string differs from
`file`); then the delivery relation, which gives the verdict.

## Proved properties

Building the Rattle crates proves that no function panics or runs forever, and that:

- `verified` from tool `CALL` implies the decided and executed argument bytes are equal and the
  delivered bytes are the output bytes;
- `verified` from skill `CALL` implies the delivered bytes are the output bytes, the file has the
  manifest's length, and the file is the bytes the check took as the result's `content`;
- `truncated` implies the delivered bytes are a prefix of the output followed by the marker.

Not proved: that those `content` bytes are the unescaped `content` member of the output (JSON
reading), and that SHA-256 matches its standard. Both are covered by tests, the published SHA-256
vectors and agreement with the Rust twin on `kernel/conformance/verify.jsonl`.

## In the host

| Seam | Check |
|---|---|
| Tool list resolution | tool `LOAD` for each descriptor |
| `Skills.read` (agent, HTTP and connector surfaces) | skill `LOAD` |
| Before a session runs a call | tool `GATE` |
| Before a session journals a result | tool `CALL`, and skill `CALL` for `skill_read` |
| `workspace_write` and `workspace_edit` | tool `EFFECT` on the bytes read back |

`config :cosmo_host, :agent_verify_calls` is `:enforce` (default), `:record` or `:off`
(`:agent_verify` is the unrelated verify-nudge switch). Under
`:enforce` a `failed` verdict, or a verifier that cannot answer, fails the call: a `GATE` failure
runs nothing, and a later failure replaces the result with the reason. `:record` journals the
verdict and changes nothing. The journal's `outcome` entry of each call carries
`"verify": {"verdict", "reason", "sha256"}`.

A cut result carries the marker `"\n[... truncated ...]"`, within the 65,536-byte cap.

`mix verify.carried` loads every carried skill and every default tool descriptor through the
verifier.
