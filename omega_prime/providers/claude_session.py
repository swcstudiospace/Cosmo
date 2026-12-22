"""Muse session provider: the loop's model, fulfilled by Muse seats.

Provider-in-Reverse (owner ruling, 2026-12-23): Muse is Omega
Prime's provider. This module is the production fulfilment of the
turn loop's ``Model`` seam (``omega_prime/agent/model.py``): every
``complete()`` call becomes one dispatch on the estate's Session
Provider machinery — the harness bridge
(``~/workspace/harness/kanbanos-bridge``) — and is fulfilled by a
Muse session seated as the loop's model (see
``omega_prime/providers/claude_seat.py`` for the generated seat).

No API key, no Muse CLI, no local model server is involved. The
bridge's own auth is its token files (read here exactly as the
bridge's ``tools/bridge_client.py`` reads them; values are never
printed, logged, or receipted).

How one call rides the machinery (audit:
``provider-seam-audit.md`` in the interface programme record):

1. The transcript and offered tool schemas are serialized verbatim
   to a request file in the bridge's request directory and ride the
   dispatch as an attachment by reference (bridge feature 10: name
   + sha256 + size; the bytes never transit the bridge, whose prompt
   ceiling a real transcript plus full schemas would exceed).
2. The dispatch is created as the ``operator`` principal under the
   bridge contract (``session.dispatch``, contract 1.x), tier
   ``ember``, with ``required_capabilities: ["model-turn"]`` — the
   bridge's capability gate keeps work seats from claiming it and
   keeps the model seat from being offered work. An idempotency key
   per request makes a retried call safe. Bridge refusals (kill
   switch, in-flight / hourly bounds, flow lag) raise
   :class:`ProviderError` naming the bridge's error code.
3. The seat returns exactly one assistant message as a
   ``session.event`` whose payload is
   ``{"kind": "model.response", "request_id": ..., "message": {...}}``
   (the bridge restricts seat-posted classes and caps event payloads
   at 16 KB; an assistant row fits by design), then completes the
   dispatch. The seat never executes tools — it only chooses them;
   execution stays with the loop through its registry.
4. This provider polls until the dispatch is terminal. On
   ``COMPLETED`` it validates the response event (assistant role;
   tool calls normalized to the canonical wire shape; every called
   name among the offered tools — an unoffered name is a seam
   breach). On ``FAILED`` / ``CANCELLED``, a missing or malformed
   response, or a caller deadline with the dispatch still open, it
   raises :class:`ProviderError` naming the dispatch and its state.
   A deadline never cancels the dispatch (bridge contract: a caller
   deadline reports stage state and never kills the session); a
   late fulfilment is simply never consumed. No path returns a
   fabricated message — fail-closed, exactly as the wire stack.
   A bridge restart inside the polling window is survived: an
   unreachable poll is retried with backoff charged against the
   same caller deadline (never extending it), and on reconnection
   the dispatch state is re-read — a turn the seat completed during
   the outage is consumed normally, and a dispatch that failed
   during the outage fails the call with that named state. Only a
   deadline expiring with the bridge still unreachable, or a
   response genuinely absent, fails the call.

Steering rides the transcript: the caller's steering pull injects
steered text into the message list before the call, so it is part
of the request document with no side channel. HITL stays on its
existing channels — the loop's clarify path belongs to the
interface relay, and a seat facing an owner-only decision raises
bridge HITL on its own dispatch and waits.
"""

from __future__ import annotations

import hashlib
import json
import os
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from typing import Any, Protocol

from omega_prime.providers.base import ProviderError

DEFAULT_BRIDGE_URL = "http://127.0.0.1:18743"
DEFAULT_BRIDGE_HOME = Path.home() / "workspace" / "harness" / "kanbanos-bridge"
MODEL_TURN_CAPABILITY = "model-turn"
RESPONSE_KIND = "model.response"
TERMINAL = ("COMPLETED", "FAILED", "CANCELLED")
RECOVERY_BACKOFF_CAP_S = 30.0


class BridgeUnreachableError(ProviderError):
    """The bridge could not be reached at all (transport failure).

    A :class:`ProviderError` subclass, so every fail-closed path
    keeps its type; the polling loop distinguishes it to apply
    bounded recovery across a bridge restart (see
    ``ClaudeSessionModel._await_fulfilment``).
    """


def _is_unreachable(exc: ProviderError) -> bool:
    """True when a ProviderError is a bridge transport failure (the
    bridge process unreachable — e.g. mid-restart) rather than a
    bridge refusal or a seam verdict. The HTTP client raises the
    dedicated subclass; a foreign BridgeClient may raise the plain
    error with the established message, which is matched too."""
    return isinstance(exc, BridgeUnreachableError) or str(exc).startswith(
        "claude-session bridge unreachable")


class BridgeClient(Protocol):
    """The slice of the harness bridge this provider uses.

    ``create_dispatch`` returns ``(status, body)`` for a contract
    1.x ``session.dispatch`` body; ``get_dispatch`` and
    ``get_events`` return the parsed JSON records. Implementations
    raise nothing for HTTP refusals — a refusal is a status plus a
    body carrying ``error_code`` / ``detail``.
    """

    def create_dispatch(self, body: dict) -> tuple[int, dict]: ...

    def get_dispatch(self, dispatch_id: str) -> tuple[int, dict]: ...

    def get_events(self, dispatch_id: str) -> tuple[int, dict]: ...


class HttpBridgeClient:
    """Bridge client over HTTP, token read from the bridge home.

    Mirrors the harness ``tools/bridge_client.py`` exactly: the
    operator token file under ``run/`` is read per call, and the
    value never leaves the Authorization header.
    """

    def __init__(self, base_url: str | None = None,
                 bridge_home: str | os.PathLike[str] | None = None) -> None:
        self.base_url = (base_url or os.environ.get("KBRIDGE_URL")
                         or DEFAULT_BRIDGE_URL).rstrip("/")
        self.bridge_home = Path(
            bridge_home or os.environ.get("KBRIDGE_HOME")
            or DEFAULT_BRIDGE_HOME)

    def _token(self) -> str:
        return (self.bridge_home / "run" / "operator-token").read_text().strip()

    def _call(self, method: str, path: str,
              body: dict | None = None) -> tuple[int, dict]:
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base_url + path, data=data,
                                     method=method)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        req.add_header("Authorization", "Bearer " + self._token())
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return resp.status, json.loads(resp.read().decode())
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode()
            try:
                return exc.code, json.loads(raw)
            except ValueError:
                return exc.code, {"detail": raw}
        except Exception as exc:
            raise BridgeUnreachableError(
                f"claude-session bridge unreachable: {exc}") from exc

    def create_dispatch(self, body: dict) -> tuple[int, dict]:
        return self._call("POST", "/dispatch", body)

    def get_dispatch(self, dispatch_id: str) -> tuple[int, dict]:
        return self._call("GET", f"/dispatch/{dispatch_id}")

    def get_events(self, dispatch_id: str) -> tuple[int, dict]:
        return self._call(
            "GET", f"/dispatch/{dispatch_id}/events?after=0&limit=500")


def _offered_names(tools: Any) -> list[str] | None:
    """Tool names the loop offered this call, or None when the
    tools argument carries no names (a bare None offers nothing)."""
    if tools is None:
        return []
    if isinstance(tools, dict):
        return [str(name) for name in tools]
    if isinstance(tools, list):
        names: list[str] = []
        for entry in tools:
            if not isinstance(entry, dict):
                continue
            function = entry.get("function")
            if isinstance(function, dict) and function.get("name"):
                names.append(str(function["name"]))
            elif entry.get("name"):
                names.append(str(entry["name"]))
        return names
    return []


class ClaudeSessionModel:
    """A turn-loop ``Model`` whose completions are Muse sessions.

    One instance serves any number of ``complete()`` calls (each is
    its own dispatch). ``last_usage`` stays None — a seat reports no
    token usage — and ``last_fallback`` stays False: there is no
    fallback route, by doctrine.
    """

    def __init__(
        self,
        client: BridgeClient | None = None,
        *,
        request_dir: str | os.PathLike[str] | None = None,
        tier: str = "ember",
        deadline_s: float = 1200.0,
        poll_interval_s: float = 2.0,
        clock: Any = time.monotonic,
        sleeper: Any = time.sleep,
    ) -> None:
        self.client = client or HttpBridgeClient()
        if request_dir is None:
            home = Path(os.environ.get("KBRIDGE_HOME") or DEFAULT_BRIDGE_HOME)
            request_dir = home / "run" / "model-requests"
        self.request_dir = Path(request_dir)
        self.tier = tier
        self.deadline_s = float(deadline_s)
        self.poll_interval_s = float(poll_interval_s)
        self._clock = clock
        self._sleeper = sleeper
        self.last_usage: dict[str, int] | None = None
        self.last_fallback = False
        self.last_dispatch_id: str | None = None
        self.last_request_id: str | None = None

    # -- the seam ----------------------------------------------------
    def complete(self, messages: list, tools: Any = None) -> dict:
        request_id = "mreq-" + uuid.uuid4().hex[:12]
        self.last_request_id = request_id
        document = {
            "kind": "model-turn",
            "version": 1,
            "request_id": request_id,
            "messages": messages,
            "tools": tools,
        }
        try:
            blob = json.dumps(document, indent=1, default=str).encode()
        except (TypeError, ValueError) as exc:
            raise ProviderError(
                f"claude-session request is not serializable: {exc}") from exc
        self.request_dir.mkdir(parents=True, exist_ok=True)
        name = f"{request_id}.json"
        (self.request_dir / name).write_bytes(blob)
        attachment = {
            "name": name,
            "sha256": hashlib.sha256(blob).hexdigest(),
            "size": len(blob),
            "media": "application/json",
        }
        prompt = (
            "Model turn for the Omega Prime agent loop, fulfilled by a "
            "Muse seat under the model-seat protocol. The full request "
            "(transcript and offered tool schemas) is the attachment "
            f"named {name} in the bridge request directory; verify its "
            "sha256 before reading it. Return exactly one assistant "
            "message as a session.event whose payload kind is "
            "model.response, then complete this dispatch."
        )
        body = {
            "contract_version": "1.0.0",
            "tool": "session.dispatch",
            "correlation_id": f"model-turn-{request_id}",
            "idempotency_key": request_id,
            "arguments": {
                "prompt": prompt,
                "tier": self.tier,
                "title": "Omega Prime model turn",
                "priority": "high",
                "required_capabilities": [MODEL_TURN_CAPABILITY],
                "attachments": [attachment],
            },
        }
        status, created = self.client.create_dispatch(body)
        if status not in (200, 202) or not created.get("dispatch_id"):
            code = created.get("error_code") or f"HTTP {status}"
            detail = created.get("detail") or created.get("raw") or ""
            raise ProviderError(
                f"claude-session dispatch refused: {code}: {detail}")
        dispatch_id = str(created["dispatch_id"])
        self.last_dispatch_id = dispatch_id
        return self._await_fulfilment(dispatch_id, request_id, tools)

    # -- fulfilment ----------------------------------------------------
    def _await_fulfilment(self, dispatch_id: str, request_id: str,
                          tools: Any) -> dict:
        deadline = self._clock() + self.deadline_s
        last_status = "QUEUED"
        outage = 0
        while True:
            try:
                status, record = self.client.get_dispatch(dispatch_id)
            except ProviderError as exc:
                if not _is_unreachable(exc):
                    raise
                outage += 1
                if self._clock() >= deadline:
                    raise self._unreachable_deadline(
                        dispatch_id, exc) from exc
                self._sleeper(self._recovery_delay(outage))
                continue
            if status == 200 and isinstance(record, dict):
                last_status = str(record.get("status") or last_status)
            if last_status == "COMPLETED":
                try:
                    return self._response_message(
                        dispatch_id, request_id, tools)
                except ProviderError as exc:
                    if not _is_unreachable(exc):
                        raise
                    # The bridge dropped again between the status read
                    # and the events read — it may have restarted with
                    # the turn already complete. Fall back into the
                    # recovery poll and re-read the dispatch state
                    # rather than failing a fulfilled turn.
                    outage += 1
                    if self._clock() >= deadline:
                        raise self._unreachable_deadline(
                            dispatch_id, exc) from exc
                    self._sleeper(self._recovery_delay(outage))
                    continue
            outage = 0
            if last_status in ("FAILED", "CANCELLED"):
                summary = ""
                if status == 200 and isinstance(record, dict):
                    summary = str(record.get("summary") or "")
                raise ProviderError(
                    f"claude-session dispatch {dispatch_id} {last_status}"
                    + (f": {summary}" if summary else ""))
            if self._clock() >= deadline:
                raise ProviderError(
                    f"claude-session dispatch {dispatch_id} unfulfilled "
                    f"after {self.deadline_s:.0f}s (last status "
                    f"{last_status}); the dispatch is left open — a late "
                    "fulfilment is never consumed and no message was "
                    "invented")
            self._sleeper(self.poll_interval_s)

    def _recovery_delay(self, outage: int) -> float:
        """Backoff inside an unreachable window: the poll interval
        doubling per consecutive failed poll, capped — and always
        charged against the same caller deadline, never extending
        it."""
        return min(self.poll_interval_s * (2 ** outage),
                   RECOVERY_BACKOFF_CAP_S)

    def _unreachable_deadline(self, dispatch_id: str,
                              exc: ProviderError) -> ProviderError:
        return ProviderError(
            f"claude-session dispatch {dispatch_id} unfulfilled after "
            f"{self.deadline_s:.0f}s: the bridge was still unreachable "
            f"at the deadline (last error: {exc}); the dispatch is "
            "left open — a late fulfilment is never consumed and no "
            "message was invented")

    def _response_message(self, dispatch_id: str, request_id: str,
                          tools: Any) -> dict:
        status, payload = self.client.get_events(dispatch_id)
        if status != 200:
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} completed but its "
                f"events are unreadable (HTTP {status})")
        events = payload.get("events") or []
        for event in events:
            if not isinstance(event, dict):
                continue
            body = event.get("payload") or {}
            if (event.get("class") == "session.event"
                    and isinstance(body, dict)
                    and body.get("kind") == RESPONSE_KIND
                    and body.get("request_id") == request_id):
                return self._validate(body.get("message"), tools, dispatch_id)
        raise ProviderError(
            f"claude-session dispatch {dispatch_id} completed without a "
            f"model.response event for request {request_id}; no message "
            "was invented")

    def _validate(self, message: Any, tools: Any,
                  dispatch_id: str) -> dict:
        if not isinstance(message, dict):
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} returned a "
                "non-object message; no message was invented")
        if message.get("role") != "assistant":
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} returned role "
                f"{message.get('role')!r}, not 'assistant'")
        content = message.get("content")
        row: dict[str, Any] = {
            "role": "assistant",
            "content": "" if content is None else str(content),
        }
        calls = message.get("tool_calls")
        if isinstance(calls, list) and calls:
            offered = _offered_names(tools)
            row["tool_calls"] = [
                self._validate_call(call, offered, dispatch_id)
                for call in calls
            ]
        finish = message.get("finish_reason")
        if isinstance(finish, str) and finish:
            row["finish_reason"] = finish
        return row

    def _validate_call(self, call: Any, offered: list[str] | None,
                       dispatch_id: str) -> dict:
        if not isinstance(call, dict):
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} returned a "
                "non-object tool call")
        function = call.get("function")
        if not isinstance(function, dict) or not function.get("name"):
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} returned a tool "
                "call with no function name")
        name = str(function["name"])
        if offered is not None and name not in offered:
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} called tool "
                f"{name!r}, which was not offered this turn; the call "
                "is refused at the seam")
        arguments = function.get("arguments", {})
        if isinstance(arguments, dict):
            arguments = json.dumps(arguments)
        elif isinstance(arguments, str):
            try:
                parsed = json.loads(arguments)
            except ValueError as exc:
                raise ProviderError(
                    f"claude-session dispatch {dispatch_id} returned "
                    f"unparseable arguments for {name!r}") from exc
            if not isinstance(parsed, dict):
                raise ProviderError(
                    f"claude-session dispatch {dispatch_id} returned "
                    f"non-object arguments for {name!r}")
        else:
            raise ProviderError(
                f"claude-session dispatch {dispatch_id} returned "
                f"arguments of type {type(arguments).__name__} for "
                f"{name!r}")
        return {
            "id": str(call.get("id") or f"call-{uuid.uuid4().hex[:12]}"),
            "type": "function",
            "function": {"name": name, "arguments": arguments},
        }


__all__ = [
    "MODEL_TURN_CAPABILITY",
    "RESPONSE_KIND",
    "BridgeClient",
    "BridgeUnreachableError",
    "ClaudeSessionModel",
    "HttpBridgeClient",
]
