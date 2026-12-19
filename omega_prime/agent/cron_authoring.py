"""Cron authoring layer: validated job specs over OP's durable scheduler.

MIT port from Hermes Agent (the ``cron`` package + ``tools`` cronjob
surface), (c) 2025 Nous Research, ported under the MIT licence. Matrix row
A11: Omega Prime's durable scheduler stays the system of record -- this
module is the *authoring* layer above it. A :class:`CronJobSpec` is the
validated, portable description of a job (name, schedule, payload,
delivery, enabled); a scheduler adapter (anything implementing
:class:`SchedulerPort`) persists specs wherever the deployment keeps
them. The in-memory port is the reference implementation and the test
double; wiring the durable scheduler onto the port is deployment work,
not a change to the scheduler.

Schedule validation is deliberately conservative: five-field cron
expressions with per-field range checks, or the named forms ``@hourly`` /
``@daily`` / ``@weekly``. Anything else is rejected at authoring time
rather than failing inside the scheduler later.
"""

from __future__ import annotations

import copy
import hashlib
import json
import threading
from collections.abc import Collection
from dataclasses import dataclass, field
from typing import Any, Protocol


def cron_approval_detail(spec: CronJobSpec, operation: str = "create", **kwargs) -> str:
    """Canonical detail an approver must see for this exact cron payload+operation."""
    operation = (
        operation or kwargs.pop("op", "") or kwargs.pop("action", "") or "create"
    )
    operation = {
        "enable": "set_enabled",
        "enabled": "set_enabled",
        "delete": "remove",
    }.get(operation, operation)
    return json.dumps(
        {
            "name": spec.name,
            "schedule": spec.schedule,
            "payload": spec.payload,
            "kind": spec.kind,
            "delivery": spec.delivery,
            "enabled": spec.enabled,
            "metadata": spec.metadata,
            "operation": operation,
        },
        sort_keys=True,
        default=str,
    )


def cron_approval_binding(
    spec: CronJobSpec, operation: str = "create", **kwargs
) -> str:
    """Digest an approval must be bound to for this exact cron payload+operation."""
    return hashlib.sha256(
        cron_approval_detail(spec, operation=operation, **kwargs).encode("utf-8")
    ).hexdigest()


_NAMED_SCHEDULES = {
    "@hourly": "0 * * * *",
    "@daily": "0 0 * * *",
    "@weekly": "0 0 * * 0",
}
_FIELD_RANGES = ((0, 59), (0, 23), (1, 31), (1, 12), (0, 7))


def _field_ok(token: str, low: int, high: int) -> bool:
    if token == "*":
        return True
    for part in token.split(","):
        base, sep, step = part.partition("/")
        if sep and (not step.isdigit() or int(step) < 1):
            return False
        if base == "*":
            continue
        if "-" in base:
            start, _, end = base.partition("-")
            if not (start.isdigit() and end.isdigit()):
                return False
            if not (low <= int(start) <= int(end) <= high):
                return False
        elif not base.isdigit() or not (low <= int(base) <= high):
            return False
    return True


def validate_schedule(schedule: str) -> str:
    """Return the normalized schedule, or raise ValueError."""
    if not isinstance(schedule, str) or not schedule.strip():
        raise ValueError("schedule must be a non-empty string")
    text = schedule.strip()
    if text in _NAMED_SCHEDULES:
        return _NAMED_SCHEDULES[text]
    fields = text.split()
    if len(fields) != 5:
        raise ValueError(
            f"schedule {schedule!r} is not a five-field cron expression or a named form"
        )
    for token, (low, high) in zip(fields, _FIELD_RANGES, strict=True):
        if not _field_ok(token, low, high):
            raise ValueError(f"cron field {token!r} is outside {low}-{high}")
    return " ".join(fields)


@dataclass
class CronJobSpec:
    """One authored cron job: what runs, when, and where results go."""

    name: str
    schedule: str
    payload: str
    kind: str = "prompt"
    delivery: str = ""
    enabled: bool = True
    metadata: dict = field(default_factory=dict)
    # Scheduler-issued id, stamped by the scheduler on add(); excluded
    # from equality so authored specs still compare by authored content.
    job_id: str = field(default="", compare=False)

    def __post_init__(self) -> None:
        if not self.name.strip():
            raise ValueError("cron job name must be non-empty")
        if self.kind not in ("prompt", "command"):
            raise ValueError(
                f"cron job kind must be 'prompt' or 'command', got {self.kind!r}"
            )
        if not self.payload.strip():
            raise ValueError("cron job payload must be non-empty")
        self.schedule = validate_schedule(self.schedule)


class SchedulerPort(Protocol):
    """Where authored specs are persisted (the durable scheduler adapts)."""

    def add(self, spec: CronJobSpec) -> str: ...

    def remove(self, job_id: str) -> bool: ...

    def list(self) -> list[CronJobSpec]: ...

    def set_enabled(self, job_id: str, enabled: bool) -> bool: ...

    def get(self, job_id: str) -> CronJobSpec | None: ...

    def set_enabled_if(
        self, job_id: str, enabled: bool, expected: CronJobSpec
    ) -> bool: ...

    def remove_if(self, job_id: str, expected: CronJobSpec) -> bool: ...


class InMemoryScheduler:
    """Reference SchedulerPort: process-local, insertion-ordered."""

    def __init__(self) -> None:
        self._jobs: dict[str, CronJobSpec] = {}
        self._counter = 0
        self._lock = threading.RLock()

    def add(self, spec: CronJobSpec) -> str:
        with self._lock:
            if any(job.name == spec.name for job in self._jobs.values()):
                raise ValueError(f"a cron job named {spec.name!r} already exists")
            self._counter += 1
            job_id = f"cron-{self._counter}"
            stored = copy.deepcopy(spec)
            stored.job_id = job_id
            self._jobs[job_id] = stored
            return job_id

    def get(self, job_id: str) -> CronJobSpec | None:
        with self._lock:
            spec = self._jobs.get(job_id)
            return copy.deepcopy(spec) if spec is not None else None

    def remove(self, job_id: str) -> bool:
        with self._lock:
            return self._jobs.pop(job_id, None) is not None

    def list(self) -> list[CronJobSpec]:
        with self._lock:
            return [copy.deepcopy(spec) for spec in self._jobs.values()]

    def set_enabled(self, job_id: str, enabled: bool) -> bool:
        with self._lock:
            spec = self._jobs.get(job_id)
            if spec is None:
                return False
            spec.enabled = enabled
            return True

    def _matches(self, stored, expected, *, ignore_enabled=False) -> bool:
        if stored is None or expected is None:
            return False
        for attr in ("name", "schedule", "payload", "kind", "delivery", "metadata"):
            if getattr(stored, attr, None) != getattr(expected, attr, None):
                return False
        return ignore_enabled or stored.enabled == expected.enabled

    def set_enabled_if(self, job_id: str, enabled: bool, expected) -> bool:
        with self._lock:
            stored = self._jobs.get(job_id)
            if stored is None or not self._matches(
                stored, expected, ignore_enabled=True
            ):
                return False
            stored.enabled = bool(enabled)
            return True

    def remove_if(self, job_id: str, expected) -> bool:
        with self._lock:
            stored = self._jobs.get(job_id)
            if not self._matches(stored, expected):
                return False
            del self._jobs[job_id]
            return True


class CronAuthoring:
    """The authoring verbs (create / list / remove / toggle) over a port."""

    def __init__(
        self,
        scheduler: SchedulerPort,
        approval_gate=None,
        allowed_commands: Collection[str] | None = None,
        **kwargs: Any,
    ):
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None) or kwargs.pop(
                "approver_gate", None
            )
        if allowed_commands is None:
            allowed_commands = kwargs.pop("command_allowlist", None)
        if kwargs:
            raise TypeError(f"unknown CronAuthoring arguments: {sorted(kwargs)}")
        self._scheduler = scheduler
        self._approval_gate = approval_gate
        self._allowed_commands = (
            frozenset(allowed_commands) if allowed_commands is not None else None
        )
        self._specs: dict[str, CronJobSpec] = {}

    def _require_approval(
        self,
        spec: CronJobSpec,
        kwargs: dict,
        *,
        check_allowlist: bool = False,
        extra_bindings=(),
        operation: str = "create",
        _consume: bool = True,
    ) -> None:
        kwargs.pop("_extra_bindings", None)
        if check_allowlist:
            if self._allowed_commands is None:
                raise PermissionError(
                    "command cron jobs require a configured command allowlist"
                )
            if spec.payload.strip() not in self._allowed_commands:
                raise PermissionError(
                    f"command payload {spec.payload!r} is not allowlisted"
                )
        gate = self._approval_gate
        if gate is None:
            raise PermissionError(
                "cron jobs require an ApprovalGate with an approved request"
            )

        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs[key]
                break
        binding = cron_approval_binding(spec, operation=operation)
        expected_detail = cron_approval_detail(spec, operation=operation)
        # Only the exact binding for this operation+enabled value may
        # authorize: an approval minted for the opposite enabled value
        # (extra_bindings) must never be consumable here.
        del extra_bindings

        def _validate(candidate, *, require_approved: bool = False) -> None:
            if candidate is None:
                raise PermissionError(
                    f"no approved approval request for cron job {spec.name!r}"
                )
            if require_approved:
                state = getattr(candidate, "state", None)
                if (
                    state is not None
                    and getattr(state, "value", str(state)) != "approved"
                ):
                    raise PermissionError(
                        f"no approved approval request for cron job {spec.name!r}"
                    )
            approved_subject = getattr(candidate, "subject", None)
            if approved_subject is not None and approved_subject != spec.name:
                raise PermissionError(
                    f"approval request is bound to {approved_subject!r}, "
                    f"not cron job {spec.name!r}"
                )
            if (getattr(candidate, "binding", "") or "") != binding:
                raise PermissionError(
                    f"approval request is bound to a different cron operation for {spec.name!r}"
                )
            if (getattr(candidate, "detail", "") or "") != expected_detail:
                raise PermissionError(
                    f"approval detail does not describe cron job {spec.name!r} payload"
                )

        # Peek and validate BEFORE consuming, so a detail/subject/binding
        # mismatch rejects without burning the one-time approval.
        peeked = None
        peek_available = False
        if req_id and hasattr(gate, "get"):
            peeked = gate.get(req_id)
            peek_available = True
        elif hasattr(gate, "find_approved"):
            try:
                peeked = gate.find_approved(spec.name, binding=binding)
            except TypeError:
                peeked = gate.find_approved(spec.name)
            peek_available = True
        if peek_available:
            if peeked is None:
                raise PermissionError(
                    f"no approved approval request for cron job {spec.name!r}"
                )
            _validate(peeked, require_approved=True)
        if not _consume:
            return
        approved = None
        if hasattr(gate, "consume_approved"):
            approved = gate.consume_approved(
                spec.name, binding=binding, request_id=req_id
            )
        elif req_id and hasattr(gate, "consume"):
            approved = gate.consume(req_id, binding=binding)
        _validate(approved)

    def _find_spec(self, job_id: str) -> CronJobSpec | None:
        # Resolve by real job_id only, through the SchedulerPort
        # surface (get/list): never by name, never via scheduler
        # private stores.
        # The scheduler is the system of record: its current record
        # wins over the locally tracked copy, so approval/allowlist
        # checks bind to the real payload, never a stale tracked one.
        get = getattr(self._scheduler, "get", None)
        if callable(get):
            found = get(job_id)
            if found is not None:
                if isinstance(found, dict):
                    ids = [k for k in ("job_id", "id") if found.get(k) is not None]
                    if ids and str(found[ids[0]]) != job_id:
                        found = None
                    else:
                        try:
                            found = CronJobSpec(
                                name=str(found["name"]),
                                schedule=str(found["schedule"]),
                                payload=str(found["payload"]),
                                kind=str(found.get("kind", "prompt")),
                                delivery=str(found.get("delivery", "")),
                                enabled=bool(found.get("enabled", True)),
                                metadata=dict(found.get("metadata") or {}),
                                job_id=job_id,
                            )
                        except Exception:
                            return None
                if found is not None:
                    spec = copy.deepcopy(found)
                    self._specs[job_id] = copy.deepcopy(spec)
                    return spec
        try:
            jobs = self._scheduler.list()
        except Exception:
            jobs = []
        for item in jobs or []:
            spec = item[1] if isinstance(item, tuple) and len(item) == 2 else item
            tuple_match = (
                isinstance(item, tuple) and len(item) == 2 and str(item[0]) == job_id
            )
            if isinstance(spec, dict):
                if tuple_match or job_id in {
                    str(spec.get(k))
                    for k in ("job_id", "id")
                    if spec.get(k) is not None
                }:
                    try:
                        return CronJobSpec(
                            name=str(spec["name"]),
                            schedule=str(spec["schedule"]),
                            payload=str(spec["payload"]),
                            kind=str(spec.get("kind", "prompt")),
                            delivery=str(spec.get("delivery", "")),
                            enabled=bool(spec.get("enabled", True)),
                            metadata=dict(spec.get("metadata") or {}),
                            job_id=job_id,
                        )
                    except Exception:
                        return None
                continue
            for attr in ("job_id", "id"):
                value = getattr(spec, attr, None)
                if value is not None and str(value) == job_id:
                    found_spec = copy.deepcopy(spec)
                    self._specs[job_id] = copy.deepcopy(found_spec)
                    return found_spec
        # Tracked fallback only when the scheduler exposes no get()
        # surface to contradict it.
        if get is None:
            tracked = self._specs.get(job_id)
            if tracked is not None:
                return copy.deepcopy(tracked)
        return None

    def create(self, spec: CronJobSpec, **kwargs: Any) -> str:
        if any(job.name == spec.name for job in self._scheduler.list()):
            raise ValueError(f"a cron job named {spec.name!r} already exists")
        # Creation always requires approval, enabled or not: a disabled
        # job persisted approval-free could not be removed/disabled
        # through this layer without a gate, and could be enabled later.
        # Validate (peek) without burning the one-time approval, add,
        # then consume; if add() fails the approval stays spendable.
        self._require_approval(
            spec, kwargs, check_allowlist=spec.kind == "command", _consume=False
        )
        # Persist disabled so the job cannot fire before the one-time
        # approval is consumed; enable only after consumption succeeds.
        persisted = copy.deepcopy(spec)
        persisted.enabled = False
        job_id = self._scheduler.add(persisted)

        def _rollback() -> str:
            notes: list[str] = []
            set_enabled = getattr(self._scheduler, "set_enabled", None)
            if callable(set_enabled):
                try:
                    if set_enabled(job_id, False) is not True:
                        notes.append("disable returned False")
                except Exception as exc:
                    notes.append(f"disable failed: {exc}")
            removed: bool | None = None
            remove_if = getattr(self._scheduler, "remove_if", None)
            remove = getattr(self._scheduler, "remove", None)
            try:
                if callable(remove_if):
                    removed = bool(remove_if(job_id, copy.deepcopy(persisted)))
            except Exception as exc:
                notes.append(f"remove_if failed: {exc}")
            if removed is not True:
                # The persisted payload may have been swapped after
                # add(): remove_if cannot match the swapped record, so
                # fall back to raw remove() rather than leave the
                # unapproved swapped job persisted (disabled) where a
                # later raw set_enabled could fire it.
                if callable(remove):
                    try:
                        removed = bool(remove(job_id))
                    except Exception as exc:
                        notes.append(f"remove failed: {exc}")
                elif removed is None:
                    notes.append("scheduler has no remove operation")
            if removed is not True:
                # CAS-only port (set_enabled_if/remove_if, no raw
                # set_enabled/remove): remove_if(persisted) cannot match
                # a record swapped after add(), so re-read the current
                # record and CAS against it, mirroring set_enabled's
                # rollback, rather than leave the swapped job enabled.
                try:
                    _fresh = self._find_spec(job_id)
                except Exception:
                    _fresh = None
                if _fresh is not None:
                    _remove_if_rb = getattr(self._scheduler, "remove_if", None)
                    if callable(_remove_if_rb):
                        try:
                            removed = bool(_remove_if_rb(job_id, copy.deepcopy(_fresh)))
                        except Exception as exc:
                            notes.append(f"remove_if(fresh) failed: {exc}")
                    if removed is not True:
                        _set_if_rb = getattr(self._scheduler, "set_enabled_if", None)
                        if callable(_set_if_rb):
                            try:
                                if bool(
                                    _set_if_rb(job_id, False, copy.deepcopy(_fresh))
                                ):
                                    notes.append("rollback CAS-disabled swapped job")
                            except Exception as exc:
                                notes.append(f"set_enabled_if(fresh) failed: {exc}")
            if removed is False:
                notes.append("remove returned False")
            if removed is not True:
                get = getattr(self._scheduler, "get", None)
                try:
                    remaining = get(job_id) if callable(get) else None
                    if remaining is None and callable(get):
                        return "; ".join(notes) or "rollback unverified"
                    if remaining is not None and not getattr(
                        remaining, "enabled", True
                    ):
                        return "; ".join(notes) or "job left disabled"
                except Exception as exc:
                    notes.append(f"verify failed: {exc}")
                return "rollback unverified: job may remain persisted" + (
                    f" ({'; '.join(notes)})" if notes else ""
                )
            return ""

        def _assert_persisted_intact(stage: str) -> None:
            # Re-verify the durable record after add() (and again before
            # enabling): a payload swapped/enabled via the raw scheduler
            # port between add and consume/enable must not burn the
            # approval for the original spec or be left live.
            fresh = self._find_spec(job_id)
            if fresh is None or cron_approval_detail(
                fresh, operation="create"
            ) != cron_approval_detail(persisted, operation="create"):
                note = _rollback()
                raise PermissionError(
                    f"cron job {spec.name!r} changed after persist ({stage}); "
                    "refusing to consume approval or enable the swapped "
                    "record" + (f"; {note}" if note else "")
                )

        _assert_persisted_intact("before approval consumption")
        try:
            self._require_approval(spec, kwargs, check_allowlist=spec.kind == "command")
        except Exception as exc:
            note = _rollback()
            if note and "unverified" in note:
                raise PermissionError(
                    f"{exc}; {note}: refusing to leave an approved-only job persisted after failed consumption"
                ) from exc
            raise
        if spec.enabled:
            _assert_persisted_intact("before enable")
            enabled_ok = False
            enable_err = ""
            set_if = getattr(self._scheduler, "set_enabled_if", None)
            set_enabled = getattr(self._scheduler, "set_enabled", None)
            try:
                if callable(set_if):
                    enabled_ok = bool(set_if(job_id, True, copy.deepcopy(persisted)))
                elif callable(set_enabled):
                    enabled_ok = bool(set_enabled(job_id, True))
                else:
                    enable_err = "scheduler cannot enable the consumed job"
            except Exception as exc:
                enable_err = f"enable failed: {exc}"
            if not enabled_ok:
                note = _rollback()
                raise PermissionError(
                    f"cron job {spec.name!r} could not be enabled after approval consumption"
                    + (f": {enable_err}" if enable_err else "")
                    + (f"; {note}" if note else "")
                )
        tracked = copy.deepcopy(spec)
        tracked.job_id = job_id
        self._specs[job_id] = tracked
        return job_id

    def list(self) -> list[CronJobSpec]:
        return [copy.deepcopy(spec) for spec in self._scheduler.list()]

    def _reverify(
        self, job_id: str, spec: CronJobSpec, operation: str, target_enabled=None
    ) -> None:
        fresh = self._find_spec(job_id)
        if fresh is None:
            raise PermissionError(
                f"cron job {job_id!r} changed before {operation} could be verified"
            )
        expected = copy.deepcopy(spec)
        if target_enabled is not None:
            expected.enabled = fresh.enabled
        if cron_approval_detail(fresh, operation=operation) != cron_approval_detail(
            expected, operation=operation
        ):
            raise PermissionError(
                f"cron job {job_id!r} changed between approval and {operation}; refusing"
            )

    def remove(self, job_id: str, **kwargs: Any) -> bool:
        spec = self._find_spec(job_id)
        if spec is None:
            raise PermissionError(
                f"cannot verify approval for unknown cron job {job_id!r}"
            )
        kwargs.pop("_extra_bindings", None)
        # Peek-validate, reverify and capability-check BEFORE consuming,
        # so a changed job / unsupported scheduler does not burn approval.
        self._require_approval(spec, kwargs, operation="remove", _consume=False)
        self._reverify(job_id, spec, "remove")
        remove_if = getattr(self._scheduler, "remove_if", None)
        if not callable(remove_if):
            raise PermissionError(
                "scheduler does not support compare-and-remove; refusing "
                "by-id removal that cannot revalidate the approved payload"
            )
        self._require_approval(spec, kwargs, operation="remove")
        try:
            removed = remove_if(job_id, copy.deepcopy(spec))
        except TypeError as exc:
            raise PermissionError(
                "scheduler remove_if rejected the expected payload; refusing by-id removal"
            ) from exc
        if not removed:
            raise PermissionError(
                f"cron job {job_id!r} changed between approval and remove; refusing"
            )
        if removed:
            self._specs.pop(job_id, None)
        return bool(removed)

    def set_enabled(self, job_id: str, enabled: bool, **kwargs: Any) -> bool:
        spec = self._find_spec(job_id)
        if spec is None:
            raise PermissionError(
                f"cannot verify approval for unknown cron job {job_id!r}"
            )
        target = copy.deepcopy(spec)
        target.enabled = bool(enabled)
        self._require_approval(
            target,
            kwargs,
            check_allowlist=bool(enabled) and target.kind == "command",
            operation="set_enabled",
            _consume=False,
        )
        self._reverify(job_id, spec, "set_enabled", target_enabled=enabled)
        set_if = getattr(self._scheduler, "set_enabled_if", None)
        if not callable(set_if):
            raise PermissionError(
                "scheduler does not support compare-and-set_enabled; refusing "
                "by-id enablement that cannot revalidate the approved payload"
            )
        self._require_approval(
            target,
            kwargs,
            check_allowlist=bool(enabled) and target.kind == "command",
            operation="set_enabled",
        )
        try:
            ok = set_if(job_id, bool(enabled), copy.deepcopy(spec))
        except TypeError as exc:
            raise PermissionError(
                "scheduler set_enabled_if rejected the expected payload; refusing by-id enablement"
            ) from exc
        if not ok:
            raise PermissionError(
                f"cron job {job_id!r} changed between approval and set_enabled; refusing"
            )
        if ok:
            fresh = self._find_spec(job_id)
            if fresh is None or cron_approval_detail(
                fresh, operation="set_enabled"
            ) != cron_approval_detail(target, operation="set_enabled"):
                # Missing or swapped record: never report success.
                rollback_note = ""
                rolled = False
                try:
                    rolled = bool(
                        set_if(job_id, bool(spec.enabled), copy.deepcopy(target))
                    )
                except Exception as exc:
                    rollback_note = f"rollback failed: {exc}"
                if not rolled:
                    # CAS-only fallback: re-read the current (swapped)
                    # record and CAS against it, so rollback works on a
                    # port implementing only set_enabled_if/remove_if.
                    try:
                        fresh_now = self._find_spec(job_id)
                    except Exception:
                        fresh_now = None
                    if fresh_now is not None:
                        try:
                            rolled = bool(
                                set_if(job_id, False, copy.deepcopy(fresh_now))
                            )
                        except Exception as exc:
                            rollback_note = f"rollback failed: {exc}"
                        if not rolled:
                            remove_if_rb = getattr(self._scheduler, "remove_if", None)
                            if callable(remove_if_rb):
                                try:
                                    rolled = bool(
                                        remove_if_rb(job_id, copy.deepcopy(fresh_now))
                                    )
                                except Exception as exc:
                                    rollback_note = f"rollback failed: {exc}"
                if not rolled:
                    # set_enabled_if still compares payload, so it cannot
                    # match a swapped record: disable raw so the
                    # unapproved payload cannot fire, else remove it.
                    raw_set = getattr(self._scheduler, "set_enabled", None)
                    if callable(raw_set):
                        try:
                            rolled = raw_set(job_id, False) is True
                        except Exception as exc:
                            rollback_note = f"rollback failed: {exc}"
                    if not rolled:
                        raw_remove = getattr(self._scheduler, "remove", None)
                        if callable(raw_remove):
                            try:
                                rolled = bool(raw_remove(job_id))
                            except Exception as exc:
                                rollback_note = f"rollback failed: {exc}"
                    if not rolled:
                        rollback_note = (
                            rollback_note
                            or "rollback unverified: record changed again before rollback"
                        )
                suffix = (
                    f"; {rollback_note}"
                    if rollback_note
                    else "; rolled back enablement"
                )
                raise PermissionError(
                    f"cron job {job_id!r} changed during set_enabled{suffix}"
                )
            if job_id in self._specs:
                self._specs[job_id].enabled = bool(enabled)
        return ok


__all__ = [
    "CronAuthoring",
    "CronJobSpec",
    "InMemoryScheduler",
    "SchedulerPort",
    "validate_schedule",
]
