"""Tool approval machinery — Hermes port (port matrix H-2).

Ports the mechanics of hermes-agent's `approval/` package
(`context.py`, `gate.py`, `notify_lease.py`, `yolo.py`,
`approval_wrappers.py`) into Omega Prime's policy layer (architecture
P4: approval/HITL policy stays Python, and interfaces to Rust
dispatch (R2) at the HostBridge seam — a dispatch round asks this
module, never the core, whether a call may run).

The gate's posture is Omega Prime's §7.4 posture, unchanged: a tool
call runs only when the gate allows it — by rule, by a preapproved
entry, or by a human decision on the pending prompt. Deny is the
default for anything unrecognized.

YOLO, STATED PLAINLY: Hermes' yolo is a per-session approval bypass
(`approval/yolo.py`: an in-memory per-key set in the gate, toggled by
surfaces, persisted per surface, carried across session rotations).
The mechanics are ported in full below (`YoloState`: toggle /
restore / transfer / with_session_yolo) — but *enabling* the bypass
in Omega Prime is governed by the owner's H-2 ruling (2026-12-23,
Option B: "Enable yolo under my control, per-surface in code"). A
gate enables yolo only when a named surface constructs it in code
with `yolo_owner_approved=True`; the one named production surface is
`core_wiring.attach_core(..., yolo_owner_approved=True)`. The
default gate is built without it, and every enable path raises
`YoloNotEnabledError`. No session input, session data, environment
variable, or config file can enable it — approvals still gate
everywhere the flag was not written in code.
"""

from __future__ import annotations

import contextlib
import contextvars
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any, ClassVar

# ---------------------------------------------------------------------------
# Context (Hermes approval/context.py)
# ---------------------------------------------------------------------------

_current_session_key: contextvars.ContextVar[str] = contextvars.ContextVar(
    "approval_session_key", default=""
)
_interactive: contextvars.ContextVar[bool] = contextvars.ContextVar(
    "approval_interactive", default=False
)


def set_current_session_key(session_key: str) -> contextvars.Token[str]:
    """Bind the session key approvals are checked under."""
    return _current_session_key.set(session_key)


def current_session_key() -> str:
    return _current_session_key.get()


def set_interactive_context(interactive: bool) -> contextvars.Token[bool]:
    return _interactive.set(interactive)


def is_interactive_context() -> bool:
    return _interactive.get()


# ---------------------------------------------------------------------------
# Decisions and prompts (Hermes approval/gate.py, bounded)
# ---------------------------------------------------------------------------

ALLOW = "allow"
DENY = "deny"
PROMPT = "prompt"


@dataclass
class ApprovalRequest:
    """One tool call asking the gate."""

    tool_name: str
    arguments: dict[str, Any] = field(default_factory=dict)
    session_key: str = ""
    reason: str = ""


@dataclass
class ApprovalDecision:
    decision: str  # ALLOW | DENY | PROMPT
    reason: str = ""
    decided_by: str = ""  # rule | preapproved | yolo | human | default


@dataclass
class PendingApproval:
    """A prompt waiting on a human; the lease/notify surface reads it."""

    request: ApprovalRequest
    created_at: float = field(default_factory=time.time)
    resolved: threading.Event = field(default_factory=threading.Event)
    outcome: ApprovalDecision | None = None
    cancelled: str | None = None
    owner: Any = None  # the NotifyLease that owns this prompt, if any

    def resolve(self, decision: ApprovalDecision) -> None:
        self.outcome = decision
        self.resolved.set()

    def cancel(self, reason: str) -> None:
        self.cancelled = reason
        self.outcome = ApprovalDecision(DENY, reason=reason, decided_by="cancelled")
        self.resolved.set()


class YoloNotEnabledError(RuntimeError):
    """Raised when code tries to enable the yolo bypass on a gate
    whose surface did not enable it in code under the owner's H-2
    ruling (2026-12-23, Option B: per-surface, in code only)."""


# ---------------------------------------------------------------------------
# Yolo state (Hermes approval/yolo.py — mechanics ported, enable gated)
# ---------------------------------------------------------------------------


class YoloState:
    """The toggle / restore / carry contract every surface calls.

    Mirrors Hermes' `approval/yolo.py` function-for-function. The one
    deliberate divergence: `approval.gate`'s bypass set is reachable
    only through a gate constructed with `yolo_owner_approved=True`;
    this class holds the set and its contract, and the gate checks
    the owner flag before consulting it.
    """

    def __init__(self) -> None:
        self._session_yolo: set[str] = set()
        self._launch_yolo_applied: set[str] = set()
        self._lock = threading.Lock()

    # -- the gate's bypass set -------------------------------------------
    def is_session_yolo_enabled(self, session_key: str) -> bool:
        return session_key in self._session_yolo

    def enable_session_yolo(self, session_key: str) -> None:
        self._session_yolo.add(session_key)

    def disable_session_yolo(self, session_key: str) -> None:
        self._session_yolo.discard(session_key)

    def clear_session(self, session_key: str) -> None:
        self._session_yolo.discard(session_key)
        self._launch_yolo_applied.discard(session_key)

    # -- the surface contract (Hermes yolo.py) ----------------------------
    def toggle_session_yolo(
        self,
        session_key: str,
        enabled: bool | None = None,
        *,
        persisted: bool = False,
        persist: Callable[[bool], Any] | None = None,
    ) -> bool:
        """Flip (`enabled=None`) or set the bypass; returns the new state.

        `persisted` is the stored flag: after a restart only it is set
        and the user still sees ON, so a toggle turns it OFF. The
        write runs BEFORE the live flip, so a turn restoring in
        between never revives a bypass being switched off.
        """
        if enabled is None:
            enabled = not (persisted or self.is_session_yolo_enabled(session_key))
        if persist is not None:
            # best-effort: the live flag is authoritative
            with contextlib.suppress(Exception):
                persist(enabled)
        (self.enable_session_yolo if enabled else self.disable_session_yolo)(
            session_key
        )
        return enabled

    def restore_session_yolo(self, session_key: str, persisted: bool) -> bool:
        """Re-arm a persisted bypass in a fresh process; True when this
        call turned it on."""
        if (
            not session_key
            or not persisted
            or self.is_session_yolo_enabled(session_key)
        ):
            return False
        self.enable_session_yolo(session_key)
        return True

    def apply_launch_yolo(self, session_key: str) -> None:
        """Seed a launch `--yolo` policy once per session boundary."""
        if not session_key:
            return
        with self._lock:
            if session_key in self._launch_yolo_applied:
                return
            self._launch_yolo_applied.add(session_key)
        self.enable_session_yolo(session_key)

    def restore_gateway_yolo(
        self, session_key: str, persisted: bool | None, *, launch: bool = False
    ) -> None:
        """Restore the authoritative routing value, including OFF."""
        if not session_key:
            return
        if persisted is None:
            if launch:
                self.apply_launch_yolo(session_key)
            return
        with self._lock:
            if session_key in self._launch_yolo_applied:
                return
            self._launch_yolo_applied.add(session_key)
            (self._session_yolo.add if persisted else self._session_yolo.discard)(
                session_key
            )

    def transfer_session_yolo(self, old_key: str, new_key: str) -> None:
        """Move the live bypass when the conversation continues under
        a new id (compression rotation, /branch)."""
        if (
            not old_key
            or not new_key
            or old_key == new_key
            or not self.is_session_yolo_enabled(old_key)
        ):
            return
        self.enable_session_yolo(new_key)
        self.disable_session_yolo(old_key)

    def with_session_yolo(
        self, model_config: dict | None, session_key: str
    ) -> dict | None:
        """`model_config` for a session row being created, carrying a
        live bypass as `yolo_mode`."""
        if not self.is_session_yolo_enabled(session_key):
            return model_config
        return {**(model_config or {}), "yolo_mode": True}


# ---------------------------------------------------------------------------
# Notify lease (Hermes approval/notify_lease.py)
# ---------------------------------------------------------------------------


class NotifyLease:
    """Dispatch-owned approval transport for background work.

    A background child takes a lease at dispatch; its prompts go
    through the callback the parent published, before and after the
    parent turn ends — ending the parent never withdraws or strands
    them. A surface that published none fails closed once no turn
    runs, instead of parking an approval nobody can see.
    """

    _leases: ClassVar[set[NotifyLease]] = set()

    def __init__(
        self,
        session_key: str,
        callback: Callable[[Any], Any] | None = None,
        *,
        fallback_notify: Callable[[Any], Any] | None = None,
    ) -> None:
        self.session_key = session_key
        self.callback = callback
        self._fallback_notify = fallback_notify
        self.active = True
        NotifyLease._leases.add(self)

    def _target(self):
        if not self.active:
            return None
        return self.callback or self._fallback_notify

    def deliverable(self) -> bool:
        """False only while the lease is live but nothing could show
        its prompt."""
        return not self.active or self._target() is not None

    def notify(self, data: Any) -> None:
        target = self._target()
        if target is None:
            raise RuntimeError(
                "Approval notification unavailable: background task ended "
                "or transport missing"
            )
        target(data)

    def release(self, gate: ApprovalGate) -> None:
        self.active = False
        self.callback = None
        NotifyLease._leases.discard(self)
        for entry in list(gate.pending(self.session_key)):
            if entry.owner is self:
                gate._remove_pending(entry)
                entry.cancel("background task ended")


# ---------------------------------------------------------------------------
# The gate (Hermes approval/gate.py, bounded core)
# ---------------------------------------------------------------------------


class ApprovalGate:
    """Decides tool calls: rule → preapproved → yolo → prompt → deny.

    `rules` maps a tool name (or `"*"`) to ALLOW or DENY.
    `preapproved` is a set of `(session_key, tool_name)` pairs a human
    already approved for the session. Anything else becomes a
    `PendingApproval` for a human surface; `check` never blocks — the
    caller decides whether to park on the pending prompt (the
    HostBridge seam) or deny on timeout.
    """

    def __init__(
        self,
        rules: dict[str, str] | None = None,
        *,
        yolo_owner_approved: bool = False,
        frozen_yolo: bool = False,
    ) -> None:
        self._rules = dict(rules or {})
        self._preapproved: set[tuple[str, str]] = set()
        self._pending: list[PendingApproval] = []
        self._lock = threading.Lock()
        self.yolo = YoloState()
        self._yolo_owner_approved = yolo_owner_approved
        # Hermes' frozen process `--yolo`: bypasses everything, set at
        # launch, never toggled at runtime. In Omega Prime this also
        # requires the owner flag — a launch flag alone does not open it.
        self._frozen_yolo = bool(frozen_yolo and yolo_owner_approved)

    # -- yolo enable paths: owner-gated ------------------------------------
    @property
    def yolo_owner_approved(self) -> bool:
        """Whether this gate's surface enabled yolo in code under the
        owner's H-2 ruling. Read-only: the flag is set only by the
        constructor argument a named surface passes literally."""
        return self._yolo_owner_approved

    def _require_yolo_owner(self) -> None:
        if not self._yolo_owner_approved:
            raise YoloNotEnabledError(
                "yolo bypass is not enabled for this surface: the "
                "H-2 owner ruling (2026-12-23) enables yolo only "
                "where a named surface constructs the gate in code "
                "with yolo_owner_approved=True; approvals still gate"
            )

    def enable_session_yolo(self, session_key: str) -> None:
        self._require_yolo_owner()
        self.yolo.enable_session_yolo(session_key)

    def toggle_session_yolo(self, *args: Any, **kwargs: Any) -> bool:
        self._require_yolo_owner()
        return self.yolo.toggle_session_yolo(*args, **kwargs)

    def restore_session_yolo(self, session_key: str, persisted: bool) -> bool:
        self._require_yolo_owner()
        return self.yolo.restore_session_yolo(session_key, persisted)

    def is_session_yolo_enabled(self, session_key: str) -> bool:
        return self._yolo_owner_approved and (
            self._frozen_yolo or self.yolo.is_session_yolo_enabled(session_key)
        )

    # -- preapproved ---------------------------------------------------------
    def preapprove(self, session_key: str, tool_name: str) -> None:
        self._preapproved.add((session_key, tool_name))

    def transfer_preapproved(self, old_key: str, new_key: str) -> None:
        """Carry preapproved modes across a session rotation, as
        Hermes' transfer does, so a rotation never quietly brings
        prompts back."""
        moved = {(s, t) for (s, t) in self._preapproved if s == old_key}
        self._preapproved -= moved
        self._preapproved |= {(new_key, t) for (_, t) in moved}

    # -- pending prompts -----------------------------------------------------
    def pending(self, session_key: str | None = None) -> list[PendingApproval]:
        with self._lock:
            return [
                p
                for p in self._pending
                if session_key is None or p.request.session_key == session_key
            ]

    def _remove_pending(self, entry: PendingApproval) -> None:
        with self._lock:
            if entry in self._pending:
                self._pending.remove(entry)

    # -- the decision ---------------------------------------------------------
    def check(
        self,
        request: ApprovalRequest,
        *,
        lease: NotifyLease | None = None,
    ) -> ApprovalDecision:
        """Decide without blocking. A PROMPT decision registers a
        `PendingApproval` (see `pending`) and, when a lease or notify
        callback is supplied, surfaces it."""
        session_key = request.session_key or current_session_key()
        rule = self._rules.get(request.tool_name, self._rules.get("*"))
        if rule is not None:
            return ApprovalDecision(rule, reason="rule", decided_by="rule")
        if (session_key, request.tool_name) in self._preapproved:
            return ApprovalDecision(
                ALLOW, reason="preapproved", decided_by="preapproved"
            )
        if self.is_session_yolo_enabled(session_key):
            return ApprovalDecision(ALLOW, reason="yolo", decided_by="yolo")
        entry = PendingApproval(request=request, owner=lease)
        with self._lock:
            self._pending.append(entry)
        if lease is not None:
            lease.notify(entry)
        return ApprovalDecision(PROMPT, reason="awaiting human", decided_by="default")

    def resolve(self, entry: PendingApproval, decision: ApprovalDecision) -> None:
        entry.resolve(decision)
        self._remove_pending(entry)


# ---------------------------------------------------------------------------
# Wrappers (Hermes approval/approval_wrappers.py)
# ---------------------------------------------------------------------------


def require_approval(
    gate: ApprovalGate, tool_name: str, *, session_key: str = ""
) -> Callable:
    """Decorator: run the wrapped tool function only when the gate
    allows the call; a prompt or deny raises `PermissionError` with
    the gate's reason (the synchronous wrapper shape — async hosts
    use `gate.check` + the pending surface directly)."""

    def decorator(fn: Callable) -> Callable:
        def wrapper(*args: Any, **kwargs: Any) -> Any:
            request = ApprovalRequest(
                tool_name=tool_name,
                arguments={"args": args, "kwargs": kwargs},
                session_key=session_key or current_session_key(),
            )
            decision = gate.check(request)
            if decision.decision != ALLOW:
                raise PermissionError(
                    f"approval {decision.decision} for tool {tool_name}: "
                    f"{decision.reason}"
                )
            return fn(*args, **kwargs)

        return wrapper

    return decorator
