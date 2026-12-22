"""Omega Prime Interface service — contract v1 implementation.

Implements §3 dispatch lifecycle, §4 event taxonomy (published via
the injected bus), §5 HITL relay, §6 steering, §7 tool/skill
invocation with mandatory receipts and the category gate, §8.2
deterministic seat generation, §9 capability discovery, §10 bounds +
kill switch + refusals, §11 health/degraded modes.

The service is the single writer of interface records (§1.2). It
holds no model credential and makes no model call (§0): execution
inside a dispatch is performed by an executor callable — Wave 4
wires the surface default (MCP tools/call against the repo's own
registry, plus the repo skill loader); the agent-loop production
caller is Wave 5. The invocation surface enforces the gate and
writes the receipt regardless of executor.
"""

import hashlib
import secrets
import time
import uuid
from pathlib import Path
from xml.sax.saxutils import escape

from . import categories
from .canon import fingerprint, sha256_text
from .discovery import build_capability_document
from .errors import (CAPABILITY_MISMATCH, GATE_REFUSAL, HITL_EXPIRED,
                     PAYLOAD_TOO_LARGE, UPSTREAM_ERROR, VERSION_MISMATCH,
                     RefusalError)
from .roster import RepoSkills, roster_index

CONTRACT_VERSION = "1.0.0"
PRINCIPALS = {"operator", "claude-seat", "omega-prime", "consumer"}
TERMINAL = {"COMPLETED", "FAILED", "CANCELLED"}
NON_TERMINAL = {"QUEUED", "CLAIMED", "RUNNING", "WAITING_HITL"}
ESCALATION_TIERS = {"wonder"}

DEFAULT_BOUNDS = {
    "max_in_flight": 3,
    "max_per_hour": 10,
    "lease_s": 120,
    "hitl_threshold_s": 900,
    "hitl_expiry_s": 86400,
    "max_prompt_bytes": 65536,
    "max_event_bytes": 65536,
    "max_steer_bytes": 16384,
    "write_ceiling_per_hour": 600,
}

SEAT_PROTOCOL_BLOCK = (
    "INTERFACE PROTOCOL (contract v1): verbs claim/heartbeat/events/"
    "hitl/steer/complete/fail; bounds 3 in flight, 10 per hour; "
    "receipts mandatory; no fallback across tool surfaces."
)


def structure_prompt(prompt: str, meta: dict) -> str:
    """Deterministic XML restructuring; raw prompt verbatim in <raw>."""
    attrs = " ".join(f'{k}="{escape(str(v), {chr(34): "&quot;"})}"'
                     for k, v in sorted(meta.items()))
    return (f"<prompt {attrs}><meta/><intent>execute the raw prompt</intent>"
            f"<constraints/><acceptance/>"
            f"<raw>{escape(prompt)}</raw></prompt>")


class InterfaceService:
    def __init__(self, ledger, bus, run_dir, *, plane_probe=None,
                 require_plane=False, bounds=None, discovery=None,
                 skills_provider=None, tool_executor=None, skill_executor=None,
                 assembled_prompt_path=None, clock=time.time):
        self.ledger = ledger
        self.bus = bus
        self.run_dir = Path(run_dir)
        self.run_dir.mkdir(parents=True, exist_ok=True)
        self.plane_probe = plane_probe  # callable -> (ledger_ok, stream_ok)
        self.require_plane = require_plane
        self.bounds = {**DEFAULT_BOUNDS, **(bounds or {})}
        self.discovery = discovery      # callable -> list of MCP tool dicts
        # Wave 4: the skills surface ships wired to the repo skill set
        # (§7.2), not stubbed empty; a provider with a `load` method is
        # also the default skill executor (it loads the instructions).
        self.skills_provider = (skills_provider if skills_provider is not None
                                else RepoSkills())
        self.tool_executor = tool_executor    # default executor for invoke_tool
        self.skill_executor = (skill_executor if skill_executor is not None
                               else getattr(self.skills_provider, "load", None))
        self.assembled_prompt_path = assembled_prompt_path
        self.clock = clock
        self._capability = None
        self._write_log = []            # (principal, ts) for write ceilings

    # -- internal helpers ---------------------------------------------
    def _now(self):
        return self.clock()

    def _refuse(self, principal, route, code, reason):
        self.ledger.add_refusal({"principal": principal, "route": route,
                                 "error_code": code, "reason": reason,
                                 "ts": self._now()})
        raise RefusalError(code, reason)

    def _check_principal(self, principal, route, allowed):
        if principal not in PRINCIPALS or principal not in allowed:
            self._refuse(principal, route, GATE_REFUSAL,
                         f"principal {principal!r} may not {route}")

    def kill_switch_engaged(self) -> bool:
        return (self.run_dir / "INTERFACE.PAUSED").exists()

    def _plane(self):
        if self.plane_probe is None:
            return (True, True)
        try:
            return self.plane_probe()
        except Exception:
            return (False, False)

    def _require_plane_writable(self, principal, route):
        ledger_ok, stream_ok = self._plane()
        if self.require_plane and not (ledger_ok and stream_ok):
            self._refuse(principal, route, UPSTREAM_ERROR,
                         "plane unreachable: durable writes fail closed")

    def _emit(self, dispatch, cls, payload, author):
        record = {"class": cls, "dispatch_id": dispatch["dispatch_id"],
                  "author": author, "ts": self._now(),
                  "correlation_id": dispatch["correlation_id"], **payload}
        seq = self.ledger.append_event(dispatch["dispatch_id"], record)
        record["seq"] = seq
        self.bus.publish(f"op.event.{dispatch['dispatch_id']}", record)
        if cls == "job.stage":
            self.bus.publish("op.dispatch.state", record)
        return record

    def _save(self, dispatch):
        dispatch["updated_at"] = self._now()
        self.ledger.put_dispatch(dispatch)

    def _get(self, dispatch_id, principal, route):
        d = self.ledger.get_dispatch(dispatch_id)
        if d is None:
            self._refuse(principal, route, UPSTREAM_ERROR,
                         f"no such dispatch {dispatch_id}")
        return d

    def _receipt(self, dispatch, principal, name, kind, outcome,
                 duration_ms, error_code, detail):
        receipt = {"correlation_id": dispatch["correlation_id"],
                   "caller": principal, "dispatch_id": dispatch["dispatch_id"],
                   kind: name, "outcome": outcome, "duration_ms": duration_ms,
                   "error_code": error_code, "detail": detail,
                   "ts": self._now()}
        self.ledger.add_receipt(receipt)
        return receipt

    # -- dispatch lifecycle (§3) ---------------------------------------
    def dispatch(self, principal, arguments, contract_version=CONTRACT_VERSION):
        route = "dispatch"
        self._check_principal(principal, route, {"operator", "omega-prime"})
        if not contract_version.startswith("1."):
            self._refuse(principal, route, VERSION_MISMATCH,
                         f"contract {contract_version} outside 1.x additive range")
        if self.kill_switch_engaged():
            self._refuse(principal, route, GATE_REFUSAL,
                         "interface kill switch engaged")
        self._require_plane_writable(principal, route)
        prompt = arguments.get("prompt")
        if not prompt or not isinstance(prompt, str):
            self._refuse(principal, route, GATE_REFUSAL, "prompt is required")
        if len(prompt.encode()) > self.bounds["max_prompt_bytes"]:
            self._refuse(principal, route, PAYLOAD_TOO_LARGE, "prompt over ceiling")
        tier = arguments.get("tier", "ember")
        if tier in ESCALATION_TIERS and not arguments.get("reason"):
            self._refuse(principal, route, GATE_REFUSAL,
                         "escalation tier requires a reason")
        idem = arguments.get("idempotency_key") or uuid.uuid4().hex
        existing = self.ledger.by_idempotency(idem)
        if existing is not None:
            return {**existing, "duplicate_suppressed": True}
        all_d = self.ledger.all_dispatches()
        in_flight = [d for d in all_d if d["status"] in NON_TERMINAL]
        if len(in_flight) >= self.bounds["max_in_flight"]:
            self._refuse(principal, route, GATE_REFUSAL,
                         f"in-flight bound reached ({self.bounds['max_in_flight']})")
        hour_ago = self._now() - 3600
        recent = [d for d in all_d if d["created_at"] >= hour_ago]
        if len(recent) >= self.bounds["max_per_hour"]:
            self._refuse(principal, route, GATE_REFUSAL,
                         f"hourly bound reached ({self.bounds['max_per_hour']})")
        dispatch_id = "dsp-" + secrets.token_hex(6)
        record = {
            "dispatch_id": dispatch_id, "contract_version": CONTRACT_VERSION,
            "principal": principal,
            "correlation_id": arguments.get("correlation_id") or uuid.uuid4().hex,
            "idempotency_key": idem, "tool_surface": "omega-prime",
            "arguments": {"prompt": prompt,
                          "tool_allowlist": arguments.get("tool_allowlist"),
                          "tool_denylist": arguments.get("tool_denylist")},
            "tier": tier, "status": "QUEUED", "stage": "queued",
            "session_id": None, "seat_id": None, "lease_until": None,
            "created_at": self._now(), "updated_at": self._now(),
            "schema_version": 1,
        }
        prompt_xml = structure_prompt(prompt, {"dispatch_id": dispatch_id,
                                               "tier": tier})
        record["structure_hash"] = sha256_text(prompt_xml)
        self.ledger.put_dispatch(record)
        self._emit(record, "dispatch.intent",
                   {"prompt": prompt, "prompt_xml": prompt_xml,
                    "structure_hash": record["structure_hash"]}, principal)
        self._emit(record, "job.stage", {"stage": "queued", "status": "QUEUED"},
                   "omega-prime")
        return record

    def claim(self, principal, dispatch_id, seat_id):
        route = "claim"
        self._check_principal(principal, route, {"claude-seat"})
        d = self._get(dispatch_id, principal, route)
        if d["status"] == "QUEUED":
            d["status"], d["stage"] = "CLAIMED", "claimed"
            d["seat_id"] = seat_id
            d["lease_until"] = self._now() + self.bounds["lease_s"]
            d["session_id"] = d["session_id"] or f"sess-{uuid.uuid4().hex[:12]}"
            self._save(d)
            self._emit(d, "job.stage", {"stage": "claimed", "status": "CLAIMED",
                                        "seat_id": seat_id}, principal)
            return d
        if d["status"] in ("CLAIMED", "RUNNING") and d["seat_id"] != seat_id:
            self._refuse(principal, route, GATE_REFUSAL,
                         "first-claim-wins: dispatch already claimed")
        return d

    def claim_next(self, principal, seat_id):
        self._check_principal(principal, "claim", {"claude-seat"})
        self.sweep_leases()
        for d in self.ledger.all_dispatches():
            if d["status"] == "QUEUED":
                return self.claim(principal, d["dispatch_id"], seat_id)
        return None

    def heartbeat(self, principal, dispatch_id, seat_id):
        d = self._get(dispatch_id, principal, "heartbeat")
        if d["seat_id"] != seat_id or d["status"] not in ("CLAIMED", "RUNNING", "WAITING_HITL"):
            self._refuse(principal, "heartbeat", GATE_REFUSAL,
                         "heartbeat from non-owning seat")
        d["lease_until"] = self._now() + self.bounds["lease_s"]
        self._save(d)
        return d

    def sweep_leases(self):
        """Expired leases return the dispatch to QUEUED, as an event (§3.1)."""
        now = self._now()
        out = []
        for d in self.ledger.all_dispatches():
            if d["status"] in ("CLAIMED", "RUNNING") and d.get("lease_until") \
                    and d["lease_until"] < now:
                d["status"], d["stage"] = "QUEUED", "queued"
                d["seat_id"], d["lease_until"] = None, None
                self._save(d)
                self._emit(d, "session.event",
                           {"kind": "lease_expired"}, "omega-prime")
                self._emit(d, "job.stage", {"stage": "queued", "status": "QUEUED"},
                           "omega-prime")
                out.append(d["dispatch_id"])
        return out

    def release(self, principal, dispatch_id, seat_id):
        d = self._get(dispatch_id, principal, "release")
        if d["seat_id"] != seat_id:
            self._refuse(principal, "release", GATE_REFUSAL,
                         "release from non-owning seat")
        d["status"], d["stage"] = "QUEUED", "queued"
        d["seat_id"], d["lease_until"] = None, None
        self._save(d)
        self._emit(d, "seat.released", {"seat_id": seat_id}, principal)
        self._emit(d, "job.stage", {"stage": "queued", "status": "QUEUED"}, principal)
        return d

    def start(self, principal, dispatch_id, seat_id):
        d = self._get(dispatch_id, principal, "start")
        if d["seat_id"] != seat_id or d["status"] != "CLAIMED":
            self._refuse(principal, "start", GATE_REFUSAL,
                         "only the claiming seat may start a claimed dispatch")
        d["status"], d["stage"] = "RUNNING", "running"
        self._save(d)
        self._emit(d, "job.stage", {"stage": "running", "status": "RUNNING"}, principal)
        return d

    def _terminal(self, principal, dispatch_id, seat_id, status, summary):
        d = self._get(dispatch_id, principal, "complete")
        if d["status"] in TERMINAL:
            self._refuse(principal, "complete", GATE_REFUSAL,
                         "terminal transitions are final (exactly-once)")
        if seat_id is not None and d["seat_id"] != seat_id:
            self._refuse(principal, "complete", GATE_REFUSAL,
                         "terminal transition from non-owning seat")
        d["status"], d["stage"] = status, status.lower()
        d["summary"] = summary
        events = self.ledger.events(dispatch_id)
        d["stats"] = {
            "events": len(events),
            "tool_calls": sum(1 for e in events if e["class"] == "tool_call"),
            "steerings": sum(1 for e in events if e["class"] == "steering.intent"),
            "hitl": sum(1 for e in events if e["class"] == "hitl.question"),
            "duration_s": round(self._now() - d["created_at"], 3),
        }
        self._save(d)
        self._emit(d, "job.stage", {"stage": d["stage"], "status": status,
                                    "summary": summary}, principal)
        for r in self.ledger.receipts():
            if r["dispatch_id"] == dispatch_id:
                self._emit(d, "invocation.receipt", {"receipt": r}, "omega-prime")
        return d

    def complete(self, principal, dispatch_id, seat_id, summary=""):
        self._check_principal(principal, "complete", {"claude-seat", "operator"})
        return self._terminal(principal, dispatch_id, seat_id, "COMPLETED", summary)

    def fail(self, principal, dispatch_id, seat_id, summary=""):
        self._check_principal(principal, "fail", {"claude-seat", "operator"})
        return self._terminal(principal, dispatch_id, seat_id, "FAILED", summary)

    def cancel(self, principal, dispatch_id):
        self._check_principal(principal, "cancel", {"operator"})
        return self._terminal(principal, dispatch_id, None, "CANCELLED", "cancelled by operator")

    # -- HITL (§5) --------------------------------------------------------
    def raise_hitl(self, principal, dispatch_id, question, seat_id=None):
        route = "hitl"
        d = self._get(dispatch_id, principal, route)
        if d["status"] in TERMINAL:
            self._refuse(principal, route, GATE_REFUSAL, "dispatch is terminal")
        for h in self.ledger.hitl_for_dispatch(dispatch_id):
            if h["status"] == "open" and h["question"] == question:
                return h  # dedupe: identical open question returns existing id
        hitl_id = "hitl-" + secrets.token_hex(6)
        record = {"hitl_id": hitl_id, "dispatch_id": dispatch_id,
                  "question": question, "status": "open",
                  "asked_at": self._now(), "reminded": False, "answer": None}
        self.ledger.put_hitl(record)
        d["status"], d["stage"] = "WAITING_HITL", "waiting_hitl"
        self._save(d)
        self._emit(d, "hitl.question", {"hitl_id": hitl_id, "question": question},
                   principal)
        self._emit(d, "job.stage", {"stage": "waiting_hitl", "status": "WAITING_HITL"},
                   principal)
        return record

    def answer_hitl(self, principal, dispatch_id, hitl_id, answer):
        route = "hitl-answer"
        self._check_principal(principal, route, {"operator"})
        d = self._get(dispatch_id, principal, route)
        h = self.ledger.get_hitl(hitl_id)
        if h is None or h["dispatch_id"] != dispatch_id:
            self._refuse(principal, route, UPSTREAM_ERROR, "no such hitl question")
        if h["status"] == "expired":
            self._refuse(principal, route, HITL_EXPIRED, "question expired unanswered")
        if h["status"] != "open":
            self._refuse(principal, route, GATE_REFUSAL, "question already answered")
        h["status"], h["answer"], h["answered_at"] = "answered", answer, self._now()
        self.ledger.put_hitl(h)
        d["status"], d["stage"] = "RUNNING", "running"
        self._save(d)
        self._emit(d, "hitl.answer", {"hitl_id": hitl_id, "answer": answer}, principal)
        self._emit(d, "job.stage", {"stage": "running", "status": "RUNNING"}, principal)
        return h

    def sweep_hitl(self):
        now = self._now()
        reminded, expired = [], []
        for d in self.ledger.all_dispatches():
            for h in self.ledger.hitl_for_dispatch(d["dispatch_id"]):
                if h["status"] != "open":
                    continue
                age = now - h["asked_at"]
                if age > self.bounds["hitl_expiry_s"]:
                    h["status"] = "expired"
                    self.ledger.put_hitl(h)
                    self._emit(d, "hitl.expired", {"hitl_id": h["hitl_id"]},
                               "omega-prime")
                    expired.append(h["hitl_id"])
                elif age > self.bounds["hitl_threshold_s"] and not h["reminded"]:
                    h["reminded"] = True
                    self.ledger.put_hitl(h)
                    self._emit(d, "session.event",
                               {"kind": "hitl_reminder", "hitl_id": h["hitl_id"],
                                "age_s": age}, "omega-prime")
                    reminded.append(h["hitl_id"])
        return {"reminded": reminded, "expired": expired}

    # -- steering (§6) ------------------------------------------------------
    def steer(self, principal, dispatch_id, text):
        route = "steer"
        self._check_principal(principal, route, {"operator"})
        if len(text.encode()) > self.bounds["max_steer_bytes"]:
            self._refuse(principal, route, PAYLOAD_TOO_LARGE, "steer over ceiling")
        d = self._get(dispatch_id, principal, route)
        if d["status"] in TERMINAL:
            self._refuse(principal, route, GATE_REFUSAL, "cannot steer a terminal dispatch")
        return self._emit(d, "steering.intent", {"text": text}, principal)

    def pull_steers(self, dispatch_id, since_seq=0):
        return [e for e in self.ledger.events(dispatch_id)
                if e["class"] == "steering.intent" and e["seq"] > since_seq]

    # -- invocation surface (§7) --------------------------------------------
    def _write_ceiling(self, principal, route):
        hour_ago = self._now() - 3600
        self._write_log = [(p, t) for p, t in self._write_log if t >= hour_ago]
        mine = [t for p, t in self._write_log if p == principal]
        if len(mine) >= self.bounds["write_ceiling_per_hour"]:
            self._refuse(principal, route, GATE_REFUSAL,
                         "per-principal write ceiling exceeded")
        self._write_log.append((principal, self._now()))

    def invoke_tool(self, principal, dispatch_id, tool, arguments=None,
                    executor=None, seat_id=None):
        route = "invoke-tool"
        self._write_ceiling(principal, route)
        d = self._get(dispatch_id, principal, route)
        allow = d["arguments"].get("tool_allowlist")
        deny = d["arguments"].get("tool_denylist") or []
        started = self.clock()
        def done(outcome, error_code, detail, result=None):
            receipt = self._receipt(d, principal, tool, "tool", outcome,
                                    int((self.clock() - started) * 1000),
                                    error_code, detail)
            self._emit(d, "tool_call",
                       {"tool": tool, "outcome": outcome,
                        "receipt_ref": receipt["correlation_id"]}, principal)
            return {"receipt": receipt, "result": result}
        def refuse(detail):
            r = done("refused", GATE_REFUSAL, detail)
            self.ledger.add_refusal({"principal": principal, "route": route,
                                     "error_code": GATE_REFUSAL,
                                     "reason": detail, "ts": self._now()})
            return r
        if tool in deny or (allow is not None and tool not in allow):
            return refuse("tool outside the dispatch allow/deny lists")
        if self.discovery is not None and tool not in self.roster():
            # §7.1: tools execute only through the registry the MCP host
            # serves; a name discovery does not list is not invocable.
            return refuse("tool not in the served roster "
                          "(capability discovery is the surface)")
        cat = categories.classify(tool)
        if cat == "greptile-refused":
            return refuse("qua_greptile_review is refused by standing policy")
        if cat != "read/check":
            return refuse(f"category {cat} is blocked pending the owner's "
                          "per-category approval")
        if executor is None:
            executor = self.tool_executor
        if executor is None:
            return done("error", UPSTREAM_ERROR,
                        "no executor wired for this service instance")
        try:
            result = executor(tool, arguments or {})
            return done("ok", None, "executed through the Omega Prime registry surface",
                        result)
        except Exception as e:  # executor failure is a receipt, not a crash
            return done("error", UPSTREAM_ERROR, f"executor error: {e}")

    def invoke_skill(self, principal, dispatch_id, skill, via="interface",
                     executor=None):
        route = "invoke-skill"
        d = self._get(dispatch_id, principal, route)
        started = self.clock()
        def done(outcome, error_code, detail, result=None):
            receipt = self._receipt(d, principal, skill, "skill", outcome,
                                    int((self.clock() - started) * 1000),
                                    error_code, detail)
            self._emit(d, "skill.invoked",
                       {"skill": skill, "via": via, "outcome": outcome,
                        "receipt_ref": receipt["correlation_id"]}, principal)
            return {"receipt": receipt, "result": result}
        if skill not in self.skills_provider():
            # §7.2: the invocable skill set is the repo skill set the
            # capability document lists; anything else is not a surface.
            r = done("refused", GATE_REFUSAL,
                     "skill not in the repo skill set "
                     "(capability discovery is the surface)")
            self.ledger.add_refusal({"principal": principal, "route": route,
                                     "error_code": GATE_REFUSAL,
                                     "reason": r["receipt"]["detail"],
                                     "ts": self._now()})
            return r
        if executor is None:
            executor = self.skill_executor
        if executor is None:
            return done("ok", None, "skill invoked")
        try:
            result = executor(skill)
            return done("ok", None, "skill invoked", result)
        except Exception as e:  # executor failure is a receipt, not a crash
            return done("error", UPSTREAM_ERROR, f"executor error: {e}")

    # -- seat generation (§8.2) ----------------------------------------------
    def generate_seat(self, dispatch_id):
        d = self._get(dispatch_id, "omega-prime", "generate-seat")
        assembled = ""
        if self.assembled_prompt_path and Path(self.assembled_prompt_path).exists():
            assembled = Path(self.assembled_prompt_path).read_text()
        parts = {"prompt": d["arguments"]["prompt"], "assembled": assembled,
                 "protocol": SEAT_PROTOCOL_BLOCK}
        return {**parts, "sha256": sha256_text(
            parts["prompt"] + "\x00" + parts["assembled"] + "\x00" + parts["protocol"])}

    # -- capability discovery (§9) --------------------------------------------
    def roster(self):
        """The served tool roster: name -> {schema_hash, category} (§7.1, §9).

        Derived from the capability document, so it refreshes exactly
        when discovery does (force=True or a fresh service); the
        fingerprint discipline of §9 bounds how stale it can be.
        """
        return roster_index(self.capability())

    def capability(self, force=False):
        if self._capability is None or force:
            tools = self.discovery() if self.discovery else []
            self._capability = build_capability_document(
                tools, self.skills_provider(), dict(self.bounds),
                now=self._now())
        return self._capability

    def verify_fingerprint(self, presented, principal="consumer"):
        cap = self.capability()
        if self._now() > cap["expires_at"]:
            self._refuse(principal, "capability", CAPABILITY_MISMATCH,
                         "capability fingerprint expired (TTL 900s); re-discover")
        if presented != cap["fingerprint"]:
            self._refuse(principal, "capability", CAPABILITY_MISMATCH,
                         "capability fingerprint drift; re-discover")
        return True

    # -- health (§11) ------------------------------------------------------------
    def health(self):
        ledger_ok, stream_ok = self._plane()
        all_d = self.ledger.all_dispatches()
        in_flight = [d for d in all_d if d["status"] in NON_TERMINAL]
        oldest_hitl = None
        for d in all_d:
            for h in self.ledger.hitl_for_dispatch(d["dispatch_id"]):
                if h["status"] == "open":
                    age = self._now() - h["asked_at"]
                    oldest_hitl = age if oldest_hitl is None else max(oldest_hitl, age)
        plane_ok = ledger_ok and stream_ok
        status = "READY" if plane_ok else "DEGRADED"
        return {"status": status, "contract_version": CONTRACT_VERSION,
                "plane": {"ledger": ledger_ok, "stream": stream_ok},
                "link_state": "UP" if stream_ok else "DOWN",
                "queue_depth": sum(1 for d in all_d if d["status"] == "QUEUED"),
                "in_flight": len(in_flight),
                "flow": "FLOWING" if stream_ok else "STALLED",
                "kill_switch": self.kill_switch_engaged(),
                "oldest_open_hitl_age_s": oldest_hitl,
                "durable_writes": "open" if (plane_ok or not self.require_plane)
                else "fail-closed"}
