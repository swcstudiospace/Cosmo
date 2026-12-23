"""Code execution lifecycle (Wave 5 row H-5, hermes-agent port).

Hermes' code-execution tool runs a persistent kernel per task: code
ships to the kernel over an RPC seam, tool calls inside the sandbox
call back out through the same seam, output is sanitized, truncated
with the full text spilled, and a timeout leaves a notice on the
partial output instead of a silent cut.

**Sandboxing posture — the estate's, not Hermes' defaults.** Hermes
executes in its own sandbox environments with its own defaults. This
port inherits none of them:

* execution happens **only** through an injected ``runner`` — the
  estate's gated execution seam (the same posture as the host-tools
  bridge: a bounded verb surface, approvals upstream). This module
  contains no subprocess, shell, or socket code at all;
* no network, no ambient credentials, no host filesystem: whatever
  the runner cannot do, the code cannot do;
* every execution is bounded by an explicit timeout, and the result
  always says so when the timeout fired.

What is ported is the lifecycle and shaping mechanics: session
states, the RPC call shape, output cleaning (sanitize → spill full
text → truncate with notice), the interrupted/timeout result forms,
and the result envelope (``status``, ``stdout``, ``stderr``,
``tool_calls_made``, ``duration``).
"""

from __future__ import annotations

import time
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

#: Stdout kept inline in a result; the full text is spilled instead.
STDOUT_INLINE_CAP = 8_000

STATUS_COMPLETED = "completed"
STATUS_ERROR = "error"
STATUS_TIMEOUT = "timeout"
STATUS_INTERRUPTED = "interrupted"


def sanitize_output_text(text: str) -> str:
    """Strip ANSI escape sequences and NUL bytes from captured output
    (Hermes ``_sanitize_output_text`` mechanics)."""
    out: list[str] = []
    index = 0
    while index < len(text):
        char = text[index]
        if char == "\x1b" and index + 1 < len(text) and text[index + 1] == "[":
            end = index + 2
            while end < len(text) and not ("@" <= text[end] <= "~"):
                end += 1
            index = end + 1
            continue
        if char != "\x00":
            out.append(char)
        index += 1
    return "".join(out)


def clean_output(
    stdout_text: str, *, spill: Callable[[str], str | None] | None = None
) -> tuple[str, dict[str, Any]]:
    """Sanitize, then cap inline stdout. When the text overflows the
    cap and a ``spill`` callback is supplied, the full text is spilled
    and the result names the spill reference; the inline text keeps
    head and tail with the truncation counted."""
    cleaned = sanitize_output_text(stdout_text)
    info: dict[str, Any] = {"truncated": False}
    if len(cleaned.encode()) <= STDOUT_INLINE_CAP:
        return cleaned, info
    info["truncated"] = True
    if spill is not None:
        reference = spill(cleaned)
        if reference is not None:
            info["spill_ref"] = reference
    half = STDOUT_INLINE_CAP // 2
    head = cleaned.encode()[:half].decode("utf-8", "ignore")
    tail = cleaned.encode()[-half:].decode("utf-8", "ignore")
    omitted = len(cleaned.encode()) - len(head.encode()) - len(tail.encode())
    return f"{head}\n\n... [{omitted} bytes truncated] ...\n\n{tail}", info


def with_timeout_notice(stdout_text: str, timeout_seconds: float) -> str:
    notice = f"\n\n[execution timed out after {timeout_seconds:g}s]"
    return stdout_text + notice if stdout_text else notice.lstrip("\n")


def error_result(
    error: str, *, tool_calls_made: int = 0, duration: float = 0.0
) -> dict[str, Any]:
    """The uniform failure envelope."""
    return {
        "status": STATUS_ERROR,
        "stdout": "",
        "stderr": error,
        "tool_calls_made": tool_calls_made,
        "duration": duration,
        "error": error,
    }


@dataclass
class RpcBridge:
    """The tool-call RPC shape between sandbox code and the host.

    A call out of the sandbox is a numbered request dict; the host
    answers through its own gated tool surface (approvals upstream of
    this module — a call the host refuses comes back as an error
    response, never an exception in the sandbox's face).
    """

    transport: Callable[[dict[str, Any]], dict[str, Any]]
    _next_id: int = 1
    calls_made: int = 0

    def call(self, tool_name: str, args: dict[str, Any]) -> Any:
        request = {"id": self._next_id, "tool": tool_name, "args": args}
        self._next_id += 1
        self.calls_made += 1
        response = self.transport(request)
        if response.get("error"):
            raise RuntimeError(str(response["error"]))
        return response.get("result")


@dataclass
class CodeExecutionSession:
    """One task's execution session over the injected runner.

    ``runner(code, timeout_seconds)`` is the estate seam: it returns
    ``(stdout, stderr)`` and raises ``TimeoutError`` on timeout. The
    session owns lifecycle state and result shaping only.
    """

    runner: Callable[[str, float], tuple[str, str]]
    spill: Callable[[str], str | None] | None = None
    clock: Callable[[], float] = field(default=time.monotonic)
    state: str = "created"
    executions: int = 0

    def execute(self, code: str, timeout_seconds: float = 30.0) -> dict[str, Any]:
        started = self.clock()
        self.state = "running"
        self.executions += 1
        try:
            stdout, stderr = self.runner(code, timeout_seconds)
        except TimeoutError:
            self.state = STATUS_TIMEOUT
            duration = self.clock() - started
            return {
                "status": STATUS_TIMEOUT,
                "stdout": with_timeout_notice("", timeout_seconds),
                "stderr": "",
                "tool_calls_made": 0,
                "duration": duration,
            }
        except Exception as exc:  # the seam refused or died: an envelope, not a raise
            self.state = STATUS_ERROR
            return error_result(
                str(exc) or type(exc).__name__, duration=self.clock() - started
            )
        duration = self.clock() - started
        cleaned, info = clean_output(stdout, spill=self.spill)
        self.state = STATUS_COMPLETED
        result: dict[str, Any] = {
            "status": STATUS_COMPLETED,
            "stdout": cleaned,
            "stderr": sanitize_output_text(stderr),
            "tool_calls_made": 0,
            "duration": duration,
        }
        result.update(info)
        return result

    def interrupt(self) -> None:
        """Mark the session interrupted: partial output produced so
        far is the caller's to shape with ``format_interrupted``."""
        self.state = STATUS_INTERRUPTED

    @staticmethod
    def format_interrupted(stdout_text: str) -> str:
        return sanitize_output_text(stdout_text) + "\n\n[execution interrupted]"
