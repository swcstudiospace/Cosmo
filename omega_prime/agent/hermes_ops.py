"""Hermes ops ports: process registry, approval gate, memory/session facades.

MIT ports from Hermes Agent, (c) 2025 Nous Research, ported under the MIT
licence:

- ``ProcessRegistry`` (matrix C19) -- from Hermes' process manager /
  process registry surfaces (``tools/process_registry_handoff.py`` and the
  terminal background-process bookkeeping): a record of spawned processes
  with lifecycle states, exit codes and an output tail. It tracks records;
  spawning and signalling stay with the caller's executor.
- ``ApprovalGate`` (matrix C38) -- from the ``approval/`` package's gate
  semantics: a request is created pending, decided exactly once
  (approve / deny), and expires on a TTL; expired or already-decided
  requests refuse further decisions. Decisions are reported to an injected
  sink (OP's own ``tools/approvals.py`` ApprovalLog can be adapted onto
  it); the gate itself keeps the authoritative in-memory state.
- ``MemoryTool`` / ``SessionSearchTool`` (matrix C20 / C21) -- the tool
  contracts of Hermes' ``tools/memory_tool.py`` and
  ``tools/session_search_tool.py`` as facades over injected backends: the
  working-memory layer (Wave 6.2) and a session index respectively. The
  facades validate and shape calls; they own no storage.
"""

from __future__ import annotations

import copy
import hashlib
import secrets
import threading
import time
from collections.abc import Callable, Collection
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any


class ProcessState(StrEnum):
    RUNNING = "running"
    EXITED = "exited"
    KILLED = "killed"
    FAILED = "failed"


@dataclass
class ProcessRecord:
    """One tracked process: identity, lifecycle, output tail."""

    process_id: str
    label: str
    command: str
    state: ProcessState = ProcessState.RUNNING
    exit_code: int | None = None
    started_at: float = 0.0
    ended_at: float | None = None
    output_tail: list[str] = field(default_factory=list)


class ProcessRegistry:
    """Records of spawned processes, with a bounded output tail per record."""

    def __init__(self, *, tail_lines: int = 50, clock: Callable[[], float] = time.time):
        self._tail_lines = tail_lines
        self._clock = clock
        self._records: dict[str, ProcessRecord] = {}
        self._counter = 0
        self._lock = threading.RLock()

    def register(self, label: str, command: str) -> ProcessRecord:
        with self._lock:
            self._counter += 1
            record = ProcessRecord(
                process_id=f"proc-{self._counter}",
                label=label,
                command=command,
                started_at=self._clock(),
            )
            self._records[record.process_id] = record
            return copy.deepcopy(record)

    def get(self, process_id: str) -> ProcessRecord | None:
        with self._lock:
            record = self._records.get(process_id)
            return copy.deepcopy(record) if record is not None else None

    def list(self, *, state: ProcessState | None = None) -> list[ProcessRecord]:
        with self._lock:
            records = list(self._records.values())
            if state is not None:
                records = [r for r in records if r.state == state]
            return [copy.deepcopy(r) for r in records]

    def append_output(self, process_id: str, line: str) -> bool:
        with self._lock:
            record = self._records.get(process_id)
            if record is None:
                return False
            if record.state != ProcessState.RUNNING:
                return False
            record.output_tail.append(line)
            overflow = len(record.output_tail) - self._tail_lines
            if overflow > 0:
                del record.output_tail[:overflow]
            return True

    def finish(
        self, process_id: str, *, exit_code: int, killed: bool = False
    ) -> ProcessRecord | None:
        """Close a record exactly once; a second finish is a no-op."""
        with self._lock:
            record = self._records.get(process_id)
            if record is None or record.state != ProcessState.RUNNING:
                return copy.deepcopy(record) if record is not None else None
            record.exit_code = exit_code
            record.ended_at = self._clock()
            if killed:
                record.state = ProcessState.KILLED
            elif exit_code == 0:
                record.state = ProcessState.EXITED
            else:
                record.state = ProcessState.FAILED
            return copy.deepcopy(record)


class ApprovalState(StrEnum):
    PENDING = "pending"
    APPROVED = "approved"
    DENIED = "denied"
    EXPIRED = "expired"
    CONSUMED = "consumed"


@dataclass
class ApprovalRequest:
    request_id: str
    subject: str
    detail: str
    state: ApprovalState = ApprovalState.PENDING
    created_at: float = 0.0
    decided_at: float | None = None
    decided_by: str = ""
    note: str = ""
    binding: str = ""


class ApprovalGate:
    """Pending -> decided-exactly-once approval lifecycle with TTL expiry."""

    _SELF_NAMES = frozenset(
        {
            "",
            "self",
            "agent",
            "assistant",
            "model",
            "bot",
            "bot-00-omega-prime",
            "omega-prime",
        }
    )

    def __init__(
        self,
        *,
        ttl_seconds: float = 900.0,
        clock: Callable[[], float] = time.time,
        sink: Callable[[ApprovalRequest], None] | None = None,
        approvers: Collection[str] | Any = None,
        decider_token: str | None = None,
        approver_tokens: dict[str, str] | None = None,
        **kwargs: Any,
    ):
        for alias in (
            "authorized_deciders",
            "allowed_deciders",
            "deciders",
            "authorized_approvers",
        ):
            if approvers is None and kwargs.get(alias) is not None:
                approvers = kwargs.pop(alias)
        if approver_tokens is None:
            approver_tokens = kwargs.pop("approver_secrets", None)
        if decider_token is None:
            decider_token = kwargs.pop("token", None) or kwargs.pop("auth_token", None)
        if kwargs:
            raise TypeError(f"unknown ApprovalGate arguments: {sorted(kwargs)}")
        self._ttl = ttl_seconds
        self._clock = clock
        self._sink = sink
        # A mapping approvers={name: token} is per-approver token auth.
        if isinstance(approvers, dict):
            approver_tokens = {**approvers, **(approver_tokens or {})}
            approvers = set(approver_tokens)
        self._approvers = frozenset(approvers) if approvers is not None else None
        self._approver_tokens = dict(approver_tokens or {})
        if self._approver_tokens and self._approvers is None:
            self._approvers = frozenset(self._approver_tokens)
        self._decider_token = decider_token
        self._requests: dict[str, ApprovalRequest] = {}
        self._counter = 0
        self._lock = threading.RLock()

    def _expire_stale(self, request: ApprovalRequest) -> None:
        now = self._clock()
        if (
            request.state == ApprovalState.PENDING
            and now - request.created_at > self._ttl
        ):
            request.state = ApprovalState.EXPIRED
        elif request.state == ApprovalState.APPROVED:
            decided_at = request.decided_at or request.created_at
            if now - decided_at > self._ttl:
                request.state = ApprovalState.EXPIRED

    def create(
        self, subject: str, detail: str = "", *, binding: str = "", **_kw: Any
    ) -> ApprovalRequest:
        binding = binding or _kw.get("payload_digest", "") or ""
        detail_text = detail or ""

        def is_digest(v):
            return len(v) == 64 and all(c in "0123456789abcdef" for c in v.lower())

        # A binding must be tied to a describable payload the approver
        # can inspect: binding-only requests approve an opaque digest,
        # and a digest smuggled as the detail itself describes nothing.
        if binding and not detail_text:
            raise ValueError("approval binding requires a describable detail")
        if binding and detail_text.strip() == binding.strip():
            raise ValueError(
                "approval detail must describe the payload, not repeat its binding"
            )
        if not binding and is_digest(detail_text.strip()):
            raise ValueError(
                "approval detail must describe the payload, not be a bare digest"
            )
        if (
            binding
            and detail_text
            and (
                hashlib.sha256(detail_text.encode("utf-8")).hexdigest()
                != binding.lower()
            )
        ):
            raise ValueError("approval detail does not match binding")
        with self._lock:
            self._counter += 1
            request = ApprovalRequest(
                request_id=f"appr-{secrets.token_hex(12)}",
                subject=subject,
                detail=detail,
                binding=binding or _kw.get("payload_digest", "") or "",
                created_at=self._clock(),
            )
            self._requests[request.request_id] = request
            return copy.deepcopy(request)

    def get(self, request_id: str) -> ApprovalRequest | None:
        with self._lock:
            request = self._requests.get(request_id)
            if request is not None:
                self._expire_stale(request)
            return copy.deepcopy(request) if request is not None else None

    def list_pending(self) -> list[ApprovalRequest]:
        with self._lock:
            pending = []
            for request in list(self._requests.values()):
                self._expire_stale(request)
                if request.state == ApprovalState.PENDING:
                    pending.append(copy.deepcopy(request))
            return pending

    def find_approved(
        self, subject: str, *, binding: str = ""
    ) -> ApprovalRequest | None:
        """Return an approved request for ``subject`` (and ``binding``)."""
        with self._lock:
            for request in list(self._requests.values()):
                self._expire_stale(request)
                if (
                    request.state != ApprovalState.APPROVED
                    or request.subject != subject
                ):
                    continue
                # Only an explicit binding counts; a detail string is
                # a description, never a smuggled digest.
                if binding and (request.binding or "") != binding:
                    continue
                return copy.deepcopy(request)
            return None

    def decide(
        self,
        request_id: str,
        *,
        approve: bool,
        decided_by: str,
        note: str = "",
        token: str | None = None,
        **kwargs: Any,
    ) -> ApprovalRequest:
        """Decide a pending request; decided/expired requests refuse."""
        if token is None:
            token = kwargs.pop("decider_token", None) or kwargs.pop("auth_token", None)
        if kwargs:
            raise TypeError(f"unknown decide arguments: {sorted(kwargs)}")
        decider = decided_by.strip() if isinstance(decided_by, str) else ""
        if decider.casefold() in self._SELF_NAMES:
            raise PermissionError("decided_by must name an authorized human approver")
        # F-1: a name alone never authenticates. Some secret mechanism must
        # be configured AND presented: a per-approver token, or the shared
        # decider_token. Approvers configured without either refuse.
        authenticated = False
        if token:
            if self._approver_tokens:
                # Per-approver tokens only: a shared decider_token must not
                # authenticate any named approver when per-approver tokens
                # are configured (stolen shared token would impersonate all).
                expected = None
                for name, secret in self._approver_tokens.items():
                    if name.casefold() == decider.casefold():
                        expected = secret
                        break
                if expected and secrets.compare_digest(token, expected):
                    authenticated = True
            elif self._decider_token is not None and secrets.compare_digest(
                token, self._decider_token
            ):
                authenticated = True
        if (
            self._approver_tokens or self._decider_token is not None
        ) and not authenticated:
            raise PermissionError("decide requires a valid approver or decider token")
        if self._approvers is not None and decider.casefold() not in {
            a.casefold() for a in self._approvers
        }:
            raise PermissionError(f"{decider!r} is not an authorized approver")
        if not authenticated:
            raise PermissionError(
                "ApprovalGate has no decider token configured; refusing "
                "unauthenticated decision (approver names alone do not authenticate)"
            )
        with self._lock:
            request = self._requests.get(request_id)
            if request is None:
                raise KeyError(f"unknown approval request {request_id}")
            self._expire_stale(request)
            if request.state != ApprovalState.PENDING:
                raise ValueError(
                    f"approval request {request_id} is {request.state}, not pending"
                )
            decided_state = ApprovalState.APPROVED if approve else ApprovalState.DENIED
            request.state = decided_state
            request.decided_at = self._clock()
            request.decided_by = decider
            request.note = note
            snapshot = copy.deepcopy(request)
        # The sink runs outside _lock: it may be slow or call back on
        # other threads without deadlocking/expiry-blocking the gate.
        # On sink failure roll back only while still in the decided
        # state; a request already CONSUMED stays consumed (never
        # resurrected to PENDING, which would allow replay).
        if self._sink is not None:
            try:
                self._sink(copy.deepcopy(snapshot))
            except BaseException:
                with self._lock:
                    current = self._requests.get(request_id)
                    if current is not None and current.state == decided_state:
                        current.state = ApprovalState.PENDING
                        current.decided_at = None
                        current.decided_by = ""
                        current.note = ""
                raise
        return snapshot

    def consume(self, request_id: str, *, binding: str = "") -> ApprovalRequest | None:
        """Atomically spend an APPROVED request exactly once, if bound.

        Returns the request only when it is approved, unexpired, subject
        binding holds, and (when the request carries a binding or detail
        digest) the presented binding matches. A mismatch raises
        PermissionError without consuming, so a wrong-payload attempt does
        not burn a legitimate approval; a match consumes it so it can
        never be replayed.
        """
        with self._lock:
            request = self._requests.get(request_id)
            if request is None:
                return None
            self._expire_stale(request)
            if request.state != ApprovalState.APPROVED:
                return None
            bound = request.binding or ""
            stored = bound
            if binding:
                if not stored or stored != binding:
                    raise PermissionError(
                        "approval binding does not match this payload"
                    )
            elif stored:
                raise PermissionError("approval requires a payload binding")
            request.state = ApprovalState.CONSUMED
            return copy.deepcopy(request)

    def consume_approved(
        self, subject: str, *, binding: str = "", request_id: str | None = None
    ) -> ApprovalRequest | None:
        """Spend one approved request for ``subject`` (and ``binding``)."""
        with self._lock:
            if request_id:
                req = self._requests.get(request_id)
                if req is None:
                    raise PermissionError(f"unknown approval request {request_id}")
                if req.subject != subject:
                    raise PermissionError(
                        f"approval request {request_id} is bound to "
                        f"{req.subject!r}, not {subject!r}"
                    )
                return self.consume(request_id, binding=binding)
            binding_error: PermissionError | None = None
            for candidate in list(self._requests.values()):
                self._expire_stale(candidate)
                if (
                    candidate.state == ApprovalState.APPROVED
                    and candidate.subject == subject
                ):
                    try:
                        consumed = self.consume(candidate.request_id, binding=binding)
                    except PermissionError as exc:
                        binding_error = exc
                        continue
                    if consumed is not None:
                        return consumed
            if binding_error is not None:
                raise binding_error
            return None


class MemoryTool:
    """Hermes memory-tool contract over an injected working-memory backend.

    The backend is any object with ``retain`` / ``recall`` / ``forget``
    callables (the Wave 6.2 working-memory layer satisfies it). Unknown
    actions and backend failures come back as error results, never raises.
    """

    def __init__(self, backend: Any):
        self._backend = backend

    def call(self, action: str, **kwargs: Any) -> dict:
        handler = {
            "retain": getattr(self._backend, "retain", None),
            "recall": getattr(self._backend, "recall", None),
            "forget": getattr(self._backend, "forget", None),
        }.get(action)
        if handler is None:
            return {"ok": False, "error": f"unknown memory action {action!r}"}
        try:
            return {"ok": True, "result": handler(**kwargs)}
        except Exception as exc:  # Tool boundary: errors are values, never raises.
            return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}


class SessionSearchTool:
    """Hermes session-search contract over an injected session index.

    The backend is a callable ``search(query, limit) -> list`` (a session
    index such as the Wave 5 session-patterns surface satisfies it once
    the waves stack). The facade owns validation and result shaping only.
    """

    def __init__(self, search: Callable[..., list]):
        self._search = search

    def call(self, query: str, *, limit: int = 10) -> dict:
        if not isinstance(query, str) or not query.strip():
            return {"ok": False, "error": "query must be a non-empty string"}
        if limit < 1:
            return {"ok": False, "error": "limit must be at least 1"}
        try:
            hits = list(self._search(query.strip(), limit=limit))
        except Exception as exc:  # Tool boundary: errors are values, never raises.
            return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}
        return {"ok": True, "hits": hits}


__all__ = [
    "ApprovalGate",
    "ApprovalRequest",
    "ApprovalState",
    "MemoryTool",
    "ProcessRecord",
    "ProcessRegistry",
    "ProcessState",
    "SessionSearchTool",
]
