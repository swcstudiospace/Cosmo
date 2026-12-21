# Rattle core specification

- **Status:** draft for review. Nothing here has been compiled: the Rattle compiler was still being built when this was written.
- **Decision record:** [ADR 0003](adr/0003-rattle-core-around-a-guest-machine.md).
- **Read from:** this repository at `861e2bf`, Rattle at `3237c1496`, Asterinas 0.19.0, and the Evot, Hermes Agent and oh-my-pi repositories as they stood on 2026-12-21.

This page specifies a rewrite of Omega Prime's agent logic in [Rattle](https://github.com/anthropics/rattle), with tool calls running on a guest machine that Omega Prime owns. It records what the Python does today, what the port keeps, what it fixes, and what it adds from Evot, Hermes Agent and oh-my-pi. Where this page and the Python disagree about current behavior, the Python wins and this page has a bug.

## Scope

In scope is the agent logic only: the conversation loop, the tool system, context management, skills, memory, delegation, and the stream of events that leaves the process.

Out of scope: every user interface, the Telegram, Discord and X connectors, the dashboard, and the tool families that are not agent logic (Lead, Mobile, Web, Infra, App packs, Systems, Quality, Ultrathink, Swarm, Red Team, Engine, browser). They stay in Python and can reach the new core as a client.

## What Rattle can and cannot do

These limits come from Rattle's own documentation and library, and they shape every section below.

| Need | Rattle today | Consequence |
|---|---|---|
| Sockets, files, threads, collections | In `std` (`net`, `fs`, `io`, `thread`, `collections`) | The core can talk TCP and keep state on disk. |
| TLS | None | The core cannot call a model API over HTTPS. A local gateway adds TLS. |
| JSON, HTTP, server-sent events | None, and no package manager | The core carries its own parsers. |
| Starting a process | Not in `std` | The core cannot run a command. A guest executor does. |
| Starting a virtual machine | Not possible | The Linux-in-a-VM demo in Rattle's repository runs on a formal processor model written in Lean, which takes minutes to boot. A service outside the core starts the machine. |
| Platforms | x86-64 Linux only | The host that runs the core must be x86-64 Linux. |
| Maturity | Research preview, not maintained, not security audited | The Python loop stays the reference until the port matches it. |

Calling C from Rattle is possible, but a program that does so gets no theorem, so the port uses none.

## Process layout

```mermaid
flowchart LR
    CLIENT["Client: Space, KanbanOS, MCP host"] -- "prompt, steer" --> CORE
    subgraph HOST["Host: x86-64 Linux"]
        CORE["omega-prime-core (Rattle)"]
        GATE["Model gateway (adds TLS and keys)"]
        SINK["Event relay"]
        VMM["QEMU, started by a service"]
    end
    CORE -- "plain HTTP, loopback" --> GATE
    GATE -- "HTTPS" --> API["Model APIs"]
    CORE -- "events, JSON lines" --> SINK
    SINK --> SPACE["Space"]
    CORE -- "tool frames, TCP" --> EXEC
    subgraph GUEST["Guest: Asterinas"]
        EXEC["Guest executor"]
        WORK["Work tree, shell, compilers"]
    end
    VMM --- GUEST
    EXEC --- WORK
```

Four parts, and only the first is Rattle:

1. **The core** holds the loop and all state. It never touches a secret, never opens a TLS connection and never runs a command.
2. **The model gateway** listens on loopback, adds the provider's key and TLS, and forwards. It is small and has no agent logic.
3. **The guest machine** is an Asterinas kernel under QEMU, with a small executor inside that runs each file and command request and streams the output back. A service starts and stops it.
4. **The event relay** ships the core's event file to the Space.

This breaks the one-process rule of [ADR 0001](adr/0001-prime-merge-architecture.md), which rejected a sidecar. ADR 0003 records why.

### Where it runs

The core and the guest are to run on the Muse machine, not on the VPS. Three facts about that machine are not known yet and decide how the guest runs:

- Whether it is x86-64 Linux. Rattle builds nothing else.
- Whether it offers hardware virtualization to its own guests. With it, QEMU runs Asterinas at near native speed. Without it, QEMU falls back to software emulation, which Asterinas' documentation calls "much slower".
- Whether a service there may start QEMU and keep a disk image of 10 to 16 GB.

Asterinas itself says that its distribution "is not ready for production use". Its documentation lists Bash, Python 3, Node.js, Git, GCC, Rust and curl as verified to run, 244 system calls as supported, an ext2 root file system, and a known problem that cached file data is not freed under memory pressure. The executor protocol below does not depend on Asterinas, so the same core can drive an ordinary Linux guest if Asterinas falls short.

## Data model

The Python keeps one mutable list of rows per conversation (`omega_prime/agent/conversation_loop.py:57-146`). The port keeps the same shapes, as a typed enum.

| Row | Fields |
|---|---|
| System | `content` |
| User | `content`, optional `display_kind` (`steer`, `notice`, `summary`) |
| Assistant text | `content` |
| Assistant call | `content`, `tool_calls`: ordered list of `{id, name, arguments}` |
| Tool | `name`, `tool_call_id`, `content`, flags `is_error` and `useless` |

`arguments` is a JSON object. A model that sends a string has it parsed once at the boundary.

The agent's settings that the loop reads: the model, the tool map, `max_iterations` (90), an iteration budget, an optional output budget in characters, an interrupt flag, a pause gate, pending steer text, a session lease, the hooks, plan mode, and the journal.

## The turn

`run_conversation` (`omega_prime/agent/conversation_loop.py:149`) runs one turn. The port keeps these steps in this order:

1. Take the session lease. A held lease fails the call.
2. Emit `turn_start` and open the journal run.
3. Install the system row at index 0 if the conversation has none. It is built once and never rebuilt.
4. Append the user row and any notices.
5. Refill the per-turn budget, unless the caller supplied one.
6. Repeat while fewer than `max_iterations` model calls were made and budget remains:
   1. Wait at the pause gate, then check the interrupt flag.
   2. Run the `before_model` hooks in registration order. The first hook that returns a stop ends the turn.
   3. Consume one unit of budget.
   4. Call the model with the rows and the tool schemas.
   5. Charge the output budget for the reply's text.
   6. If the reply has tool calls, run the tool round and go to 6.1.
   7. Otherwise append the assistant text row. With no goal or autonomous hook the turn ends. With one, the hook either ends the turn or appends a continuation row and the loop goes on.
7. Finalize: if the last row is a tool row, append a synthetic assistant row so that a turn never ends on a tool row.
8. Emit `turn_end`, finish the journal run, restore the tools and release the lease on every path.

### How a turn ends

Every turn ends with exactly one reason. The port makes this a closed enum.

| Reason | When |
|---|---|
| `text_response` | The model answered with text and no tool calls. Only this one counts as completed. |
| `interrupted_by_user` | The interrupt flag was set. |
| `stopped_before_model` | A hook stopped the turn, or its own reason string. |
| `budget_exhausted` | The iteration budget ran out. |
| `max_iterations_reached` | 90 model calls, by default. |
| `output_budget_exceeded` | The reply would pass the character budget. The offending reply is not appended. |
| `pending_tool_result` | The loop stopped with a tool row last. |
| `policy_refused`, `approval_refused` | The most recent tool round was refused. |
| `goal_paused`, `goal_completed`, `goal_budget_exhausted`, `goal_stale` | A goal hook ended the run. |
| `autonomous_stop` | The autonomous hook ended the run. |
| `incomplete_response` | The model stopped for length. |

### The tool round

Today (`omega_prime/agent/turn_tool_round.py:38-61`): the assistant call row is appended first, then each call runs in the model's order, one at a time, and one tool row is appended per call.

- Arguments that are missing or empty become `{}`. Arguments that are not a JSON object produce an error row and the tool does not run.
- An unknown tool, a policy refusal, a missing approval, a plan-mode refusal and a tool failure each produce an error row. Nothing unwinds the turn.
- Steer text that arrived during the round is appended afterwards as its own user row, never merged into a tool row.

The port keeps all of this and adds one thing from Hermes Agent: the assistant call row is written to the journal before the first tool runs, so a crash mid-round can be resumed. Today a crash there loses the row.

## Tools

### Registry and dispatch

A tool is a name, a description, a JSON schema for its parameters, a handler, and a flag that says it needs approval (`omega_prime/tools/registry.py:58`). `dispatch` (`omega_prime/tools/registry.py:96-143`) does, in order: look up the name, ask the policy, check the approval, decode the arguments, call the handler, and shape the result. It always returns a JSON string, and a failure is any object with an `error` member.

The port keeps that order and that result rule, and changes three things:

- **Arguments are checked against the schema** before the handler runs. Today a wrong argument surfaces as a Python `TypeError`.
- **Every result has a size cap.** Today only background jobs cap output, at 1 MiB per stream. The port caps what reaches the model and spills the rest to a file the model can read in parts, as Evot does.
- **A failed command keeps its output.** Today the in-process path raises on any `error` member, so the model loses the `stdout` and `stderr` of a command that timed out.

### Policy and approvals

The seat policy stays as it is: an allowlist of tool names, read-only path globs that block the writers, and an allowlist of hosts (`omega_prime/policy/policy.py`). Approvals stay per tool, granted by someone other than the bot. The port drops the special case for `lead_doctor`.

### The roster

The first port carries the tools a headless coding bot needs. State tools run in the core. Anything that touches a file or runs a command runs in the guest.

| Tool | Runs | Notes |
|---|---|---|
| `read_file` | Guest | Gains `offset` and `limit`. Today it returns the whole file. |
| `write_file` | Guest | |
| `edit_file`, `patch_file` | Core, over guest read and write | Unified diff, then a unique re-anchor pass, then a whitespace-tolerant pass. The matching is pure text, so it is a good first proof. |
| `search_text` | Guest | Gains regular expressions, a result cap and matching lines. Today it returns file paths only. |
| `list_files` | Guest | New. Today there is no directory or glob tool. |
| `run_terminal` | Guest | An argument list, never a shell string, with a working directory and a timeout. The whole process group is stopped on timeout. Today only the direct child is. |
| `exec_job_start`, `exec_job_poll`, `exec_job_wait`, `exec_job_kill` | Guest | Background commands, approval required. Output streams while the job runs. Today it arrives after exit. |
| `todo_write`, `todo_read` | Core | |
| `memory`, `skill_view`, `skill_manage` | Core | See Skills and Memory. |
| `delegate_task` | Core | See Delegation. |
| `clarify` | Core | Asks the client a question. |

`execute_code` is dropped: in the guest, `run_terminal` covers it.

### The guest executor protocol

This is new. The core opens one TCP connection to the executor, which the service exposes on loopback only. Frames are JSON objects, one per line, at most 64 KiB each.

The first frame from the core carries a token that the service generated for this boot. Then each request has an `id` and an `op`:

| `op` | Fields | Reply |
|---|---|---|
| `exec` | `argv`, `cwd`, `timeout_s`, `env` | Zero or more `{"id", "stream": "stdout" or "stderr", "data"}` frames, then `{"id", "exit", "timed_out", "truncated"}` |
| `kill` | `target` (an `id`) | `{"id", "ok"}` |
| `read` | `path`, `offset`, `limit` | `{"id", "data", "eof"}` or an error |
| `write` | `path`, `data`, `create_dirs` | `{"id", "bytes"}` |
| `stat` | `path` | `{"id", "kind", "size"}` |
| `list` | `path`, `glob`, `limit` | `{"id", "entries", "truncated"}` |
| `search` | `path`, `pattern`, `regex`, `limit` | `{"id", "matches", "truncated"}` |

Rules:

- Every request gets exactly one final frame, on every path, including a lost process and a timeout.
- Paths are relative to the work tree, and the executor refuses one that leaves it, also through a symlink.
- Output that is not UTF-8 is sent with replacement characters and a `binary` flag.
- The executor keeps at most 1 MiB per stream per command and says when it cut.
- The core forwards each `stdout` and `stderr` frame as an event as it arrives. That is what lets the Space show a command's output while it runs.

The executor is a small program inside the guest. It needs to start processes, so it is not written in Rattle.

## Models

### The interface

Today a model is one call, `complete(messages, tools)`, that returns an assistant row (`omega_prime/agent/model.py:12`). Providers map the rows to a wire format and back (`omega_prime/providers/base.py:44-78`). The port keeps that seam: the loop sees one function, and each provider is a pair of pure functions, one that builds a request and one that reads a reply.

| Provider | Request | Notes |
|---|---|---|
| Anthropic Messages | `POST /v1/messages`, `anthropic-version: 2023-06-01`, `max_tokens` 8192 | System rows joined into `system`. Each tool row becomes a user message with one `tool_result` block. |
| OpenAI-compatible chat | `POST /chat/completions` | Tool calls carry `arguments` as a JSON string, so they are parsed twice. This path also serves Grok and local models. |

The port streams every reply, because that is what feeds text to the Space as it is written. Each `data:` line of a stream is a complete JSON object, and argument fragments are joined and parsed once at the end, so no incremental JSON parser is needed.

### The gateway contract

This is new. The core sends ordinary HTTP/1.1 to the gateway on loopback, with the provider in the path, for example `/anthropic/v1/messages`. The gateway:

- adds the key and the TLS connection, and forwards only to the hosts on its allowlist;
- always answers with `Connection: close`, with a `Content-Length` for a plain reply and an unchunked event stream for a streamed one, so the core needs no chunked decoder;
- passes status codes and `Retry-After` through unchanged.

The core holds no key, so a fault in the core cannot leak one.

### Retries

Today the HTTP layer tries three times with a 0.1 second step, for connection errors, 408, 429 and 5xx, and honors `Retry-After` up to 60 seconds (`omega_prime/providers/http.py:74-98`). There is no fallback between models.

The port replaces this with the ladder that Hermes Agent and Evot both use: classify the error, then retry with backoff and jitter, or compact and retry when the context is too long, or move to the next model in a configured chain, or stop with a reason. A stream is retried only before its first line.

### Faults to fix, not port

- The Anthropic adapter forwards OpenAI-shaped tool schemas unchanged, which is the wrong shape (`omega_prime/providers/anthropic.py:238`).
- Anthropic streaming drops the stop reason and ignores `error` events, so a reply cut for length looks finished.
- Malformed tool arguments become `{}` on the Anthropic path. The port refuses them on every path, as the loop already does for strings.
- The Responses path drops tool lists. The port does not carry that path.

### JSON

The parser must read every JSON value: nested objects and arrays, strings with `\uXXXX` escapes and surrogate pairs, integers, floats with exponents, `true`, `false` and `null`. The writer emits objects, arrays, strings, integers and booleans. The parser returns an error for every malformed input and never panics. That property is the first one to prove.

## Context management

The loop does not compact today. Its own header says that compression "is the only sanctioned rewrite, and this loop does not call it" (`omega_prime/agent/conversation_loop.py:1-8`). Four separate designs exist in `omega_prime/agent/` and only tests import them.

The port wires in one chain, tried in this order when the last request used 75% of the model's window:

1. **Reclaim.** Replace the bodies of old tool rows, and of rows already marked `useless`, with a short marker. No model call. This is Evot's first step and oh-my-pi's "shake".
2. **Summarize.** Ask an auxiliary model for a summary of the middle of the transcript, keeping the system row, the first rows and the last rows. This is Hermes Agent's step.
3. **Fall back.** If the summary call fails, build the summary deterministically, one clipped line per row, as `omega_prime/agent/compression.py` does today.

Two rules hold for every step, and no current design guarantees the first:

- An assistant call row and its tool rows are never separated. The cut moves outward until it falls between rounds.
- The system row is never touched, so the prompt prefix stays byte-stable and cacheable.

The full transcript stays in the journal, and a search tool over it lets the model recover a detail that compaction removed.

## Skills

The format stays as it is today (`omega_prime/skills_runtime/`): a folder per skill with a `SKILL.md`, flat `key: value` front matter with `name` and `description`, and a body in one `<skill>` envelope. Names match `^[a-z0-9][a-z0-9._-]*$`, up to 64 characters. The 37 shipped skills carry over unchanged.

- `skill_view` loads a skill's body on demand, from the writable root first.
- `skill_manage` creates, edits and patches skills, with a temporary file and a rename under a lock.
- The index of enabled skills goes into the system row once, at the start of a conversation.

From Hermes Agent the port adds the review step: after a turn, a child run looks at what worked and proposes a new skill or a patch to one. Today a skill is saved only when the user's text contains a fixed phrase. The proposal is written to a pending folder and takes effect when approved, which keeps the approval rule that the skills manager already has.

The port uses one front matter parser. Today two parsers disagree on quotes and inline lists.

## Memory

The local backend stays: `MEMORY.md` with 2200 characters and `USER.md` with 1375, entries separated by a `§` line, duplicates ignored and an entry over the limit refused (`omega_prime/memory/store.py:13-18`). The `memory` tool adds, replaces and removes entries.

Two changes:

- Memory is read into the system row at the start of a conversation and frozen there, as Hermes Agent does. Today the function that would do this has no caller.
- Writes go through a temporary file and a rename. Today they are neither atomic nor locked.

The Substrate and Hindsight backends are HTTP services. They stay in Python and reach the core through the gateway when they are wanted.

## Delegation

`delegate_task` starts a child with the goal text only, no history, the same tools and the bare system prefix (`omega_prime/agent/delegate.py:141-166`). Depth is limited to 2 and the child cannot delegate at the limit.

The port keeps those limits and makes children real threads: up to 4 at once, each with its own rows and budget and a shared executor connection. Today a background child runs only when the parent joins it. A child reports through the same event stream, tagged with its parent's run.

## Goals and autonomous runs

Both act at the point where a turn would end with text. A goal that is active, unfinished, within budget and not stale appends a continuation row and the loop goes on. An autonomous run counts turns, tokens and minutes against its limits and does the same. The port carries both as hooks at that boundary, with the precedence the Python has: limit, then goal stop, then a terminal reason, then autonomous stop, then continuation.

From Evot and oh-my-pi the port adds three guards at the same boundary:

- **Repeated rounds.** The same tool calls with the same arguments three times in a row end the turn with a reason.
- **Unfinished list.** A text reply while the todo list has open items gets one reminder row before the turn ends.
- **Steer queue.** Messages that arrive mid-turn are queued and delivered between rounds, in order.

## Events

Today a turn emits four events into a list in memory: `turn_start`, `message`, `turn_end` and `prime_degraded` (`omega_prime/agent/harness.py:36-52`). There are no text deltas and no tool events, and the terminal tool blocks until its command exits. Streaming a tool's output to the Space is therefore new work, not a port.

The port writes each event as one line to an append-only file, in the CloudEvents 1.0 envelope that `omega_prime/sandbox_control/events.py` already writes. The relay ships the file.

| Type | When | Data |
|---|---|---|
| `omega.turn.started` | A turn begins | `run_id`, `parent_run_id` |
| `omega.message.delta` | The model streams text | `run_id`, `seq`, `text` |
| `omega.message` | A row is appended | `run_id`, `seq`, `role`, redacted `content` |
| `omega.tool.started` | A tool call begins | `run_id`, `call_id`, `name`, redacted `arguments` |
| `omega.tool.output` | The executor sends a frame | `run_id`, `call_id`, `seq`, `stream`, `data` |
| `omega.tool.ended` | A tool call ends | `run_id`, `call_id`, `exit`, `is_error`, `truncated` |
| `omega.turn.ended` | A turn ends | `run_id`, `reason`, `usage` |

Every event has a sequence number within its run, so a reader can detect a gap and resume. Strings are redacted with the rules the harness uses today.

## Journal

Today the journal is SQLite, written after each completed round, and a failure to write is swallowed (`omega_prime/durable/journal.py:26-70`). Rattle has no SQLite.

The port's journal is one append-only file of JSON lines per run. A row is written and flushed before the act it describes: the user row before the first model call, the assistant call row before the first tool runs, each tool row as it completes. On start, a run whose last row is an assistant call row with missing tool rows is resumed by answering those calls with an error row that says the run was interrupted.

## What comes from where

| Feature | Source | Phase |
|---|---|---|
| Sequential tool round with one row per call | Omega Prime, from Hermes Agent | 3 |
| Write-ahead journal and resume | Hermes Agent | 3 |
| Error ladder with model fallback | Hermes Agent, Evot | 4 |
| Guest execution with streamed output | New | 5 |
| Reclaim, summarize, fall back compaction | Evot, oh-my-pi, Hermes Agent, Omega Prime | 6 |
| Repeated-round and unfinished-list guards | Evot | 6 |
| Steer and follow-up queues | oh-my-pi | 6 |
| Edits anchored by line number and content hash | oh-my-pi | 6 |
| Skills the agent writes, with review after a turn | Hermes Agent | 6 |
| Frozen memory snapshot in a stable prompt | Hermes Agent | 6 |
| Output spill to disk | Evot | 6 |

Evot's repository names two licenses and has no license file, so its ideas are carried over and its code is not read into the port. Hermes Agent and oh-my-pi are MIT. Omega Prime is AGPL-3.0, and so is the port.

## What to prove

Rattle proves memory safety for code in its Rust dialect with no contracts. The port starts there and then states these as contracts, in this order:

1. **The JSON parser is total.** It returns a value or an error for every input and never panics.
2. **Pairing.** After a tool round, the rows that follow an assistant call row with n calls are exactly n tool rows, in the same order, with the same ids.
3. **A turn never ends on a tool row.**
4. **Budgets hold.** The number of model calls never passes `max_iterations`, and consuming budget never passes its total.
5. **The transcript only grows**, except through compaction, and the system row never changes.
6. **Compaction keeps rounds whole** and keeps the last rows.
7. **Results are capped.** No tool row is longer than the cap.
8. **Diff application is exact.** Applying a patch gives the text the patch describes or changes nothing.
9. **One reason per turn**, from the closed list.

Rattle's library has few functional contracts for iterators and strings, so some of these will need lemmas written for them. Which ones is unknown until the compiler runs.

## Crates

Each is a `rattle_library` unless noted. A crate cannot be named `core`, `os`, `access`, `heap`, `global`, `alloc` or `std`.

| Crate | Holds |
|---|---|
| `op_json` | The JSON value type, parser and writer |
| `op_http` | An HTTP/1.1 client over TCP, and the event-stream reader |
| `op_rows` | Rows, tool calls, exit reasons |
| `op_journal` | The write-ahead file and resume |
| `op_events` | The envelope and the event file |
| `op_provider` | The model interface, the Anthropic and OpenAI-compatible mappings, the error ladder |
| `op_exec` | The executor client and its frames |
| `op_tools` | The registry, schema checks, policy, approvals, result caps, the roster |
| `op_diff` | Unified diff and anchored edits |
| `op_context` | Token estimates and the compaction chain |
| `op_skills`, `op_memory` | Skills and memory on disk |
| `op_loop` | The turn, the hooks, the guards, delegation |
| `omega_prime_core` | The binary: configuration, the client connection, wiring |

## Tests

The Python has two scripted stand-ins that make the loop deterministic: `ScriptedModel`, which returns a list of rows in order (`omega_prime/agent/model.py:17-44`), and `FakeTransport`, which returns a list of HTTP replies (`omega_prime/providers/fake.py`). The port has the same two.

- **Parity.** A set of scripts is run through the Python loop and through the port, and the two transcripts and exit reasons must be equal. Each quirk fixed on purpose is listed below, so a difference is either on that list or a bug.
- **Wire fixtures.** Recorded requests and replies for each provider, streamed and not, including cut streams and malformed arguments.
- **Executor.** The protocol is tested against a stand-in executor on an ordinary Linux host before any guest exists.
- **Crash.** The core is stopped at each point of a round and must resume to a valid transcript.

## Quirks in the Python

| Today | Port |
|---|---|
| The tool-round verdict is always `continue`, so the `break` branch is dead (`omega_prime/agent/turn_tool_round.py:61`) | Drop the branch |
| A zero-argument tool that raises `TypeError` is called twice | Call once |
| An interrupt while paused still runs the tool | Check the interrupt after the pause |
| Steer is dropped when the calls list holds no usable entry | Keep it queued |
| A history with no system row journals the wrong first row | Journal from the row count after the system row is installed |
| Model-call exceptions leave the run `open` and never set `failed` | End with a reason and close the run |
| Approvals are keyed by tool name only | Keep, and record the arguments that were approved |
| `loop_mechanics.py`, `tool_execution.py`, `omp_tools.py`, `memory_skill.py`, `model_policy.py` are imported only by tests | Not ported as such. Their ideas appear above where they are wanted. |

## Open questions

1. What the Muse machine is: its processor, its system, whether it offers hardware virtualization, and whether a service there may run QEMU.
2. How the Space takes events: a file, a socket or an HTTP endpoint, and what it does with a gap.
3. Which providers come first. This page assumes Anthropic and one OpenAI-compatible endpoint.
4. Whether the gateway can be the Muse token pool, and what it needs from a caller.
5. Where the port lives: a folder in this repository or a repository of its own.
6. Whether Asterinas holds up under a day of real tool calls, given its cached-data problem. The executor protocol lets an ordinary Linux guest stand in while that is tested.
