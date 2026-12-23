"""The session provider (census §6 provider.py): the dispatch-lifecycle
read models and ProviderService — the route logic extracted from
bridge.py's Handler, behind the 12 census interfaces. PLANE/NATS are
the bound Ledger/Flow adapters; LINK/FLOW are the injected status
providers (I-8/I-9); replay_events and check_write_ceiling are
host callables bound by bind_host (I-11's replay leg, the shared
POST ceiling)."""
import base64
import collections
import hashlib
import hmac
import json
import secrets
import os
import queue
import re
import socket
import ssl
import struct
import threading
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as _xml_escape
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import urllib.request
import urllib.error


from .config import (AEDT, CONTRACT_VERSION, DB_NAME, FLOW_LAGGED_PENDING,
                     HITL_STALE_S, HITL_TIMEOUT_S, IN_FLIGHT_STATES,
                     MAX_EVENT_BYTES, MAX_IN_FLIGHT, MAX_PER_HOUR,
                     MAX_PROMPT_BYTES, MAX_STEER_BYTES, PLUGIN_ID,
                     PROVIDER_ID, ROSTER, RUN, STARTED_AT, TERMINAL_STATES,
                     BRIDGE_VERSION)
from . import events as _events_mod, health as _health_mod
from . import hitl as _hitl_mod, receipts as _receipts_mod, store as _store_mod
from .auth import load_host_exec_secret
from .health import PLANE_STATE
from .events import emit_event
from .hitl import hitl_summary, render_hitl_template
from .ledger import sql_escape
from .receipts import write_audit
from .runtime import _SHUTDOWN, ID_RE, Refusal, log, log_event, now_iso
from .seat_contract import (SEAT_CONTRACT_MISSING, SEAT_CONTRACT_OK,
                            require_seat_contract, seat_contract_check)
from .store import (CACHE, STORE_LOCK, kill_switch_engaged, load_cache,
                    persist_dispatch, sync_payload)
from .xml_hooks import (HOOK_COUNTERS, XML_HOOK_VERSION,
                        PromptStructureError, _xattr, _xml_check_representable,
                        _xml_check_value, _xml_field,
                        canonical_prompt_hash, note_hook_refusal,
                        scan_quarantine, structure_prompt,
                        xml_event_envelope)

PLANE = None            # Ledger adapter — bound by bind_host()
NATS = None             # Flow adapter — bound by bind_host()
LINK = None             # link status provider (I-8) — bound by bind_host()
FLOW = None             # flow status provider (I-9) — bound by bind_host()
replay_events = None    # host callable — bound by bind_host()
check_write_ceiling = None  # host callable — bound by bind_host()

_WRITE_COUNTS = {}
_WRITE_LOCK = threading.Lock()


def _server_capabilities():
    """Capabilities the server itself attests for the seat principal
    (F-3): KBRIDGE_SEAT_CAPABILITIES (comma-separated). Caller-
    supplied capabilities are intersected with this set — never
    trusted on their own; unset means no attested capabilities."""
    raw = os.environ.get("KBRIDGE_SEAT_CAPABILITIES", "")
    return {c.strip() for c in raw.split(",") if c.strip()}


def _effective_caps(body):
    claimed = body.get("capabilities") or []
    if not isinstance(claimed, list):
        claimed = []
    return [c for c in claimed if c in _server_capabilities()]


def _claim_token_hash(d, plane=None):
    """SHA-256 of the per-claim secret (F-3), from the record or
    recovered from the seat.claimed ledger event after a restart
    (the dispatches row has no column for it). F-14: never recover a
    hash for an unclaimed dispatch (released claim stays dead).
    plane=None resolves the bound PLANE; instance routes pass
    self._plane() so constructor-injected ledgers are honoured (F-21)."""
    if plane is None:
        plane = PLANE
    if not d.get("claimed_by"):
        return ""
    # F-61: never trust a cached hash — verify against the latest
    # seat.claimed for the CURRENT claimant and no later release.
    try:
        rows = plane.rows(
            "SELECT seq, payload FROM events WHERE dispatch_id='"
            + sql_escape(d["dispatch_id"]) + "' AND event_class='seat.claimed' "
            "ORDER BY seq DESC LIMIT 1")
        if not rows:
            return ""
        _seq, _p = int(rows[0][0]), json.loads(rows[0][1])
        if _p.get("seat_id") != d["claimed_by"]:
            return ""
        _rel = plane.rows(
            "SELECT seq FROM events WHERE dispatch_id='"
            + sql_escape(d["dispatch_id"]) + "' AND event_class='seat.released' "
            f"AND seq > {_seq} ORDER BY seq DESC LIMIT 1")
        if _rel:
            return ""
        h = _p.get("claim_token_hash", "") or ""
        if h and d.get("claim_token_hash") not in ("", h):
            return ""
        if h:
            d["claim_token_hash"] = h
        return h
    except Exception:  # noqa: BLE001
        return ""


def _check_claim_token(d, body, plane=None):
    """F-3: writes need the unguessable per-claim secret issued at
    claim time, not merely knowledge of the (predictable) seat_id."""
    expected = _claim_token_hash(d, plane=plane)
    supplied = str(body.get("claim_token", "")).strip()
    if not expected or not supplied or not hmac.compare_digest(
            hashlib.sha256(supplied.encode()).hexdigest(), expected):
        raise Refusal("GATE_REFUSAL",
                      "a valid claim_token for the claiming seat is "
                      "required")


def _issue_claim(d, seat_id, plane=None):
    """Transition to CLAIMED and mint the per-claim secret (F-3).
    Returns the plaintext token exactly once (the claim response);
    only its hash is stored, on the record and the ledger event.
    F-22: emit seat.claimed (the only durable copy of the hash)
    BEFORE the CLAIMED transition persists — if the emit fails the
    dispatch stays QUEUED, no token is returned, and the claim is
    retryable instead of permanently stranded CLAIMED."""
    token = secrets.token_urlsafe(32)
    token_hash = hashlib.sha256(token.encode()).hexdigest()
    emit_event(d["dispatch_id"], "seat.claimed", seat_id,
               {"seat_id": seat_id, "claim_token_hash": token_hash},
               plane=plane)
    transition(d, status="CLAIMED", stage="claimed", claimed_by=seat_id,
               claim_token_hash=token_hash, plane=plane)
    return token

def session_context(dispatch_id, plane=None):
    """Every structured prompt of a session, in order (features
    7/23): the dispatch's prompt_xml, steering text_xmls, HITL
    question_xmls and answer_xmls, read from the event ledger."""
    if plane is None:
        plane = PLANE
    # F-82: filter to prompt kinds in SQL BEFORE the LIMIT, or
    # prompts after the 500th event overall vanish from context.
    rows = plane.rows(
        "SELECT seq, event_class, payload FROM events "
        f"WHERE dispatch_id='{sql_escape(dispatch_id)}' "
        "AND event_class IN ('dispatch.intent','steering.intent',"
        "'hitl.question','hitl.answer') ORDER BY seq ASC LIMIT 500")
    kinds = {"dispatch.intent": ("dispatch", "prompt_xml"),
             "steering.intent": ("steering", "text_xml"),
             "hitl.question": ("hitl-question", "question_xml"),
             "hitl.answer": ("hitl-answer", "answer_xml")}
    out = []
    for seq, cls, payload_s in rows:
        if cls not in kinds:
            continue
        kind, key = kinds[cls]
        try:
            p = json.loads(payload_s)
        except ValueError:
            continue
        if p.get(key):
            out.append({"kind": kind, "seq": int(seq), "xml": p[key]})
    return out


def dispatch_stats(dispatch_id, d, plane=None):
    """Terminal statistics (feature 26), computed from the ledger:
    event counts by class and wall-clock duration."""
    if plane is None:
        plane = PLANE
    rows = plane.rows(
        "SELECT event_class, count(*) FROM events "
        f"WHERE dispatch_id='{sql_escape(dispatch_id)}' GROUP BY event_class")
    counts = {r[0]: int(r[1]) for r in rows}
    duration = None
    try:
        duration = int(time.time()
                       - datetime.fromisoformat(d["created_at"]).timestamp())
    except (ValueError, TypeError, KeyError):
        pass
    return {"events": sum(counts.values()),
            "tool_calls": counts.get("tool_call", 0),
            "steerings": counts.get("steering.intent", 0),
            "hitl_questions": counts.get("hitl.question", 0),
            "hitl_answers": counts.get("hitl.answer", 0),
            "duration_s": duration}


def _dispatch_meta(d, plane=None):
    """(priority, required_capabilities) for a dispatch record: from
    the record when present, else read back from the intent event
    (the record is rebuilt from the dispatches table on boot, which
    does not carry them) and cached on the record."""
    if "priority" in d and "required_capabilities" in d:
        return d.get("priority") or "normal", \
            d.get("required_capabilities") or []
    # F-4: fail closed — an errored/empty lookup must NOT cache
    # ("normal", []), which would let an incapable seat claim a
    # capability-gated dispatch. Refuse until meta is readable;
    # cache only a successfully read intent payload.
    if plane is None:
        plane = PLANE
    if plane is None:
        # F-52: an unbound plane is a total outage, not an unreadable
        # intent — say so plainly instead of an AttributeError
        # laundered into a generic meta failure.
        raise Refusal("UPSTREAM_ERROR",
                      "ledger plane is not bound (fail-closed); "
                      "refusing claim", 503)
    try:
        rows = plane.rows(
            "SELECT payload FROM events WHERE dispatch_id='"
            + sql_escape(d["dispatch_id"])
            + "' AND event_class='dispatch.intent' "
              "ORDER BY seq ASC LIMIT 1")
        p = json.loads(rows[0][0]) if rows else None
    except Exception as e:  # noqa: BLE001
        raise Refusal("UPSTREAM_ERROR",
                      f"dispatch meta unreadable (fail-closed): {e}",
                      503)
    if p is None:
        raise Refusal("UPSTREAM_ERROR",
                      "dispatch intent unreadable (fail-closed); "
                      "refusing claim", 503)
    priority = p.get("priority") or "normal"
    caps = p.get("required_capabilities") or []
    if not isinstance(caps, list):
        caps = []
    d["priority"], d["required_capabilities"] = priority, caps
    return priority, caps


def _dispatch_fulfilment(d, plane=None):
    """Fulfilment surface for a dispatch (SEAT-CONTRACT §8): from the
    record when present, else from the dispatch.intent payload
    (tool_surface='kanbanos' => fulfilment='kanbanos-session')."""
    if d.get("fulfilment"):
        return d["fulfilment"]
    if d.get("tool_surface") == "kanbanos":
        return "kanbanos-session"
    if plane is None:
        plane = PLANE
    try:
        # F-20: escape like _dispatch_meta/_claim_token_hash — a
        # crafted dispatch_id (e.g. a DB row load_cache admitted)
        # must not break out of the SQL string literal.
        rows = plane.rows(
            "SELECT payload FROM events WHERE dispatch_id='"
            + sql_escape(d["dispatch_id"])
            + "' AND event_class='dispatch.intent' "
              "ORDER BY seq ASC LIMIT 1")
        if rows:
            p = json.loads(rows[0][0])
            if p.get("fulfilment"):
                d["fulfilment"] = p["fulfilment"]
                return p["fulfilment"]
            if p.get("tool_surface") == "kanbanos":
                d["fulfilment"] = "kanbanos-session"
                return "kanbanos-session"
    except Exception:  # noqa: BLE001
        pass
    return ""


def in_flight_count():
    return sum(1 for d in CACHE.values() if d["status"] in IN_FLIGHT_STATES)


def hourly_count():
    cutoff = datetime.now(AEDT) - timedelta(hours=1)
    n = 0
    for d in CACHE.values():
        try:
            created = datetime.fromisoformat(d["created_at"])
        except (ValueError, TypeError):
            continue
        if created >= cutoff:
            n += 1
    return n


def transition(d, status=None, stage=None, plane=None, nats=None, **fields):
    # F-30: emit job.stage BEFORE persisting; on any failure restore
    # the in-memory record so a persisted-but-errored state change
    # (or an errored-but-persisted one) is never left behind.
    _old = dict(d)
    if status:
        d["status"] = status
    if stage:
        d["stage"] = stage
    d.update(fields)
    d["version"] = int(_old["version"]) + 1
    d["updated_at"] = now_iso()
    try:
        # F-61: persist first so CACHE/row/ledger never disagree for
        # a reclaim racing the emit; roll back both on emit failure.
        persist_dispatch(d, plane=plane)
        emit_event(d["dispatch_id"], "job.stage", "bridge",
                   {"status": d["status"], "stage": d["stage"],
                    "version": d["version"]}, plane=plane, nats=nats)
    except Exception:
        d.clear()
        d.update(_old)
        try:
            persist_dispatch(d, plane=plane)
        except Exception:  # noqa: BLE001
            pass
        raise
    return d



class ProviderService:
    """The session-provider route logic (census §6 provider.py).

    Owns the dispatch lifecycle routes and returns (status, obj) —
    no HTTP types (I-12). Replaces the bare-Handler shim (R-8): the
    HTTP shell and the link both call handle_post on an instance of
    this class. GET routes that answer through a responder get one
    bound at construction (the Handler passes itself); POST routes
    never touch the responder.

    Host legs arrive through the constructor (the Ledger/Flow
    adapters) and through bind_host's module injection (LINK, FLOW,
    replay_events) — the census's injected status providers (R-3).
    """

    def __init__(self, responder=None, ledger=None, flow=None,
                 link=None, flow_tracker=None, replay_events_fn=None,
                 check_write_ceiling_fn=None):
        self.ledger = ledger
        self.flow = flow
        self.link = link
        self.flow_tracker = flow_tracker
        self._replay_events = replay_events_fn
        self._check_write_ceiling = check_write_ceiling_fn
        # F-47: constructor adapters stay instance-local — mutating
        # the module PLANE/NATS globals here made a second instance
        # silently rebind the first instance's emit/persist legs.
        # handle_post publishes them per-call via _events_mod
        # contextvars; bind_host globals remain the legacy fallback.
        if responder is not None:
            self._send_json = responder._send_json
            self._send_xml = responder._send_xml

    def _plane(self):
        return self.ledger if self.ledger is not None else PLANE

    def _nats(self):
        return self.flow if self.flow is not None else NATS

    def _emit(self, dispatch_id, cls, author, payload):
        return emit_event(dispatch_id, cls, author, payload,
                          plane=self._plane(), nats=self._nats())

    def _link(self):
        return self.link if self.link is not None else LINK

    def _flow(self):
        return self.flow_tracker if self.flow_tracker is not None else FLOW

    def _scopes(self):
        """Per-principal route scopes (scope audit, programme addition):
        the authorisation
        surface, readable by the operator, with the refusal count."""
        refusals = None
        try:
            rows = self._plane().rows(
                "SELECT count(*) FROM receipts WHERE outcome='refused'")
            refusals = int(rows[0][0])
        except Exception:  # noqa: BLE001
            pass
        self._send_json(200, {
            "principals": {
                "kanbanos": {
                    "routes": ["POST /dispatch", "POST /dispatch/<id>/steer",
                               "POST /dispatch/<id>/hitl/<hid>/answer",
                               "GET /sync", "GET /dispatch/<id>",
                               "GET /dispatch/<id>/events", "GET /health",
                               "GET /metrics", "GET /provider",
                               "GET /link"],
                    "denied": ["POST /sync/conflict (operator only)",
                               "POST /flow/* (operator only)",
                               "POST /dispatch/*/claim (seat only)"]},
                "operator": {
                    "routes": ["every route, incl. POST /sync/conflict, "
                               "POST /flow/pause, POST /flow/resume, "
                               "POST /link/*, GET /security/scopes, "
                               "GET /health/history"]},
                "claude-seat": {
                    "routes": ["POST /dispatch/<id>/claim",
                               "POST /dispatch/claim-next",
                               "POST /dispatch/<id>/events",
                               "POST /dispatch/<id>/hitl",
                               "POST /dispatch/<id>/complete",
                               "GET /dispatch/<id> (own claims)"]}},
            "gate_refusals_total": refusals, "ts": now_iso()})


    def _provider(self):
        self._send_json(200, {
            "provider_id": PROVIDER_ID, "kind": "session",
            "async": True, "semantics": "store-and-forward",
            "note": "Whole Muse sessions on the Muse app token pool. "
                    "Dispatch is asynchronous: queued, claimed by a Muse "
                    "seat, executed, streamed back. No synchronous "
                    "chat-completions endpoint exists for the app pool.",
            "contract_version": CONTRACT_VERSION,
            "streaming": {
                "inbound": "every session prompt — dispatch, steering, "
                           "HITL answer — is restructured by the "
                           "bridge's XML hook into a tagged document "
                           "carried beside the verbatim prose "
                           "(prompt_xml / text_xml / answer_xml)",
                "outbound": "every event payload carries a "
                            "bridge-generated `xml` envelope for "
                            "mechanical parsing",
                "hook_version": XML_HOOK_VERSION,
                "counters": {k: dict(v) for k, v in HOOK_COUNTERS.items()},
                "fail_closed": True},
            "seat_contract": {"ok": seat_contract_check()[0],
                              "missing_verbs": seat_contract_check()[1]},
            "roster": ROSTER,
            "bounds": {"max_in_flight": MAX_IN_FLIGHT,
                       "max_per_hour": MAX_PER_HOUR,
                       "kill_switch": "run/DISPATCH.PAUSED",
                       "kill_switch_engaged": kill_switch_engaged()},
            "auth": "tailnet + bridge token (no API key)",
            "transport": {"mode": "reverse-dial",
                          "endpoint": (self._link().endpoint()
                                       if callable(getattr(
                                           self._link(), "endpoint", None))
                                       else None),
                          "link_state": getattr(self._link(), "state", None) if self._link() else None,
                          "note": "The bridge dials OUT to the KanbanOS "
                                  "endpoint on the Mac (Ove 2026-12-21 03:17): "
                                  "this VM's Tailscale client is outbound-"
                                  "only and cannot Serve. Frames queue on "
                                  "the bridge plane while the link is down "
                                  "and flush in order when it rises."},
            "health": "READY" if all(PLANE_STATE[k] for k in ("nats", "databend")) else "DEGRADED"})


    def _get_dispatch(self, dispatch_id):
        d = self._dispatch_or_404(dispatch_id)
        rows = self._plane().rows(
            "SELECT hitl_id, question, status, asked_at FROM hitl "
            f"WHERE dispatch_id='{sql_escape(dispatch_id)}' AND status='OPEN'")
        out = dict(d)
        out["version"] = int(out["version"])
        open_hitl = []
        for r in rows:
            try:
                age = int(time.time()
                          - datetime.fromisoformat(r[3]).timestamp())
            except (ValueError, TypeError):
                age = None
            open_hitl.append({
                "hitl_id": r[0], "question": r[1], "age_s": age,
                "stale": bool(age is not None and HITL_STALE_S
                              and age > HITL_STALE_S)})
        out["open_hitl"] = open_hitl
        self._send_json(200, out)


    def _get_events(self, dispatch_id, after, limit, cls=None,
                    fmt="json"):
        self._dispatch_or_404(dispatch_id)
        clause = f" AND event_class='{sql_escape(cls)}'" if cls else ""
        rows = self._plane().rows(
            "SELECT seq, event_class, author, payload, ts FROM events "
            f"WHERE dispatch_id='{sql_escape(dispatch_id)}' AND seq > {int(after)}"
            f"{clause} "
            f"ORDER BY seq ASC LIMIT {int(limit)}")
        events = [{"seq": int(r[0]), "class": r[1], "author": r[2],
                   "payload": json.loads(r[3]), "ts": r[4]} for r in rows]
        if fmt == "xml":
            parts = [f'<events dispatch_id="{_xattr(dispatch_id)}" '
                     f'count="{len(events)}">']
            for e in events:
                fields = "".join(
                    _xml_field(k, e["payload"][k])
                    for k in sorted(e["payload"], key=str)
                    if k != "xml")
                parts.append(
                    f'<event seq="{e["seq"]}" '
                    f'class="{_xattr(e["class"])}" '
                    f'author="{_xattr(e["author"])}" '
                    f'ts="{_xattr(e["ts"])}">{fields}</event>')
            parts.append("</events>")
            return self._send_xml(200, "".join(parts))
        last = events[-1]["seq"] if events else int(after)
        self._send_json(200, {"dispatch_id": dispatch_id, "events": events,
                              "last_seq": last})


    def _create_dispatch(self, principal, body):
        if _SHUTDOWN.is_set():
            raise Refusal("UPSTREAM_ERROR",
                          "bridge is draining for shutdown (feature 50)",
                          503)
        if principal not in ("kanbanos", "operator"):
            raise Refusal("GATE_REFUSAL",
                          f"principal {principal} may not dispatch")
        cv = str(body.get("contract_version", ""))
        if not cv.startswith("1."):
            raise Refusal("VERSION_MISMATCH",
                          f"contract_version {cv or '(absent)'} has no common "
                          f"major with bridge contract {CONTRACT_VERSION}")
        if body.get("tool") != "session.dispatch":
            raise Refusal("UPSTREAM_ERROR",
                          "tool must be 'session.dispatch'", 400)
        args = body.get("arguments") or {}
        prompt = str(args.get("prompt", "")).strip()
        if not prompt:
            raise Refusal("UPSTREAM_ERROR", "arguments.prompt is required", 400)
        if len(prompt.encode("utf-8", "surrogatepass")) > MAX_PROMPT_BYTES:
            raise Refusal(
                "PAYLOAD_TOO_LARGE",
                f"prompt is {len(prompt.encode('utf-8', 'surrogatepass'))} bytes over the "
                f"{MAX_PROMPT_BYTES}-byte ceiling", 413)
        tier = str(args.get("tier", "ember")).lower()
        if tier not in {r["tier"] for r in ROSTER}:
            raise Refusal("UPSTREAM_ERROR", f"unknown tier: {tier}", 400)
        reason = str(args.get("reason", "")).strip()
        if tier == "wonder" and not reason:
            raise Refusal("GATE_REFUSAL",
                          "wonder is escalation-only: the dispatch must name "
                          "its reason (OWNERSHIP governance)")
        correlation = str(body.get("correlation_id", "")).strip() \
            or "corr-" + uuid.uuid4().hex[:12]
        idem = str(body.get("idempotency_key", "")).strip()
        with STORE_LOCK:
            if idem:
                for d in CACHE.values():
                    if d["idempotency_key"] == idem:
                        return 200, {"outcome": "ok", "duplicate_suppressed": True,
                                     "dispatch_id": d["dispatch_id"],
                                     "status": d["status"],
                                     "correlation_id": d["correlation_id"]}
            if kill_switch_engaged():
                raise Refusal("GATE_REFUSAL",
                              "dispatch kill switch engaged (run/DISPATCH.PAUSED)")
            _depth = getattr(self._link(), "_depth", 0) if self._link() else 0
            if _depth > FLOW_LAGGED_PENDING:
                raise Refusal(
                    "FLOW_LAGGED",
                    f"event flow lagged: {_depth} events pending "
                    f"over the {FLOW_LAGGED_PENDING} threshold; "
                    f"dispatch refused until the flow drains", 503)
            if in_flight_count() >= MAX_IN_FLIGHT:
                raise Refusal("GATE_REFUSAL",
                              f"in-flight bound reached ({MAX_IN_FLIGHT})")
            if hourly_count() >= MAX_PER_HOUR:
                raise Refusal("GATE_REFUSAL",
                              f"hourly dispatch bound reached ({MAX_PER_HOUR})")
            title = str(args.get("title", ""))[:200]
            board_ref = str(args.get("board_ref", ""))[:200]
            priority = str(args.get("priority", "normal")).lower()
            priority = {"expedite": "high", "background": "low"}.get(
                priority, priority)
            if priority not in ("high", "normal", "low"):
                raise Refusal("UPSTREAM_ERROR",
                              f"unknown priority: {priority}", 400)
            req_caps = args.get("required_capabilities") or []
            if not isinstance(req_caps, list) or not all(
                    isinstance(c, str) for c in req_caps):
                raise Refusal(
                    "UPSTREAM_ERROR",
                    "required_capabilities must be a list of strings", 400)
            quarantine = scan_quarantine(prompt)
            # Fulfilment clause (SEAT-CONTRACT §8, F-2): a dispatch
            # accepted with tool_surface='kanbanos' is recorded
            # fulfilment='kanbanos-session' and never offered to a seat.
            tool_surface = str(args.get("tool_surface")
                               or body.get("tool_surface") or "").strip()
            fulfilment = ("kanbanos-session"
                          if tool_surface == "kanbanos" else "")
            # F-13: neither field is structure_prompt metadata, so
            # validate XML-representability BEFORE persisting —
            # else emit_event(dispatch.intent) fails uncaught and
            # leaves a permanently QUEUED poisoned dispatch.
            try:
                for _c in req_caps:
                    _xml_check_representable(
                        _c, "required_capabilities")
                if tool_surface:
                    _xml_check_representable(tool_surface, "tool_surface")
            except PromptStructureError as e:
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"dispatch field refused by the XML hook: {e}", 400)
            dispatch_id = "dsp-" + uuid.uuid4().hex[:12]
            # Inbound XML hook: the prompt is restructured BEFORE the
            # dispatch exists. An unstructurable prompt is refused
            # here and creates nothing — the §5.4 receipt written by
            # the POST path is its only record (fail-closed).
            try:
                prompt_xml = structure_prompt("dispatch", prompt, {
                    "dispatch_id": dispatch_id,
                    "correlation_id": correlation, "tier": tier,
                    "caller": principal, "title": title,
                    "reason": reason, "board_ref": board_ref},
                    parts=args.get("parts"),
                    attachments=args.get("attachments"),
                    quarantine=quarantine)
            except PromptStructureError as e:
                note_hook_refusal("dispatch")
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"prompt refused by the XML structuring hook: {e}",
                    400)
            ts = now_iso()
            d = {"dispatch_id": dispatch_id,
                 "correlation_id": correlation, "idempotency_key": idem,
                 "caller": principal, "title": title,
                 "tier": tier, "reason": reason,
                 "board_ref": board_ref,
                 "status": "QUEUED", "stage": "queued", "claimed_by": "",
                 "version": 1, "created_at": ts, "updated_at": ts,
                 "completed_at": "", "summary": "",
                 "priority": priority, "required_capabilities": req_caps,
                 "tool_surface": tool_surface, "fulfilment": fulfilment}
            # The prompt is work content, not a bridge record field: it rides
            # the dispatch event payload to the claiming seat, never a receipt.
            # F-38: hash and build the intent payload BEFORE persisting,
            # and emit both events before persist_dispatch — a failure
            # in canonical_prompt_hash (e.g. lxml unavailable) or either
            # emit must leave no QUEUED row that a duplicate_suppressed
            # retry would return without an intent event.
            try:
                _phash = canonical_prompt_hash(prompt_xml)
            except Exception as e:  # noqa: BLE001
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"prompt hash unavailable (fail-closed): {e}", 503)
            intent_payload = {
                "prompt": prompt, "prompt_xml": prompt_xml,
                "prompt_sha256": _phash,
                "structure_hash": _phash,
                "tier": tier, "reason": reason,
                "title": d["title"], "board_ref": d["board_ref"],
                "correlation_id": correlation, "priority": priority,
                "required_capabilities": req_caps}
            if tool_surface:
                intent_payload["tool_surface"] = tool_surface
            if fulfilment:
                intent_payload["fulfilment"] = fulfilment
            if quarantine:
                intent_payload["quarantine"] = {
                    "flagged": True, "patterns": quarantine}
            self._emit(d["dispatch_id"], "job.stage", "bridge",
                       {"status": "QUEUED", "stage": "queued", "version": 1})
            self._emit(d["dispatch_id"], "dispatch.intent", principal,
                       intent_payload)
            persist_dispatch(d, plane=self._plane())
        return 202, {"outcome": "ok", "dispatch_id": d["dispatch_id"],
                     "status": "QUEUED", "stage": "queued",
                     "priority": priority,
                     "correlation_id": correlation,
                     "note": "async store-and-forward: poll GET /dispatch/<id> "
                             "or subscribe to its events; a caller deadline "
                             "reports stage state and never kills the session "
                             "(CONTRACT §12)"}


    def _claim(self, dispatch_id, principal, body):
        require_seat_contract()
        if principal != "claude-seat":
            raise Refusal("GATE_REFUSAL", "only the seat principal may claim")
        seat_id = str(body.get("seat_id", "")).strip()
        if not seat_id or not ID_RE.match(seat_id):
            raise Refusal("UPSTREAM_ERROR", "seat_id required", 400)
        with STORE_LOCK:
            d = self._dispatch_or_404(dispatch_id)
            if kill_switch_engaged():
                raise Refusal("GATE_REFUSAL",
                              "dispatch kill switch engaged (run/DISPATCH.PAUSED)")
            if d["status"] != "QUEUED":
                raise Refusal("GATE_REFUSAL",
                              f"dispatch not claimable: status {d['status']} "
                              f"(claimed_by {d['claimed_by'] or 'none'})")
            if _dispatch_fulfilment(d, plane=self._plane()) == "kanbanos-session":
                raise Refusal("GATE_REFUSAL",
                              "dispatch fulfilment=kanbanos-session is "
                              "never offered to a Muse seat (SEAT-CONTRACT §8)")
            _prio, req_caps = _dispatch_meta(d, plane=self._plane())
            caps = _effective_caps(body)
            missing = [c for c in req_caps if c not in caps]
            if missing:
                raise Refusal(
                    "CAPABILITY_MISMATCH",
                    f"seat lacks required capabilities: "
                    f"{', '.join(missing)}", 403)
            token = _issue_claim(d, seat_id, plane=self._plane())
        return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                     "status": "CLAIMED", "claimed_by": seat_id,
                     "claim_token": token,
                     "context_prompts": session_context(
                         dispatch_id, plane=self._plane())}


    def _claim_next(self, principal, body):
        require_seat_contract()
        """Claim the highest-priority claimable dispatch (feature
        28): high before normal before low, oldest first
        inside a class, capability-gated seats skipped (capability
        gate: programme addition).
        Check-and-set is atomic under STORE_LOCK (feature 25)."""
        if principal != "claude-seat":
            raise Refusal("GATE_REFUSAL", "only the seat principal may claim")
        seat_id = str(body.get("seat_id", "")).strip()
        if not seat_id or not ID_RE.match(seat_id):
            raise Refusal("UPSTREAM_ERROR", "seat_id required", 400)
        caps = _effective_caps(body)
        rank = {"high": 0, "normal": 1, "low": 2}
        with STORE_LOCK:
            if kill_switch_engaged():
                raise Refusal(
                    "GATE_REFUSAL",
                    "dispatch kill switch engaged (run/DISPATCH.PAUSED)")
            queued = [d for d in CACHE.values()
                      if d["status"] == "QUEUED"
                      and _dispatch_fulfilment(
                          d, plane=self._plane()) != "kanbanos-session"]
            # F-15: skip candidates whose meta is unreadable
            # (fail-closed still applies to _claim for that one
            # dispatch) instead of aborting the whole claim-next.
            _scored = []
            _meta_failed = False
            for _d in queued:
                try:
                    _queued_meta = _dispatch_meta(_d, plane=self._plane())
                except Refusal:
                    _meta_failed = True
                    continue
                _scored.append((rank.get(_queued_meta[0], 1),
                                _d["created_at"], _d, _queued_meta))
            _scored.sort(key=lambda t: (t[0], t[1]))
            queued = [t[2] for t in _scored]
            _meta_by_id = {t[2]["dispatch_id"]: t[3] for t in _scored}
            for d in queued:
                _prio, req_caps = _meta_by_id[d["dispatch_id"]]
                if all(c in caps for c in req_caps):
                    token = _issue_claim(d, seat_id, plane=self._plane())
                    return 200, {"outcome": "ok",
                                 "dispatch_id": d["dispatch_id"],
                                 "status": "CLAIMED", "claimed_by": seat_id,
                                 "claim_token": token,
                                 "priority": _prio,
                                 "context_prompts": session_context(
                                     d["dispatch_id"], plane=self._plane())}
            if queued and _meta_failed and not _scored:
                # F-52: every candidate's meta was unreadable — a
                # plane outage, not an empty queue. Report 503, not
                # a misleading 409 no-claimable.
                raise Refusal(
                    "UPSTREAM_ERROR",
                    "ledger plane unreadable (fail-closed); dispatch "
                    "meta unavailable", 503)
            raise Refusal(
                "GATE_REFUSAL",
                "no claimable dispatch (queue empty or capabilities "
                "unmatched)", 409)


    def _release(self, dispatch_id, principal, body):
        """Release a claim (feature 24): the dispatch returns to
        QUEUED and another seat may claim it with full context.
        Only the claiming seat may release its own claim."""
        if principal != "claude-seat":
            raise Refusal("GATE_REFUSAL", "only the seat principal "
                          "may release")
        with STORE_LOCK:
            d = self._dispatch_or_404(dispatch_id)
            seat_id = str(body.get("seat_id", "")).strip()
            if not seat_id or seat_id != d["claimed_by"]:
                raise Refusal("GATE_REFUSAL",
                              "only the claiming seat may release")
            _check_claim_token(d, body, plane=self._plane())
            if d["status"] in TERMINAL_STATES:
                raise Refusal("GATE_REFUSAL",
                              f"dispatch is terminal ({d['status']})")
            if d["status"] == "QUEUED":
                raise Refusal("GATE_REFUSAL", "dispatch is not claimed")
            transition(d, status="QUEUED", stage="released",
                       claimed_by="", claim_token_hash="",
                       plane=self._plane())
            self._emit(dispatch_id, "seat.released", seat_id,
                       {"reason": str(body.get("reason", ""))[:200]})
        return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                     "status": "QUEUED"}


    def _require_claimant(self, dispatch_id, principal, body):
        if principal != "claude-seat":
            raise Refusal("GATE_REFUSAL", "seat principal required")
        d = self._dispatch_or_404(dispatch_id)
        seat_id = str(body.get("seat_id", "")).strip()
        if not seat_id or seat_id != d["claimed_by"]:
            raise Refusal("GATE_REFUSAL",
                          "only the claiming seat may write to this dispatch")
        _check_claim_token(d, body, plane=self._plane())
        if d["status"] in TERMINAL_STATES:
            raise Refusal("GATE_REFUSAL",
                          f"dispatch is terminal ({d['status']})")
        return d


    def _append_event(self, dispatch_id, principal, body):
        require_seat_contract()
        with STORE_LOCK:
            d = self._require_claimant(dispatch_id, principal, body)
            cls = str(body.get("class", "")).strip()
            if cls not in ("session.event", "tool_call", "job.stage",
                           "session.heartbeat"):
                raise Refusal("UPSTREAM_ERROR",
                              f"class must be a session event class, got {cls}", 400)
            payload = body.get("payload") or {}
            if not isinstance(payload, dict):
                raise Refusal("UPSTREAM_ERROR", "payload must be an object", 400)
            if len(json.dumps(payload).encode()) > MAX_EVENT_BYTES:
                raise Refusal(
                    "PAYLOAD_TOO_LARGE",
                    f"event payload over the {MAX_EVENT_BYTES}-byte "
                    f"ceiling", 413)
            if cls == "tool_call":
                # F-1: tool_call pairs are authored only by the
                # execution path. Require host_exec provenance both
                # at the top level (seat.py never sets it) and in the
                # payload, with the started/finished shape host_exec
                # emits; a seat posting by hand via seat.py cannot
                # satisfy this by construction of the sanctioned tools.
                hex64 = re.compile(r"^[0-9a-f]{64}$")
                phase = payload.get("phase")
                shape_ok = (
                    payload.get("via") == "host_exec"
                    and body.get("via") == "host_exec"
                    and isinstance(payload.get("tool"), str)
                    and bool(payload.get("tool"))
                    and ((phase == "started"
                          and isinstance(payload.get("argc"), int)
                          and not isinstance(payload.get("argc"), bool)
                          and bool(hex64.match(
                              str(payload.get("argv_sha256", "")))))
                         or (phase == "finished"
                             and isinstance(payload.get("exit_code"), int)
                             and not isinstance(payload.get("exit_code"), bool)
                             and isinstance(payload.get("duration_ms"), int)
                             and not isinstance(payload.get("duration_ms"), bool)
                             and payload.get("duration_ms", -1) >= 0
                             and bool(hex64.match(
                                 str(payload.get("stdout_sha256", "")))))))
                if not shape_ok:
                    raise Refusal(
                        "GATE_REFUSAL",
                        "tool_call events are authored only by "
                        "host_exec (via=host_exec, started/finished "
                        "shape); seats may not forge them", 403)
                # F-2: provenance is an HMAC with the wrapper-held
                # secret over the pair's own fields — the public
                # via= strings alone never suffice.
                secret = load_host_exec_secret()
                if phase == "started":
                    canon = (f"{dispatch_id}|{d['claimed_by']}|started|"
                             f"{payload.get('tool')}|{payload.get('argc')}|"
                             f"{payload.get('argv_sha256')}")
                else:
                    canon = (f"{dispatch_id}|{d['claimed_by']}|finished|"
                             f"{payload.get('tool')}|{payload.get('exit_code')}|"
                             f"{payload.get('duration_ms')}|"
                             f"{payload.get('stdout_sha256')}")
                expected = (hmac.new(secret.encode(), canon.encode(),
                                     hashlib.sha256).hexdigest()
                            if secret else "")
                if not secret or not hmac.compare_digest(
                        str(body.get("host_exec_signature", "")), expected):
                    raise Refusal(
                        "GATE_REFUSAL",
                        "tool_call events require a valid host_exec "
                        "signature (wrapper-held secret); forged pairs "
                        "are refused", 403)
            # F-10: render/validate the envelope BEFORE any state
            # transition, and convert hook errors to Refusal.
            try:
                xml_event_envelope(dispatch_id, cls, d["claimed_by"], 0,
                                   now_iso(), payload)
            except PromptStructureError as e:
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"event payload refused by the XML hook: {e}", 400)
            # F-11: emit the caller's event BEFORE the CLAIMED->RUNNING
            # transition; if emit_event still fails (seq-specific
            # envelope/NATS), no transition has been persisted.
            ev = emit_event(dispatch_id, cls, d["claimed_by"], payload)
            if d["status"] == "CLAIMED":
                transition(d, status="RUNNING", stage="running",
                           plane=self._plane())
        return 201, {"outcome": "ok", "dispatch_id": dispatch_id, **ev}


    def _steer(self, dispatch_id, principal, body):
        if principal not in ("kanbanos", "operator"):
            raise Refusal("GATE_REFUSAL",
                          "steering arrives from the host face or the operator")
        text = str(body.get("text", "")).strip()
        if not text:
            raise Refusal("UPSTREAM_ERROR", "text is required", 400)
        if len(text.encode("utf-8", "surrogatepass")) > MAX_STEER_BYTES:
            raise Refusal(
                "PAYLOAD_TOO_LARGE",
                f"steering text is {len(text.encode('utf-8', 'surrogatepass'))} bytes over "
                f"the {MAX_STEER_BYTES}-byte ceiling", 413)
        with STORE_LOCK:
            d = self._dispatch_or_404(dispatch_id)
            if d["status"] in TERMINAL_STATES:
                raise Refusal("GATE_REFUSAL",
                              f"dispatch is terminal ({d['status']})")
            # Inbound XML hook: steering is a session prompt too
            # (owner, 2026-12-22 19:52). Unstructurable text is
            # refused and appends no event.
            try:
                text_xml = structure_prompt("steering", text, {
                    "dispatch_id": dispatch_id, "author": principal})
            except PromptStructureError as e:
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"steering text refused by the XML structuring "
                    f"hook: {e}", 400)
            ev = emit_event(dispatch_id, "steering.intent", principal,
                            {"text": text, "text_xml": text_xml})
            write_audit(principal, "steer", dispatch_id, plane=self._plane())
        return 201, {"outcome": "ok", "dispatch_id": dispatch_id, **ev,
                     "note": "recorded as a bridge intent; the owning seat "
                             "applies or refuses it (OWNERSHIP L2)"}


    def _hitl_raise(self, dispatch_id, principal, body):
        require_seat_contract()
        with STORE_LOCK:
            d = self._require_claimant(dispatch_id, principal, body)
            question = str(body.get("question", "")).strip()
            template = str(body.get("template", "")).strip()
            if template:
                question = render_hitl_template(
                    template, body.get("params") or {})
            questions = body.get("questions") or None
            if questions:
                if not isinstance(questions, list) or not all(
                        isinstance(q, dict) and q.get("id")
                        and isinstance(q.get("text"), str)
                        for q in questions):
                    raise Refusal(
                        "UPSTREAM_ERROR",
                        "questions must be a list of {id, text} objects",
                        400)
                if not question:
                    question = str(questions[0]["text"])
            if not question:
                raise Refusal("UPSTREAM_ERROR", "question is required", 400)
            if len(question.encode("utf-8", "surrogatepass")) > MAX_STEER_BYTES:  # F-11/F-81
                raise Refusal(
                    "PAYLOAD_TOO_LARGE",
                    f"hitl question over the {MAX_STEER_BYTES}-byte "
                    f"ceiling", 413)
            # F-16: validate EVERY question (id/text) plus options/
            # default before any INSERT/transition — emit_event
            # would otherwise fail after the OPEN row is persisted.
            for _q in (questions or []):
                if len(str(_q["text"]).encode("utf-8", "surrogatepass")) > MAX_STEER_BYTES:
                    raise Refusal(
                        "PAYLOAD_TOO_LARGE",
                        f"hitl question over the {MAX_STEER_BYTES}-byte "
                        f"ceiling", 413)
            try:
                _xml_check_value(
                    {"questions": questions, "options": body.get("options"),
                     "default": body.get("default"),
                     "template": template or None}, "hitl.question")
            except PromptStructureError as e:
                note_hook_refusal("hitl-question")
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"question refused by the XML structuring hook: {e}",
                    400)
            # Dedupe (feature 30): identical question text already
            # OPEN on this dispatch returns the existing hitl_id.
            dup = self._plane().rows(
                "SELECT hitl_id FROM hitl WHERE dispatch_id="
                f"'{dispatch_id}' AND status='OPEN' AND question="
                f"'{sql_escape(question)}' LIMIT 1")
            if dup:
                return 200, {"outcome": "parked",
                             "dispatch_id": dispatch_id,
                             "hitl_id": dup[0][0],
                             "deduplicated": True,
                             "error_code": "PARKED_HITL",
                             "detail": "identical question already open "
                                       "(feature 30 dedupe)"}
            hitl_id = "hitl-" + uuid.uuid4().hex[:12]
            try:
                question_xml = structure_prompt(
                    "hitl-question", question,
                    {"dispatch_id": dispatch_id, "hitl_id": hitl_id})
            except PromptStructureError as e:
                note_hook_refusal("hitl-question")
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"question refused by the XML structuring hook: {e}",
                    400)
            options = body.get("options") or []
            if questions:
                options = {"questions": questions, "options": options}
            # F-37: emit hitl.question BEFORE persisting the OPEN row
            # or the WAITING_HITL transition — a failed emit leaves
            # nothing behind and the raise is retryable, instead of
            # an orphan OPEN row a dedupe retry would return without
            # ever emitting the question.
            ev = emit_event(dispatch_id, "hitl.question", d["claimed_by"],
                            {"hitl_id": hitl_id, "question": question,
                             "question_xml": question_xml,
                             "options": options,
                             "default": body.get("default"),
                             "template": template or None,
                             "questions": questions,
                             "timeout_s": HITL_TIMEOUT_S})
            self._plane().query(
                "INSERT INTO hitl VALUES ("
                f"'{sql_escape(hitl_id)}','{sql_escape(dispatch_id)}','{sql_escape(question)}',"
                f"'{sql_escape(json.dumps(options))}','OPEN','',"
                f"'{now_iso()}','','')", database=DB_NAME)
            try:
                transition(d, status="WAITING_HITL", stage="hitl",
                           plane=self._plane())
            except Exception:
                try:
                    self._plane().query(
                        "DELETE FROM hitl WHERE hitl_id="
                        f"'{sql_escape(hitl_id)}' AND status='OPEN'",
                        database=DB_NAME)
                except Exception as _del_e:  # noqa: BLE001 — F-68: surface it
                    log_event("hitl_compensating_delete_failed",
                              hitl_id=hitl_id, dispatch_id=dispatch_id,
                              error=str(_del_e))
                    raise Refusal(
                        "UPSTREAM_ERROR",
                        "hitl raise failed and compensating delete "
                        "failed; orphan OPEN row may remain "
                        f"({hitl_id}): {_del_e}", 503)
                raise
        return 201, {"outcome": "parked", "dispatch_id": dispatch_id,
                     "hitl_id": hitl_id, "error_code": "PARKED_HITL",
                     "detail": "work parked for a human decision (CONTRACT §9)",
                     "template": template or None,
                     "questions": questions,
                     **ev}


    def _hitl_answer(self, dispatch_id, hitl_id, principal, body):
        if principal not in ("kanbanos", "operator"):
            raise Refusal("GATE_REFUSAL",
                          "HITL answers arrive from the host face or the operator")
        answer = str(body.get("answer", "")).strip()
        answers = body.get("answers") or None
        if not answer and not answers:
            raise Refusal("UPSTREAM_ERROR", "answer is required", 400)
        if len(answer.encode("utf-8", "surrogatepass")) > MAX_STEER_BYTES:  # F-11/F-81
            raise Refusal(
                "PAYLOAD_TOO_LARGE",
                f"hitl answer over the {MAX_STEER_BYTES}-byte ceiling",
                413)
        with STORE_LOCK:
            d = self._dispatch_or_404(dispatch_id)
            rows = self._plane().rows(
                "SELECT status, question, asked_at, options, answer "
                "FROM hitl WHERE hitl_id="
                f"'{sql_escape(hitl_id)}' AND dispatch_id='{sql_escape(dispatch_id)}'")
            if not rows:
                raise Refusal("UPSTREAM_ERROR", f"no such hitl: {hitl_id}", 404)
            if rows[0][0] != "OPEN":
                raise Refusal("GATE_REFUSAL", f"hitl already {rows[0][0]}")
            if HITL_TIMEOUT_S:
                try:
                    asked_ts = datetime.fromisoformat(rows[0][2]).timestamp()
                except (ValueError, TypeError):
                    asked_ts = None
                if asked_ts is not None and \
                        time.time() > asked_ts + HITL_TIMEOUT_S:
                    self._plane().query(
                        "UPDATE hitl SET status='EXPIRED' WHERE hitl_id="
                        f"'{sql_escape(hitl_id)}'", database=DB_NAME)
                    emit_event(dispatch_id, "hitl.expired", "bridge",
                               {"hitl_id": hitl_id,
                                "timeout_s": HITL_TIMEOUT_S})
                    raise Refusal(
                        "HITL_EXPIRED",
                        f"hitl {hitl_id} expired after {HITL_TIMEOUT_S}s; "
                        f"the seat must raise a fresh question", 403)
            stored_options = rows[0][3]
            multi = None
            try:
                parsed_options = json.loads(stored_options or "[]")
                if isinstance(parsed_options, dict) \
                        and parsed_options.get("questions"):
                    multi = parsed_options["questions"]
            except ValueError:
                multi = None
            if multi:
                return self._hitl_answer_multi(
                    d, dispatch_id, hitl_id, principal, body, answers,
                    multi, rows[0][4])
            # Inbound XML hook: a HITL answer is a session prompt
            # too. It is structured BEFORE the answer is recorded —
            # a refusal leaves the question OPEN and unanswered.
            try:
                answer_xml = structure_prompt("hitl-answer", answer, {
                    "dispatch_id": dispatch_id, "hitl_id": hitl_id,
                    "answered_by": principal, "question": rows[0][1]})
            except PromptStructureError as e:
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"HITL answer refused by the XML structuring "
                    f"hook: {e}", 400)
            answered_at = now_iso()
            # F-75: audit BEFORE emit/DB UPDATE — write_audit
            # re-raises, and doing it after ANSWERED stranded the
            # dispatch WAITING_HITL with no retry path.
            write_audit(principal, "hitl_answer", dispatch_id, hitl_id, plane=self._plane())
            # F-12: emit BEFORE DB UPDATE so a failed emit
            # leaves the hitl OPEN and unanswered, retryable.
            ev = emit_event(dispatch_id, "hitl.answer", principal,
                            {"hitl_id": hitl_id, "answer": answer,
                             "answer_xml": answer_xml,
                             "answered_by": principal,
                             "answered_at": answered_at,
                             "answer_sha256": hashlib.sha256(
                                 answer.encode()).hexdigest(),
                             "channel": str(body.get("_channel", "http"))})
            self._plane().query(
                "UPDATE hitl SET status='ANSWERED', "
                f"answer='{sql_escape(answer)}', answered_at='{answered_at}', "
                f"answered_by='{principal}' WHERE hitl_id='{sql_escape(hitl_id)}' "
                "AND status='OPEN'",
                database=DB_NAME)
            if d["status"] == "WAITING_HITL":
                # F-6: resume only when no other OPEN hitl remains
                # on this dispatch (this one is now ANSWERED).
                _open = self._plane().rows(
                    "SELECT count(*) FROM hitl WHERE dispatch_id="
                    f"'{sql_escape(dispatch_id)}' AND status='OPEN'")
                if not _open or int(_open[0][0]) == 0:
                    transition(d, status="RUNNING", stage="hitl-answered",
                               plane=self._plane())
        return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                     "hitl_id": hitl_id, **ev}


    def _hitl_answer_multi(self, d, dispatch_id, hitl_id, principal,
                           body, answers, questions, stored_answer):
        """Multi-question HITL (feature 30): answers arrive per
        question id, in any order, across calls; the hitl completes
        only when every question is answered. Each answer text is
        structured by the XML hook before it is recorded (a refusal
        records nothing). Called under STORE_LOCK."""
        if not isinstance(answers, dict) or not answers:
            raise Refusal(
                "UPSTREAM_ERROR",
                "a multi-question hitl takes an answers object keyed "
                "by question id", 400)
        known = {str(q["id"]) for q in questions}
        unknown = [k for k in answers if k not in known]
        if unknown:
            raise Refusal("UPSTREAM_ERROR",
                          f"unknown question ids: {', '.join(unknown)}",
                          400)
        try:
            merged = json.loads(stored_answer) if stored_answer else {}
            if not isinstance(merged, dict):
                merged = {}
        except ValueError:
            merged = {}
        channel = str(body.get("_channel", "http"))
        # F-4: validate and structure EVERY answer first; emit and
        # persist nothing until the whole call is known-good, so a
        # later empty/refused answer cannot strand partial events
        # on the stream with no merged row behind them.
        pending = []
        for qid, text in answers.items():
            text = str(text).strip()
            if not text:
                raise Refusal("UPSTREAM_ERROR",
                              f"answer for {qid} is empty", 400)
            if len(text.encode("utf-8", "surrogatepass")) > MAX_STEER_BYTES:  # F-11/F-81
                raise Refusal(
                    "PAYLOAD_TOO_LARGE",
                    f"answer for {qid} over the {MAX_STEER_BYTES}-byte "
                    f"ceiling", 413)
            try:
                answer_xml = structure_prompt("hitl-answer", text, {
                    "dispatch_id": dispatch_id, "hitl_id": hitl_id,
                    "answered_by": principal,
                    "question": next(
                        q["text"] for q in questions
                        if str(q["id"]) == qid)})
            except PromptStructureError as e:
                raise Refusal(
                    "UPSTREAM_ERROR",
                    f"HITL answer refused by the XML structuring "
                    f"hook: {e}", 400)
            pending.append((qid, text, answer_xml))
            merged[qid] = text
        complete = all(str(q["id"]) in merged for q in questions)
        answered_at = now_iso()
        # F-23: pre-validate EVERY envelope before the first emit,
        # and dedupe against partials/final already on the stream
        # (a prior attempt may have emitted some before failing) —
        # a retry then re-emits nothing and leaves no orphan
        # partials ahead of the merged UPDATE.
        _payloads = [(qid, {"hitl_id": hitl_id, "question_id": qid,
                             "answer": text, "answer_xml": answer_xml,
                             "answered_by": principal,
                             "answer_sha256": hashlib.sha256(
                                 text.encode()).hexdigest(),
                             "channel": channel})
                     for qid, text, answer_xml in pending]
        _final = {"hitl_id": hitl_id, "answers": merged,
                  "answered_by": principal, "answered_at": answered_at,
                  "channel": channel}
        try:
            for _qid, _pl in _payloads:
                xml_event_envelope(dispatch_id, "hitl.answer.partial",
                                   principal, 0, answered_at, _pl)
            if complete:
                xml_event_envelope(dispatch_id, "hitl.answer", principal,
                                   0, answered_at, _final)
        except PromptStructureError as e:
            raise Refusal(
                "UPSTREAM_ERROR",
                f"HITL answer refused by the XML structuring hook: {e}", 400)
        # F-57: scan by dispatch+class only; match on PARSED JSON —
        # never LIKE on serialized spacing/key order, never swallow.
        _seen = set()
        try:
            for _r in self._plane().rows(
                    "SELECT payload FROM events WHERE dispatch_id='"
                    f"{sql_escape(dispatch_id)}' AND "
                    "event_class='hitl.answer.partial' ORDER BY seq ASC"):
                _p = json.loads(_r[0])
                if _p.get("hitl_id") == hitl_id:
                    _seen.add((_p.get("question_id"), _p.get("answer_sha256")))
        except Refusal:
            raise
        except Exception as _e:  # noqa: BLE001
            raise Refusal("UPSTREAM_ERROR",
                          f"hitl dedupe scan failed (fail-closed): {_e}", 503)
        # F-75: audit BEFORE emit/UPDATE (write_audit re-raises) so
        # an audit failure cannot strand ANSWERED+WAITING_HITL.
        write_audit(principal, "hitl_answer", dispatch_id, hitl_id, plane=self._plane())
        # F-5: emit BEFORE UPDATE: a failed emit/update leaves
        # the hitl OPEN/retryable, never ANSWERED-and-lost.
        ev = {}
        for qid, _pl in _payloads:
            if (qid, _pl["answer_sha256"]) in _seen:
                continue
            ev = emit_event(dispatch_id, "hitl.answer.partial",
                            principal, _pl)
        if complete:
            _found = None
            _merged_snapshot = dict(merged)
            try:
                for _r in self._plane().rows(
                        "SELECT seq, payload, ts FROM events WHERE "
                        f"dispatch_id='{sql_escape(dispatch_id)}' AND "
                        "event_class='hitl.answer' ORDER BY seq DESC"):
                    _p = json.loads(_r[1])
                    if _p.get("hitl_id") == hitl_id \
                            and _p.get("answers") == _merged_snapshot:
                        _found = {"seq": int(_r[0]), "ts": _r[2]}
                        break
            except Exception as _e:  # noqa: BLE001 — F-57 fail-closed
                raise Refusal("UPSTREAM_ERROR",
                              f"hitl final dedupe scan failed: {_e}", 503)
            ev = _found or emit_event(
                dispatch_id, "hitl.answer", principal, _final)
        if complete:
            self._plane().query(
                "UPDATE hitl SET status='ANSWERED', "
                f"answer='{sql_escape(json.dumps(merged))}', "
                f"answered_at='{answered_at}', "
                f"answered_by='{principal}' "
                f"WHERE hitl_id='{sql_escape(hitl_id)}' AND status='OPEN'",
                database=DB_NAME)
        else:
            self._plane().query(
                "UPDATE hitl SET "
                f"answer='{sql_escape(json.dumps(merged))}' "
                f"WHERE hitl_id='{sql_escape(hitl_id)}'",
                database=DB_NAME)
        if complete:
            if d["status"] == "WAITING_HITL":
                # F-6: resume only when no other OPEN hitl remains.
                _open = self._plane().rows(
                    "SELECT count(*) FROM hitl WHERE dispatch_id="
                    f"'{sql_escape(dispatch_id)}' AND status='OPEN'")
                if not _open or int(_open[0][0]) == 0:
                    transition(d, status="RUNNING", stage="hitl-answered",
                               plane=self._plane())
            return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                         "hitl_id": hitl_id, "complete": True, **ev}
        return 200, {"outcome": "partial", "dispatch_id": dispatch_id,
                     "hitl_id": hitl_id, "complete": False,
                     "answered": sorted(merged), **ev}


    def _complete(self, dispatch_id, principal, body):
        require_seat_contract()
        with STORE_LOCK:
            d = self._require_claimant(dispatch_id, principal, body)
            outcome = str(body.get("outcome", "completed")).lower()
            if outcome not in ("completed", "failed"):
                raise Refusal("UPSTREAM_ERROR",
                              "outcome must be completed|failed", 400)
            summary = str(body.get("summary", ""))[:1000]
            summary_xml = body.get("summary_xml")
            summary_xml_s = (str(summary_xml)
                             if summary_xml is not None else None)
            if summary_xml_s is not None:
                if len(summary_xml_s.encode("utf-8", "surrogatepass")) > MAX_PROMPT_BYTES:  # F-11/F-81
                    raise Refusal(
                        "PAYLOAD_TOO_LARGE",
                        f"summary_xml over the {MAX_PROMPT_BYTES}-byte "
                        f"ceiling", 413)
                if re.search(r"<!\s*(DOCTYPE|ENTITY)", summary_xml_s, re.I):
                    raise Refusal(
                        "UPSTREAM_ERROR",
                        "summary_xml must not declare a DTD/entities", 400)
                try:
                    ET.fromstring(summary_xml_s)
                except (ET.ParseError, UnicodeEncodeError, ValueError) as e:
                    raise Refusal(
                        "UPSTREAM_ERROR",
                        f"summary_xml is not well-formed XML: {e}", 400)
            # F-5: emit dispatch.stats FIRST so the stored stats (and
            # the load_cache recovery payload) count that event;
            # stats/summary_xml ride the transition into CACHE.
            stats = dispatch_stats(dispatch_id, d, plane=self._plane())
            # F-40: count the dispatch.stats event itself in the
            # stored stats, and emit exactly the stored stats (plus
            # summary_xml beside them) — no recompute after the emit,
            # so CACHE and the load_cache recovery agree.
            stats = {**stats, "events": stats["events"] + 1}
            emit_event(dispatch_id, "dispatch.stats", d["claimed_by"],
                       {**stats,
                        "summary_xml": summary_xml_s})
            _done = {"stats": stats}
            if summary_xml_s is not None:
                _done["summary_xml"] = summary_xml_s
            transition(d, status=outcome.upper(), stage="done",
                       completed_at=now_iso(), summary=summary,
                       claim_token_hash="",
                       plane=self._plane(), **_done)
            try:
                (RUN / "seat-claims" / (re.sub(
                    r"[^A-Za-z0-9_-]", "_", dispatch_id) + ".token")).unlink()
            except OSError:
                pass
        return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                     "status": outcome.upper(), "stats": stats}


    def _cancel(self, dispatch_id, principal, body):
        if principal not in ("kanbanos", "operator"):
            raise Refusal("GATE_REFUSAL", "only the host face or operator cancels")
        with STORE_LOCK:
            d = self._dispatch_or_404(dispatch_id)
            if d["status"] in TERMINAL_STATES:
                raise Refusal("GATE_REFUSAL",
                              f"dispatch is terminal ({d['status']})")
            transition(d, status="CANCELLED", stage="cancelled",
                       completed_at=now_iso(),
                       plane=self._plane(),
                       summary=str(body.get("reason", "cancelled by caller"))[:1000])
            write_audit(principal, "cancel", dispatch_id,
                        str(body.get("reason", ""))[:200], plane=self._plane())
        return 200, {"outcome": "ok", "dispatch_id": dispatch_id,
                     "status": "CANCELLED"}


    def _conflict(self, principal, body):
        if principal != "operator":
            raise Refusal(
                "GATE_REFUSAL",
                "conflict reports are operator-only (the last ungated "
                "write route, closed by feature 42)", 403)
        dispatch_id = str(body.get("dispatch_id", "")).strip()
        detail = str(body.get("detail", "")).strip()
        if not dispatch_id or not detail:
            raise Refusal("UPSTREAM_ERROR",
                          "dispatch_id and detail are required", 400)
        conflict_id = "cnf-" + uuid.uuid4().hex[:12]
        self._plane().query(
            "INSERT INTO conflicts VALUES ("
            f"'{conflict_id}','{sql_escape(dispatch_id)}',"
            f"'{sql_escape(detail)}','{principal}','{now_iso()}')",
            database=DB_NAME)
        write_audit(principal, "conflict", dispatch_id, detail, plane=self._plane())
        return 201, {"outcome": "ok", "conflict_id": conflict_id,
                     "note": "divergence recorded as a conflict item; never "
                             "auto-merged (OWNERSHIP L2 rule 5)"}


    def _dispatch_or_404(self, dispatch_id):
        if not ID_RE.match(dispatch_id or ""):
            raise Refusal("UPSTREAM_ERROR", "malformed dispatch id", 400)
        d = CACHE.get(dispatch_id)
        if d is None:
            raise Refusal("UPSTREAM_ERROR", f"no such dispatch: {dispatch_id}", 404)
        return d


    def _enforce_write_ceiling(self, principal, path):
        """F-5: the write ceiling is enforced on every POST — via
        the host callable when bound, else the built-in per-
        principal counter (KBRIDGE_WRITE_CEILING_<PRINCIPAL>)."""
        _ceiling_fn = self._check_write_ceiling \
            if self._check_write_ceiling is not None \
            else check_write_ceiling
        if _ceiling_fn is not None:
            try:
                result = _ceiling_fn(principal, path)
            except TypeError:
                result = _ceiling_fn(principal)
            if result is False:
                raise Refusal("WRITE_CEILING",
                              "per-principal write ceiling reached", 429)
            return
        raw = os.environ.get(
            "KBRIDGE_WRITE_CEILING_" + principal.upper().replace("-", "_"),
            "").strip()
        if not raw:
            return
        try:
            ceiling = int(raw)
        except ValueError:
            return
        with _WRITE_LOCK:
            _WRITE_COUNTS[principal] = _WRITE_COUNTS.get(principal, 0) + 1
            n = _WRITE_COUNTS[principal]
        if n > ceiling:
            raise Refusal("WRITE_CEILING",
                          "per-principal write ceiling reached", 429)

    def handle_post(self, path, principal, body):
        # F-59: publish per-call contextvars and RESET on exit so
        # nested/next calls on this thread never inherit stale legs.
        _ptok = _events_mod.PLANE_CTX.set(self._plane())
        _ntok = _events_mod.NATS_CTX.set(self._nats())
        try:
            return self._handle_post_inner(path, principal, body)
        finally:
            _events_mod.PLANE_CTX.reset(_ptok)
            _events_mod.NATS_CTX.reset(_ntok)

    def _handle_post_inner(self, path, principal, body):
        self._enforce_write_ceiling(principal, path)
        if path == "/dispatch":
            return self._create_dispatch(principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/claim$", path)
        if m:
            return self._claim(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/events$", path)
        if m:
            return self._append_event(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/steer$", path)
        if m:
            return self._steer(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/hitl$", path)
        if m:
            return self._hitl_raise(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/hitl/([A-Za-z0-9_-]+)/answer$", path)
        if m:
            return self._hitl_answer(m.group(1), m.group(2), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/complete$", path)
        if m:
            return self._complete(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/cancel$", path)
        if m:
            return self._cancel(m.group(1), principal, body)
        if path == "/dispatch/claim-next":
            return self._claim_next(principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/release$", path)
        if m:
            return self._release(m.group(1), principal, body)
        m = re.match(r"^/dispatch/([A-Za-z0-9_-]+)/replay$", path)
        if m:
            if principal not in ("kanbanos", "operator"):
                raise Refusal("GATE_REFUSAL",
                              "replay is a host-face/operator action")
            _replay_fn = self._replay_events \
                if self._replay_events is not None else replay_events
            if _replay_fn is None:  # F-5: refuse cleanly, never crash
                raise Refusal("UPSTREAM_ERROR",
                              "replay leg is not bound on this provider",
                              503)
            n = _replay_fn(m.group(1),
                           int(body.get("from_seq", 1)))
            return 200, {"outcome": "ok",
                         "dispatch_id": m.group(1), "republished": n}
        if path == "/flow/pause":
            if principal != "operator":
                raise Refusal("GATE_REFUSAL",
                              "flow control is operator-only", 403)
            _flow_leg = self._flow()
            if _flow_leg is None:  # F-5
                raise Refusal("UPSTREAM_ERROR",
                              "flow leg is not bound on this provider", 503)
            _flow_leg.paused.set()
            log_event("flow_paused", by=principal)
            return 200, {"outcome": "ok", "flow": _flow_leg.status()}
        if path == "/flow/resume":
            if principal != "operator":
                raise Refusal("GATE_REFUSAL",
                              "flow control is operator-only", 403)
            _flow_leg = self._flow()
            if _flow_leg is None:  # F-5
                raise Refusal("UPSTREAM_ERROR",
                              "flow leg is not bound on this provider", 503)
            _flow_leg.paused.clear()
            log_event("flow_resumed", by=principal)
            return 200, {"outcome": "ok", "flow": _flow_leg.status()}
        if path == "/sync/conflict":
            return self._conflict(principal, body)
        raise Refusal("UPSTREAM_ERROR", f"no such route: {path}", 404)

