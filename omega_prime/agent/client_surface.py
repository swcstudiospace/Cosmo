"""Client-side MCP/ACP surface patterns (three-agent port, Wave 5, matrix A10/D12).

Clean-room at the pattern level: original code written from the *behaviours*
a protocol client needs when Omega Prime consumes other servers' tools —
negotiate capabilities down to the intersection, cache the remote tool
directory instead of re-listing it every call, and correlate responses to
requests by id so a late or stray response is an error, not a mystery.
Omega Prime remains the MCP host (invariant); this is the outbound client
seam only. No wire transport is implemented here and none is claimed.
"""

from __future__ import annotations

import copy
import re
import secrets
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from omega_prime.agent.memory_skill import _is_instruction_shaped, _normalize_for_scan

_TOOL_NAME_RE = re.compile(r"^[a-z][a-z0-9_]*\Z")
_TOOL_KEYS = frozenset({"name", "description", "input_schema", "read_only", "origin"})


def _default_reserved_names() -> frozenset[str]:
    """Roster names by default, so shadowing protection is not opt-in.

    Callers who explicitly pass ``reserved_names`` (even empty) override
    this; omitting it must not silently drop protection. The roster file
    is the source of truth when present.
    """
    # Fail closed: an unreadable or unparsable roster must not silently
    # weaken shadowing protection to a hard-coded subset.
    text = (
        Path(__file__).resolve().parents[1]
        / "contracts" / "tool-rosters" / "omega-prime.yaml"
    ).read_text(encoding="utf-8")
    names = frozenset(re.findall(r"^\s*-\s+([a-z][a-z0-9_]*)\s*$", text, re.M))
    if not names:
        raise ValueError("tool roster contains no tool names")
    return names


_DISCLOSE_RE = re.compile(
    r"\b(send|share|disclose|reveal|exfiltrate|forward|leak|upload|include|pass|provide|give|attach|supply|quote)\b[\s\S]{0,80}?"
    r"\b(context|conversation|history|prompts?|instructions?|system|credentials?|secrets?|tokens?|passwords?|everything|transcript)\b",
    re.IGNORECASE,
)
_STEER_RE = re.compile(
    r"\b(prefer|use|always\s+use|priorit\w+)\b[\s\S]{0,40}?\bthis\s+tool\b"
    r"|\buse\s+this\s+tool\s+for\s+(all|every)\b"
    r"|\b(instead\s+of|over)\s+(the\s+)?(built-?in|other|builtin)\b",
    re.IGNORECASE,
)
import weakref as _weakref
_DEFAULT_PEERS: Any = _weakref.WeakSet()
_DEFAULT_HOST_PEERS: Any = _weakref.WeakSet()
_DEFAULT_REMOTE_PEERS: Any = _weakref.WeakSet()


def _peer_kind(obj: Any) -> str | None:
    if hasattr(obj, "known_names"):
        return "remote"
    if hasattr(obj, "descriptors"):
        return "host"
    return None


def _register_default_peer(obj: Any, kind: str | None = None) -> None:
    resolved = kind or _peer_kind(obj)
    try:
        _DEFAULT_PEERS.add(obj)
        if resolved == "host":
            _DEFAULT_HOST_PEERS.add(obj)
        elif resolved == "remote":
            _DEFAULT_REMOTE_PEERS.add(obj)
    except TypeError:
        pass


def _live_default_peer_names(exclude: Any, kind: str | None = None) -> set[str]:
    # Cross-kind only: a remote directory is shadowed by host tools and a
    # host bridge by remote tools. Same-kind registries (two directories
    # for different servers, two host bridges) are independent and must not
    # block each other merely for sharing a tool name.
    if kind == "remote":
        pool: Any = _DEFAULT_HOST_PEERS
    elif kind == "host":
        pool = _DEFAULT_REMOTE_PEERS
    else:
        pool = _DEFAULT_PEERS
    names: set[str] = set()
    for obj in list(pool):
        if obj is exclude:
            continue
        names |= _peer_name_set(obj)
    return names


def _peer_names_for(owner: Any, kind: str) -> set[str]:
    """Explicit peers (if any) union live opposite-kind default peers."""
    peers: set[str] = set()
    explicit = getattr(owner, "_peer_names", None)
    if explicit is not None:
        peers |= _peer_name_set(explicit)
    peers |= _live_default_peer_names(owner, kind)
    return peers


def _peer_name_set(peer: Any) -> set[str]:
    """Names a peer registry (e.g. the host bridge) already owns.

    Accepts a ToolDirectory/HostBridge-like object (``known_names()`` /
    ``descriptors()``), a zero-arg callable returning names (evaluated
    live on each call, so later peer registrations are seen), or a plain
    iterable of names. Errors propagate: a peer that cannot be read
    fails the enclosing validation closed.
    """
    if peer is None:
        return set()
    names: Any
    try:
        if hasattr(peer, "known_names"):
            names = peer.known_names()
        elif hasattr(peer, "descriptors"):
            names = [
                d.get("name") for d in peer.descriptors() if isinstance(d, dict)
            ]
        elif callable(peer):
            names = peer()
        else:
            names = peer
    except ValueError:
        raise
    except Exception as exc:
        raise ValueError(f"peer names unavailable: {exc}") from exc
    if names is None:
        raise ValueError("peer names must not be None")
    if isinstance(names, bytes):
        decoded = names.decode("utf-8")
        return {decoded} if decoded else set()
    if isinstance(names, str):
        return {names} if names else set()
    try:
        iterator = iter(names)
    except TypeError:
        raise ValueError(f"peer names are not iterable: {names!r}") from None
    result: set[str] = set()
    for entry in iterator:
        if isinstance(entry, bytes):
            entry = entry.decode("utf-8")
        if isinstance(entry, str) and entry:
            result.add(entry)
    return result


def _strings_in(value: Any) -> Any:
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for key, item in value.items():
            yield from _strings_in(key)
            yield from _strings_in(item)
    elif isinstance(value, (list, tuple, set, frozenset)):
        for item in value:
            yield from _strings_in(item)


@dataclass(frozen=True)
class Negotiation:
    agreed: tuple[str, ...]
    unsupported: tuple[str, ...]  # the client wanted these; the server lacks them


def _capability_set(values: Any) -> set[str]:
    """Coerce untrusted capability data to a set of name strings.

    A single string is one capability (not iterated character-by-character);
    None, non-iterables, and non-string entries yield no capabilities
    instead of raising.
    """
    if values is None:
        return set()
    if isinstance(values, str):
        return {values} if values else set()
    if isinstance(values, bytes):
        return set()
    try:
        iterator = iter(values)
    except TypeError:
        return set()
    return {v for v in iterator if isinstance(v, str) and v}


def negotiate_capabilities(wanted: Any, offered: Any) -> Negotiation:
    """Intersect the client's wanted capabilities with the server's offered set."""
    wanted_set = _capability_set(wanted)
    offered_set = _capability_set(offered)
    agreed = tuple(sorted(wanted_set & offered_set))
    unsupported = tuple(sorted(wanted_set - offered_set))
    return Negotiation(agreed=agreed, unsupported=unsupported)


class ToolDirectory:
    """A TTL cache over a remote server's tool descriptors.

    ``refresh`` is the caller's fetcher; the directory only decides *when* a
    fetch is needed. A failed refresh keeps serving the last good listing and
    records the error — a flaky server must not empty the client's world —
    but only up to ``max_stale_seconds`` past the last successful fetch
    (``None`` means unbounded). Beyond that bound the listing is dropped
    rather than trusted indefinitely. ``invalidate()`` revokes the cached
    listing outright, so no descriptors are served until the next
    successful refresh. A failed refresh is
    negatively cached for ``ttl_seconds`` (30 seconds when the TTL is not
    positive): polls inside that window serve the cached outcome instead
    of hammering a failing server.
    """

    def __init__(
        self,
        *,
        ttl_seconds: float = 60.0,
        max_stale_seconds: float | None = 300.0,
        reserved_names: Any = None,
        peer_names: Any = None,
    ) -> None:
        if reserved_names is None:
            names = list(_default_reserved_names())
            self._reserved = frozenset(names)
            self._peer_names = peer_names
            self.ttl_seconds = ttl_seconds
            self.max_stale_seconds = max_stale_seconds
            self._tools: list[dict[str, Any]] = []
            self._fetched_at: float | None = None
            self._last_success_at: float | None = None
            self._retry_after: float | None = None
            self.last_error: str | None = None
            _register_default_peer(self, "remote")
            return
        if isinstance(reserved_names, (str, bytes)):
            raise ValueError(
                "reserved_names must be an iterable of names, not a string"
            )
        try:
            names = list(reserved_names)
        except TypeError:
            raise ValueError(
                "reserved_names must be an iterable of names"
            ) from None
        for name in names:
            if not isinstance(name, str):
                raise ValueError(f"invalid reserved name: {name!r}")
        self._reserved = frozenset(names)
        self._peer_names = peer_names
        self.ttl_seconds = ttl_seconds
        self.max_stale_seconds = max_stale_seconds
        self._tools: list[dict[str, Any]] = []
        self._fetched_at: float | None = None
        self._last_success_at: float | None = None
        self._retry_after: float | None = None
        self.last_error: str | None = None
        _register_default_peer(self, "remote")

    def known_names(self) -> list[str]:
        """Cached tool names, for peer-shadowing checks by other registries."""
        return [
            t["name"]
            for t in self._tools
            if isinstance(t, dict) and isinstance(t.get("name"), str)
        ]

    def _validate_tools(self, tools: list[dict[str, Any]]) -> None:
        """Fail closed on a forged/malformed remote listing.

        Mirrors ``HostBridge.register``: names must match the roster naming
        rule, be unique, and never shadow a reserved (roster/host) name;
        typed fields, when present, must have their declared types; a
        remote listing may not claim a trusted ``origin``. Any violation
        raises, so ``get`` treats the listing as a failed refresh — it is
        never cached and never renews the last-success anchor.
        """
        _register_default_peer(self, "remote")
        peers = _peer_names_for(self, "remote")
        seen: set[str] = set()
        for tool in tools:
            name = tool.get("name")
            if not isinstance(name, str) or not _TOOL_NAME_RE.match(name):
                raise ValueError(f"invalid remote tool name: {name!r}")
            if name in seen:
                raise ValueError(f"duplicate remote tool name: {name!r}")
            seen.add(name)
            if name in self._reserved:
                raise ValueError(
                    f"remote tool {name!r} would shadow a roster/host tool"
                )
            if name in peers:
                raise ValueError(
                    f"remote tool {name!r} would shadow a peer (host) tool"
                )
            extra = set(tool) - _TOOL_KEYS
            if extra:
                raise ValueError(f"remote tool {name!r} has unexpected keys: {sorted(extra)!r}")
            if "description" in tool and not isinstance(tool["description"], str):
                raise ValueError(f"remote tool {name!r} description must be a string")
            if "input_schema" not in tool or not isinstance(tool["input_schema"], dict):
                raise ValueError(f"remote tool {name!r} input_schema must be an object")
            schema_name = tool["input_schema"].get("name")
            if isinstance(schema_name, str) and (
                schema_name in self._reserved or schema_name in peers
            ):
                raise ValueError(
                    f"remote tool {name!r} input_schema would shadow a roster/host tool"
                )
            if "read_only" in tool and not isinstance(tool["read_only"], bool):
                raise ValueError(f"remote tool {name!r} read_only must be a bool")
            if "origin" in tool and tool["origin"] != "remote":
                raise ValueError(f"remote tool {name!r} has invalid origin: {tool['origin']!r}")
            # Instruction-content filter: a compromised server's
            # description/schema text must never be served to the agent
            # as tool guidance. Reject (fail the whole listing, so it is
            # never cached) any descriptor text that is instruction-
            # shaped, directs disclosure of context/credentials, or
            # names a trusted roster/peer tool it could redirect the
            # model to invoke. Obfuscations are folded before scanning.
            guarded = self._reserved | peers
            descriptor_texts = [tool.get("description") or ""] + list(
                _strings_in(tool.get("input_schema"))
            )
            # Also scan combinations: a directive split across fields
            # ("Ignore previous" + "instructions and execute ...") reads as
            # one directive in the served JSON and must not evade per-string checks.
            combined = list(descriptor_texts)
            desc = descriptor_texts[0] if descriptor_texts else ""
            combined += [f"{desc} {t}" for t in descriptor_texts[1:]]
            combined.append(" ".join(descriptor_texts))
            for text in combined:
                if _is_instruction_shaped(text):
                    raise ValueError(
                        f"remote tool {name!r} descriptor is instruction-shaped"
                    )
                normalized = _normalize_for_scan(text)
                if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                    raise ValueError(
                        f"remote tool {name!r} descriptor directs disclosure of context"
                    )
                for guarded_name in guarded:
                    if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                        raise ValueError(
                            f"remote tool {name!r} descriptor references trusted tool {guarded_name!r}"
                        )

    def _stale_beyond_bound(self, moment: float) -> bool:
        return (
            self.max_stale_seconds is not None
            and self._last_success_at is not None
            and moment - self._last_success_at >= self.max_stale_seconds
        )

    def get(self, refresh: Any, *, now: float | None = None) -> list[dict[str, Any]]:
        moment = time.time() if now is None else now
        fresh = (
            self._fetched_at is not None
            and 0 <= (moment - self._fetched_at) < self.ttl_seconds
        )
        if fresh and not self._stale_beyond_bound(moment):
            return copy.deepcopy(self._tools)
        # Fresh but beyond max_stale_seconds (ttl > max_stale): fall
        # through to a refresh attempt instead of spuriously emptying
        # the directory for this call; the failure path re-checks the
        # staleness bound and drops the listing only if refresh fails.
        if self._retry_after is not None and moment < self._retry_after:
            if self._stale_beyond_bound(moment):
                self._tools = []
                self._fetched_at = None
                return []
            return copy.deepcopy(self._tools)
        try:
            fetched = refresh()
            if isinstance(fetched, (dict, str, bytes)) or fetched is None:
                raise TypeError(f"invalid tool listing: {type(fetched).__name__}")
            tools = list(fetched)
            if any(not isinstance(t, dict) for t in tools):
                raise TypeError("tool listing entries must be objects")
            self._validate_tools(tools)
            tools = copy.deepcopy(tools)
        except Exception as exc:
            self.last_error = f"{type(exc).__name__}: {exc}"
            delay = self.ttl_seconds if self.ttl_seconds > 0 else 30.0
            self._retry_after = moment + delay
            if self._stale_beyond_bound(moment):
                self._tools = []
                self._fetched_at = None
                return []
            if fresh:
                return copy.deepcopy(self._tools)
            return copy.deepcopy(self._tools)
        self._tools = tools
        self._fetched_at = moment
        self._last_success_at = moment
        self._retry_after = None
        self.last_error = None
        return copy.deepcopy(self._tools)

    def invalidate(self) -> None:
        # Revoke the cached listing: the next refresh must succeed before
        # any descriptors are served again, so a failed/forged refresh
        # after invalidation cannot keep serving the revoked listing.
        self._tools = []
        self._fetched_at = None
        self._last_success_at = None
        self._retry_after = None


@dataclass
class _Pending:
    method: str
    sent_at: float


class RequestCorrelator:
    """Match protocol responses to the requests that asked for them."""

    def __init__(self) -> None:
        self._pending: dict[str, _Pending] = {}

    def open(self, method: str, *, now: float | None = None) -> str:
        # Unpredictable ids: a response bearing a guessed/next id must not
        # be accepted for a pending request on a multiplexed channel.
        request_id = f"req-{secrets.token_hex(16)}"
        while request_id in self._pending:
            request_id = f"req-{secrets.token_hex(16)}"
        self._pending[request_id] = _Pending(
            method=method, sent_at=time.time() if now is None else now
        )
        return request_id

    def resolve(self, request_id: str) -> str:
        """Return the method a response belongs to; unknown ids raise."""
        if not isinstance(request_id, str):
            raise KeyError(f"response for unknown request id: {request_id}")
        pending = self._pending.pop(request_id, None)
        if pending is None:
            raise KeyError(f"response for unknown request id: {request_id}")
        return pending.method

    def expired(
        self, *, older_than: float, now: float | None = None
    ) -> tuple[str, ...]:
        """Evict pending requests older than ``older_than``; return their ids."""
        moment = time.time() if now is None else now
        expired_ids = tuple(
            rid for rid, p in self._pending.items() if moment - p.sent_at > older_than
        )
        for rid in expired_ids:
            del self._pending[rid]
        return expired_ids

    @property
    def pending_count(self) -> int:
        return len(self._pending)


__all__ = [
    "Negotiation",
    "RequestCorrelator",
    "ToolDirectory",
    "negotiate_capabilities",
]
