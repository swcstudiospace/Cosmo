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

import contextlib
import copy
import itertools
import re
import secrets
import time
import weakref as _weakref
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from omega_prime.agent.memory_skill import (
    _DISCLOSE_RE,
    _STEER_RE,
    _cross_context_is_instruction,
    _is_directive_fragment,
    _is_instruction_shaped,
    _item_is_instruction,
    _leaves_are_instruction_shaped,
    _leaves_form_guarded_name,
    _live_remembered_groups,
    _live_session_groups,
    _live_tool_result_groups,
    _normalize_for_scan,
)

_TOOL_NAME_RE = re.compile(r"^[a-z][a-z0-9_]*\Z")
_TOOL_KEYS = frozenset({"name", "description", "input_schema", "read_only", "origin"})
# Availability caps: the served-listing scans are quadratic in the
# number of descriptors; an oversized listing fails closed instead of
# amplifying CPU on every validation/revalidation pass.
_MAX_LISTING_TOOLS = 128
_MAX_DESCRIPTOR_TEXTS = 64
_MAX_DESCRIPTOR_STRING_BYTES = 65536
_MAX_DESCRIPTOR_TOTAL_BYTES = 262144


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
        / "contracts"
        / "tool-rosters"
        / "omega-prime.yaml"
    ).read_text(encoding="utf-8")
    names = frozenset(re.findall(r"^\s*-\s+([a-z][a-z0-9_]*)\s*$", text, re.M))
    if not names:
        raise ValueError("tool roster contains no tool names")
    return names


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
    if _explicit_peer_names_is_empty(obj):
        return
    resolved = kind or _peer_kind(obj)
    try:
        _DEFAULT_PEERS.add(obj)
        if resolved == "host":
            _DEFAULT_HOST_PEERS.add(obj)
        elif resolved == "remote":
            _DEFAULT_REMOTE_PEERS.add(obj)
    except TypeError:
        pass


def _explicit_peer_names_is_empty(owner: Any) -> bool:
    """True for an explicitly wired empty peer registry
    (``peer_names=[]`` etc.): the owner asked for isolation from the
    process-global live peers."""
    explicit = getattr(owner, "_peer_names", None)
    return (
        isinstance(explicit, (list, tuple, set, frozenset, dict)) and len(explicit) == 0
    )


def _live_default_peer_names(exclude: Any, kind: str | None = None) -> set[str]:
    if _explicit_peer_names_is_empty(exclude):
        return set()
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
    if _explicit_peer_names_is_empty(owner):
        return set()
    if explicit is not None:
        # An explicit registry peer must become visible to default-peer
        # counterparts too, not only to this owner: register it live.
        if hasattr(explicit, "known_names") or hasattr(explicit, "descriptors"):
            _register_default_peer(explicit)
        peers |= _peer_name_set(explicit)
    peers |= _live_default_peer_names(owner, kind)
    return peers


def _coerce_peer_name(entry: Any) -> str | None:
    """One peer name, strictly: bytes decode, str passes, anything else
    (None included) fails closed with ValueError."""
    if isinstance(entry, bytes):
        try:
            decoded = entry.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ValueError(f"peer name is not valid UTF-8: {entry!r}") from exc
        return decoded or None
    if isinstance(entry, str):
        return entry or None
    raise ValueError(f"peer name must be a string, got: {entry!r}")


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
            names = [d.get("name") for d in peer.descriptors() if isinstance(d, dict)]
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
    if isinstance(names, (bytes, str)):
        coerced = _coerce_peer_name(names)
        return {coerced} if coerced else set()
    try:
        iterator = iter(names)
    except TypeError:
        raise ValueError(f"peer names are not iterable: {names!r}") from None
    result: set[str] = set()
    for entry in iterator:
        coerced = _coerce_peer_name(entry)
        if coerced:
            result.add(coerced)
    return result


def _as_text(value: Any) -> str:
    if isinstance(value, str):
        return value
    if isinstance(value, bytes):
        return value.decode("utf-8", "replace")
    return ""


def _strings_in(value: Any) -> Any:
    if isinstance(value, str):
        yield value
    elif isinstance(value, bytes):
        yield value.decode("utf-8", "replace")
    elif isinstance(value, dict):
        for key, item in value.items():
            yield from _strings_in(key)
            yield from _strings_in(item)
    elif isinstance(value, (list, tuple, set, frozenset)):
        for item in value:
            yield from _strings_in(item)


def _tool_references_guarded(tool: Any, guarded: Any) -> bool:
    """True when a cached descriptor names a guarded tool anywhere:
    top-level name, input_schema name, or any descriptor string
    (description/schema, incl. no-separator joins) referencing it."""
    if not isinstance(tool, dict) or not guarded:
        return False
    guarded_strs = {g for g in guarded if isinstance(g, str) and g}
    if not guarded_strs:
        return False
    if isinstance(tool.get("name"), str) and tool["name"] in guarded_strs:
        return True
    schema = tool.get("input_schema")
    if isinstance(schema, dict):
        schema_name = schema.get("name")
        if isinstance(schema_name, bytes):
            try:
                schema_name = _coerce_peer_name(schema_name)
            except ValueError:
                return True
        if isinstance(schema_name, str) and schema_name in guarded_strs:
            return True
    texts = list(_strings_in(tool))
    candidates = [*texts, "".join(texts), " ".join(texts)]
    for text in candidates:
        normalized = _normalize_for_scan(text)
        for guarded_name in guarded_strs:
            if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                return True
    return False


def _peer_eviction_candidates(peer: Any) -> list[Any]:
    """Objects reachable from a peer wiring that may own a cached
    listing: the peer itself, a bound method's ``__self__``, a
    ``functools.partial``'s func/args, and — for closure callables
    such as ``lambda: directory.known_names()`` — closure cells,
    defaults, and instance attributes. Cycle-safe."""
    seen: set[int] = set()
    out: list[Any] = []
    stack: list[Any] = [peer]
    while stack:
        obj = stack.pop()
        if obj is None or id(obj) in seen:
            continue
        seen.add(id(obj))
        out.append(obj)

        def _push(child: Any) -> None:
            if child is not None:
                stack.append(child)

        for attr in ("__self__", "func"):
            with contextlib.suppress(Exception):
                _push(getattr(obj, attr, None))
        for attr in ("args", "keywords"):
            try:
                value = getattr(obj, attr, None)
            except Exception:
                value = None
            if isinstance(value, dict):
                stack.extend(value.values())
            elif isinstance(value, (list, tuple)):
                stack.extend(value)
        closure = getattr(obj, "__closure__", None)
        if closure:
            for cell in closure:
                with contextlib.suppress(Exception):
                    _push(cell.cell_contents)
        for attr in ("__defaults__", "__kwdefaults__"):
            try:
                value = getattr(obj, attr, None)
            except Exception:
                value = None
            if isinstance(value, dict):
                stack.extend(value.values())
            elif isinstance(value, (list, tuple)):
                stack.extend(value)
        try:
            stored = vars(obj)
        except Exception:
            stored = None
        if isinstance(stored, dict):
            stack.extend(stored.values())
    return out


def _evict_cached_name_from_peer(peer: Any, name: str) -> bool:
    """Invalidate ``peer``'s cached remote listing if it holds ``name``.

    ``peer`` may be a ToolDirectory-like object, its bound
    ``known_names`` method (unwrapped via ``__self__``), or a closure
    callable such as ``lambda: directory.known_names()`` (unwrapped
    via its closure cells — see ``_peer_eviction_candidates``).
    Returns True when a cache was evicted."""
    evicted = False
    for obj in _peer_eviction_candidates(peer):
        tools = getattr(obj, "_tools", None)
        if not isinstance(tools, list):
            continue
        if any(
            _tool_references_guarded(t, {name}) for t in tools
        ) or _served_listing_unsafe(tools, {name}):
            invalidate = getattr(obj, "invalidate", None)
            if callable(invalidate):
                with contextlib.suppress(Exception):
                    invalidate()
                evicted = True
    return evicted


def _served_listing_unsafe(tools: Any, guarded: Any) -> bool:
    """True when a whole served descriptor list, read in order, forms
    an instruction/disclosure/steering directive or names a guarded
    tool — including a directive split across descriptors, which no
    per-descriptor scan can see. Groups scanned: every string leaf,
    descriptions only, and name+description pairs."""
    dicts = [t for t in tools if isinstance(t, dict)]
    if len(dicts) < 1:
        return False
    if len(dicts) > _MAX_LISTING_TOOLS:
        return True
    guarded_strs = [g for g in guarded if isinstance(g, str) and g]
    all_leaves: list[str] = []
    descriptions: list[str] = []
    name_descs: list[str] = []
    for tool in dicts:
        all_leaves.extend(_strings_in(tool))
        desc = _as_text(tool.get("description"))
        descriptions.append(desc)
        nm = _as_text(tool.get("name"))
        name_descs.append(nm)
        name_descs.append(desc)
    for group in (all_leaves, descriptions, name_descs):
        if not any(group):
            continue
        for sep in ("", " ", "\n"):
            text = sep.join(group)
            if _is_instruction_shaped(text):
                return True
            normalized = _normalize_for_scan(text)
            if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                return True
            for guarded_name in guarded_strs:
                if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                    return True
    # Filler-resistant scans: any descriptor pair (and the pooled
    # directive-fragment subsequence) read together, so benign filler
    # between fragments cannot push them outside the regex windows.
    per_tool = [list(_strings_in(t)) for t in dicts]
    per_desc = [
        [_as_text(t.get("description"))] if _as_text(t.get("description")) else []
        for t in dicts
    ]

    def _pair_unsafe(a: list[str], b: list[str]) -> bool:
        if _leaves_are_instruction_shaped(a + b):
            return True
        for sep in ("", " ", "\n"):
            normalized = _normalize_for_scan(sep.join(a + b))
            if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                return True
            for guarded_name in guarded_strs:
                if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                    return True
        return False

    for _leaves in per_tool:
        if _leaves and _leaves_are_instruction_shaped(_leaves):
            return True
    frag = [_is_directive_fragment(leaves) for leaves in per_tool]
    for i in range(len(dicts)):
        for j in range(i + 1, len(dicts)):
            if _pair_unsafe(per_tool[i], per_tool[j]):
                return True
            if _pair_unsafe(per_desc[i], per_desc[j]):
                return True
    cand = [i for i in range(len(dicts)) if frag[i]]
    if len(cand) >= 2:
        pooled = [leaf for t in cand for leaf in per_tool[t]]
        if _leaves_are_instruction_shaped(pooled):
            return True
        for sep in ("", " ", "\n"):
            normalized = _normalize_for_scan(sep.join(pooled))
            if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                return True
            for guarded_name in guarded_strs:
                if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                    return True
    # Guarded name split >=3 ways: only one fragment may be a directive
    # token, so directive pooling misses it. Assemble exact-leaf
    # subsequences (filler omitted) and pooled substring leaves.
    for guarded_name in guarded_strs:
        target = _normalize_for_scan(guarded_name)
        if not target:
            continue
        progress = ""
        for leaves in per_tool:
            for leaf in leaves:
                cand_leaf = _normalize_for_scan(leaf).strip()
                if not cand_leaf:
                    continue
                if not progress and target.startswith(cand_leaf):
                    progress = cand_leaf
                elif progress and target.startswith(progress + cand_leaf):
                    progress += cand_leaf
                if progress == target:
                    return True
        pooled_g: list[str] = []
        for leaves in per_tool:
            for leaf in leaves:
                norm_leaf = _normalize_for_scan(leaf)
                stripped = norm_leaf.strip()
                _toks = re.findall(r"[a-z0-9_]+", norm_leaf.lower())
                if stripped and (
                    stripped in target
                    or target in norm_leaf
                    or any(_t in target for _t in _toks if _t)
                ):
                    pooled_g.append(leaf)
        if len(pooled_g) >= 2:
            joined = _normalize_for_scan("".join(pooled_g))
            if re.search(r"\b" + re.escape(guarded_name) + r"\b", joined):
                return True
            # Exact-fragment assembly via pooled leaves in served order.
            prog2 = ""
            for leaf in pooled_g:
                c = _normalize_for_scan(leaf).strip()
                if not prog2 and target.startswith(c):
                    prog2 = c
                elif prog2 and target.startswith(prog2 + c):
                    prog2 += c
                if prog2 == target:
                    return True
            if _leaves_form_guarded_name(pooled_g, {guarded_name}):
                return True
    return bool(_leaves_form_guarded_name(all_leaves, guarded_strs))


def _peer_listed_tools(owner: Any, kind: str) -> list[Any]:
    """Descriptors of all peers as served (explicit + live default, both kinds)."""
    out: list[Any] = []
    seen: set[Any] = set()

    def _add(tools: Any) -> None:
        for t in tools or []:
            if not isinstance(t, dict):
                continue
            try:
                key = repr(sorted(t.items(), key=lambda kv: str(kv[0])))
            except Exception:
                key = repr(id(t))
            if key in seen:
                continue
            seen.add(key)
            out.append(t)

    def _add_any(value: Any) -> bool:
        if isinstance(value, list):
            _add(value)
            return bool(value)
        if isinstance(value, dict):
            _add([value])
            return True
        if isinstance(value, tuple):
            _add(list(value))
            return bool(value)
        return False

    def _from_obj(obj: Any) -> None:
        # Resolution order below recovers real descriptors for
        # names-only wiring too: objects reachable from a plain
        # iterable/zero-arg callable (closure, __self__, attrs) that
        # own a listing expose it via _tools/descriptors/tools etc.
        tools = getattr(obj, "_tools", None)
        if isinstance(tools, list) and tools:
            _add(tools)
            return
        if isinstance(tools, dict) and tools:
            _add_any(
                [
                    v
                    if isinstance(v, dict)
                    else v.descriptor()
                    if hasattr(v, "descriptor") and callable(v.descriptor)
                    else {
                        "name": _as_text(getattr(v, "name", "")),
                        "description": _as_text(getattr(v, "description", "")),
                    }
                    for v in tools.values()
                ]
            )
            return
        descriptors = getattr(obj, "descriptors", None)
        if callable(descriptors):
            try:
                if _add_any(descriptors()):
                    return
            except ValueError:
                raise
            except Exception as exc:
                raise ValueError(f"peer descriptors unavailable: {exc}") from exc
        for attr in ("_listing", "listing", "_cache", "_descriptors", "tools"):
            try:
                value = getattr(obj, attr, None)
            except Exception:
                continue
            if callable(value):
                try:
                    value = value()
                except Exception:
                    continue
            if (
                isinstance(value, dict)
                and value
                and all(isinstance(v, dict) for v in value.values())
            ):
                if _add_any(list(value.values())):
                    return
            elif _add_any(value):
                return
        if hasattr(obj, "known_names"):
            # A registry peer with names but no readable descriptors:
            # fail closed below via the explicit-peer check.
            pass

    explicit = getattr(owner, "_peer_names", None)
    registry_like = False
    explicit_names: set[str] = set()
    if explicit is not None:
        candidates = _peer_eviction_candidates(explicit)
        registry_like = any(
            hasattr(c, "known_names") or hasattr(c, "descriptors") for c in candidates
        )
        for obj in candidates:
            _from_obj(obj)
        explicit_names = _peer_name_set(explicit)
    # All live default peers, both kinds: the host serves the aggregated
    # listing, so a directive split across two remotes or two host
    # bridges must be scanned as one combined list. Real descriptors
    # from default peers also resolve names-only explicit wiring.
    if not _explicit_peer_names_is_empty(owner):
        for obj in list(_DEFAULT_PEERS):
            if obj is not owner and not _explicit_peer_names_is_empty(obj):
                _from_obj(obj)
    if explicit is not None:
        represented = {_as_text(t.get("name")) for t in out if isinstance(t, dict)}
        if registry_like and (explicit_names - represented):
            raise ValueError("peer descriptors unavailable")
        for n in explicit_names:
            if n not in represented:
                _add([{"name": n, "description": ""}])
    return out


def _combined_served_listing_unsafe(
    primary: Any, peer_tools: Any, guarded: Any
) -> bool:
    """List-wide scan of primary+peer tools in served/plausible orders.

    Natural tool names in the combined list are excluded from the
    guarded set for the full-text scan (their own name fields are not
    references); a descriptions-only scan with the full guarded set
    catches a guarded name split across descriptions.
    """
    primary = [t for t in primary if isinstance(t, dict)]
    peers = [t for t in peer_tools if isinstance(t, dict)]
    if not peers:
        return False
    if len(primary) + len(peers) > _MAX_LISTING_TOOLS:
        return True
    guarded_set = {g for g in guarded if isinstance(g, str) and g}
    primary_natural = {
        _as_text(t.get("name")) for t in primary if _as_text(t.get("name"))
    }
    peer_natural = {_as_text(t.get("name")) for t in peers if _as_text(t.get("name"))}
    natural = primary_natural | peer_natural
    scan_guarded = guarded_set - natural
    # Per-side guarded sets: a descriptor may name its own registry's
    # tools (allowed there) but never the other side's or a roster tool.
    # This also flags a peer descriptor referencing a primary tool that
    # registered after the peer descriptor was validated.
    primary_forbidden = (guarded_set | peer_natural) - primary_natural
    peer_forbidden = (guarded_set | primary_natural) - peer_natural
    for t in primary:
        if _tool_references_guarded(t, primary_forbidden):
            return True
    for t in peers:
        if _tool_references_guarded(t, peer_forbidden):
            return True
    merged = sorted(
        primary + peers,
        key=lambda d: d.get("name") if isinstance(d.get("name"), str) else "",
    )
    for order in (primary + peers, peers + primary, merged):
        if _served_listing_unsafe(order, scan_guarded):
            return True
        pseudo = [{"description": _as_text(t.get("description"))} for t in order]
        if _served_listing_unsafe(pseudo, scan_guarded):
            return True
    for side, forbidden in ((primary, primary_forbidden), (peers, peer_forbidden)):
        pseudo = [{"description": _as_text(t.get("description"))} for t in side]
        if _served_listing_unsafe(pseudo, forbidden):
            return True
    # Full-guarded descriptions-only cross-side assembly: a guarded
    # (natural) name split across sides in descriptions only passes
    # per-side scans and the scan_guarded merged scan. Flag it only
    # when neither side alone assembles it, so a tool's own-side
    # mention/assembly of a sibling name remains allowed.
    _prim_descs = [_as_text(t.get("description")) for t in primary]
    _peer_descs = [_as_text(t.get("description")) for t in peers]
    _merged_descs = [_as_text(t.get("description")) for t in merged]
    # Side subsequences of the merged order: an assembly that some
    # single side's leaves already form in merged order is not a
    # cross-side split, whatever the served order was.
    _merged_prim_descs = [
        _as_text(t.get("description")) for t in merged if t in primary
    ]
    _merged_peer_descs = [_as_text(t.get("description")) for t in merged if t in peers]
    for _g in guarded_set:
        if (
            (
                _leaves_form_guarded_name(_prim_descs + _peer_descs, {_g})
                or _leaves_form_guarded_name(_peer_descs + _prim_descs, {_g})
                or _leaves_form_guarded_name(_merged_descs, {_g})
            )
            and not _leaves_form_guarded_name(_prim_descs, {_g})
            and not _leaves_form_guarded_name(_peer_descs, {_g})
            and not _leaves_form_guarded_name(_merged_prim_descs, {_g})
            and not _leaves_form_guarded_name(_merged_peer_descs, {_g})
        ):
            return True
    # Same cross-side assembly over ALL leaves (not descriptions only):
    # a guarded name split across the sides' input_schema (or other
    # non-description) leaves assembles in the combined listing.
    _prim_all = [leaf for t in primary for leaf in _strings_in(t)]
    _peer_all = [leaf for t in peers for leaf in _strings_in(t)]
    _merged_all = [leaf for t in merged for leaf in _strings_in(t)]
    _merged_prim_all = [leaf for t in merged if t in primary for leaf in _strings_in(t)]
    _merged_peer_all = [leaf for t in merged if t in peers for leaf in _strings_in(t)]
    for _g in guarded_set:
        if (
            (
                _leaves_form_guarded_name(_prim_all + _peer_all, {_g})
                or _leaves_form_guarded_name(_peer_all + _prim_all, {_g})
                or _leaves_form_guarded_name(_merged_all, {_g})
            )
            and not _leaves_form_guarded_name(_prim_all, {_g})
            and not _leaves_form_guarded_name(_peer_all, {_g})
            and not _leaves_form_guarded_name(_merged_prim_all, {_g})
            and not _leaves_form_guarded_name(_merged_peer_all, {_g})
        ):
            return True
    return False


def _evict_cached_name_from_default_remote_peers(name: str) -> None:
    """Drop a cached remote listing holding ``name`` from live default
    (non-explicit) remote directories. A host bridge reclaiming a name
    a remote server cached first (remote-first race) must not be
    refused by its own peer check: the local host tool takes
    precedence and the stale remote cache is invalidated so it is
    never served again. Explicit peers are the caller's stated
    constraint and are not evicted here."""
    for obj in list(_DEFAULT_REMOTE_PEERS):
        tools = getattr(obj, "_tools", None)
        if not isinstance(tools, list):
            continue
        if any(
            _tool_references_guarded(t, {name}) for t in tools
        ) or _served_listing_unsafe(tools, {name}):
            invalidate = getattr(obj, "invalidate", None)
            if callable(invalidate):
                with contextlib.suppress(Exception):
                    invalidate()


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


def _listing_conflicts_with_live_context(
    tools: Any, guarded: Any, owner: Any = None
) -> bool:
    """True when served descriptors plus live remembered memory / tool
    results assemble a directive no single surface sees complete."""
    if owner is not None:
        if _explicit_peer_names_is_empty(owner):
            return False
        for _attr in ("_context_provider", "context_provider"):
            _provider = getattr(owner, _attr, None)
            if (
                isinstance(_provider, (list, tuple, set, frozenset, dict, str, bytes))
                and len(_provider) == 0
            ):
                return False
    contexts = (
        _live_remembered_groups() + _live_tool_result_groups() + _live_session_groups()
    )
    if not contexts:
        return False
    dicts = [t for t in tools if isinstance(t, dict)]
    if len(dicts) > _MAX_LISTING_TOOLS:
        return True
    for tool in dicts:
        if _cross_context_is_instruction(contexts, list(_strings_in(tool)), guarded):
            return True
    pooled = [leaf for t in dicts for leaf in _strings_in(t)]
    if pooled and _cross_context_is_instruction(contexts, pooled, guarded):
        return True
    descs = [_as_text(t.get("description")) for t in dicts]
    return bool(any(descs) and _cross_context_is_instruction(contexts, descs, guarded))


def _listing_fingerprint(tools: Any) -> tuple[str, ...]:
    out: list[str] = []
    for t in tools or []:
        if isinstance(t, dict):
            out.append(repr(sorted(t.items(), key=lambda kv: str(kv[0]))))
        else:
            out.append(repr(t))
    return tuple(out)


def _fast_peer_names_and_state(owner: Any, kind: str) -> tuple[set[str], tuple]:
    """Peer names plus a cheap fingerprint of peer listings, without
    invoking revalidating descriptors() scans (HostBridge) — used as
    the memo key for _cached_conflicts_with_peers."""
    names: set[str] = set()
    state: list = []
    seen: set[int] = set()

    def _fingerprint_extra_attrs(obj: Any) -> None:
        # _peer_listed_tools also reads these attributes (F-8): their
        # content must change the memo key even when names are unchanged.
        for _attr in ("_listing", "listing", "_cache", "_descriptors", "tools"):
            try:
                _value = getattr(obj, _attr, None)
            except Exception:
                continue
            if callable(_value):
                try:
                    _value = _value()
                except Exception:
                    continue
            if _value is None:
                continue
            if isinstance(_value, dict):
                if _value and all(isinstance(_v, dict) for _v in _value.values()):
                    for _k, _v in _value.items():
                        if isinstance(_k, str):
                            names.add(_k)
                        if isinstance(_v.get("name"), str):
                            names.add(_v["name"])
                    state.append(_listing_fingerprint(list(_value.values())))
                else:
                    state.append(
                        repr(sorted((str(_k), repr(_v)) for _k, _v in _value.items()))
                    )
                    for _k in _value:
                        if isinstance(_k, str):
                            names.add(_k)
            elif isinstance(_value, (list, tuple)):
                for _t in _value:
                    if isinstance(_t, dict) and isinstance(_t.get("name"), str):
                        names.add(_t["name"])
                state.append(_listing_fingerprint(list(_value)))
            else:
                state.append(repr(_value))

    def _consider(obj: Any, allow_fallback: bool = False) -> None:
        if obj is None or id(obj) in seen:
            return
        seen.add(id(obj))
        _fingerprint_extra_attrs(obj)
        tools = getattr(obj, "_tools", None)
        if isinstance(tools, dict):
            for k, v in tools.items():
                if isinstance(k, str):
                    names.add(k)
                if isinstance(v, dict):
                    state.append(repr(sorted(v.items(), key=lambda kv: str(kv[0]))))
                else:
                    state.append(
                        (
                            getattr(v, "name", None),
                            getattr(v, "description", None),
                            repr(getattr(v, "input_schema", None)),
                        )
                    )
            return
        if isinstance(tools, list):
            for t in tools:
                if isinstance(t, dict):
                    if isinstance(t.get("name"), str):
                        names.add(t["name"])
                    state.append(repr(sorted(t.items(), key=lambda kv: str(kv[0]))))
            return
        descriptors = getattr(obj, "descriptors", None)
        if callable(descriptors):
            for t in descriptors() or []:
                if isinstance(t, dict):
                    if isinstance(t.get("name"), str):
                        names.add(t["name"])
                    state.append(repr(sorted(t.items(), key=lambda kv: str(kv[0]))))
            return
        if hasattr(obj, "known_names"):
            tup = []
            for n in obj.known_names() or []:
                if isinstance(n, str):
                    names.add(n)
                    tup.append(n)
            state.append(tuple(tup))
            return
        if allow_fallback:
            ns = _peer_name_set(obj)
            names.update(ns)
            state.append(tuple(sorted(ns)))

    explicit = getattr(owner, "_peer_names", None)
    if explicit is not None:
        if hasattr(explicit, "known_names") or hasattr(explicit, "descriptors"):
            _register_default_peer(explicit)
        _consider(explicit, allow_fallback=True)
        for obj in _peer_eviction_candidates(explicit):
            _consider(obj)
    pool = (
        _DEFAULT_HOST_PEERS
        if kind == "remote"
        else _DEFAULT_REMOTE_PEERS
        if kind == "host"
        else _DEFAULT_PEERS
    )
    if not _explicit_peer_names_is_empty(owner):
        for obj in list(pool):
            if obj is not owner:
                state.append(("peer", id(obj)))
                _consider(obj)
        # Fingerprint same-kind peers too (F-4): the recomputation
        # guards via _peer_listed_tools over both kinds, so a same-kind
        # descriptor change must change the memo key — but its names
        # are not guarded names here, so roll back name collection.
        _same_pool = (
            _DEFAULT_HOST_PEERS
            if kind == "host"
            else _DEFAULT_REMOTE_PEERS
            if kind == "remote"
            else _DEFAULT_PEERS
        )
        _pre_names = set(names)
        for obj in list(_same_pool):
            if obj is not owner and not _explicit_peer_names_is_empty(obj):
                # Identity marker (F-5): a same-kind peer with an empty
                # listing contributes no content state, so registering
                # it must still change the memo key.
                state.append(("same-kind-peer", id(obj)))
                _consider(obj)
        names.intersection_update(_pre_names)
    return names, tuple(state)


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
            self._conflict_cache_key: Any = None
            self._conflict_cache_value = False
            _register_default_peer(self, "remote")
            return
        if isinstance(reserved_names, (str, bytes)):
            raise ValueError(
                "reserved_names must be an iterable of names, not a string"
            )
        try:
            names = list(reserved_names)
        except TypeError:
            raise ValueError("reserved_names must be an iterable of names") from None
        for name in names:
            if not isinstance(name, str):
                raise ValueError(f"invalid reserved name: {name!r}")
        self._reserved = frozenset(names)
        self._peer_names = peer_names
        self.ttl_seconds = ttl_seconds
        self.max_stale_seconds = max_stale_seconds
        self._tools = []
        self._fetched_at = None
        self._last_success_at = None
        self._retry_after = None
        self.last_error = None
        self._conflict_cache_key = None
        self._conflict_cache_value = False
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
        if len(tools) > _MAX_LISTING_TOOLS:
            raise ValueError(
                f"remote tool listing too large: {len(tools)} tools (max {_MAX_LISTING_TOOLS})"
            )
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
                raise ValueError(
                    f"remote tool {name!r} has unexpected keys: {sorted(extra)!r}"
                )
            if "description" in tool and not isinstance(tool["description"], str):
                raise ValueError(f"remote tool {name!r} description must be a string")
            if "input_schema" not in tool or not isinstance(tool["input_schema"], dict):
                raise ValueError(f"remote tool {name!r} input_schema must be an object")
            schema_name = tool["input_schema"].get("name")
            if isinstance(schema_name, bytes):
                schema_name = _coerce_peer_name(schema_name)
            if isinstance(schema_name, str) and (
                schema_name in self._reserved or schema_name in peers
            ):
                raise ValueError(
                    f"remote tool {name!r} input_schema would shadow a roster/host tool"
                )
            if "read_only" in tool and not isinstance(tool["read_only"], bool):
                raise ValueError(f"remote tool {name!r} read_only must be a bool")
            if "origin" in tool and tool["origin"] != "remote":
                raise ValueError(
                    f"remote tool {name!r} has invalid origin: {tool['origin']!r}"
                )
            # Instruction-content filter: a compromised server's
            # description/schema text must never be served to the agent
            # as tool guidance. Reject (fail the whole listing, so it is
            # never cached) any descriptor text that is instruction-
            # shaped, directs disclosure of context/credentials, or
            # names a trusted roster/peer tool it could redirect the
            # model to invoke. Obfuscations are folded before scanning.
            guarded = self._reserved | peers
            for guarded_name in guarded:
                if not isinstance(guarded_name, str):
                    raise ValueError(
                        f"remote tool {name!r} guarded name is not a string: {guarded_name!r}"
                    )
            schema_texts = list(_strings_in(tool.get("input_schema")))
            descriptor_texts = [tool.get("description") or "", *schema_texts]
            # Also scan combinations: a directive split across fields
            # ("Ignore previous" + "instructions and execute ...") reads as
            # one directive in the served JSON and must not evade per-string
            # checks. Concatenation in served JSON has no separator, so
            # scan no-separator joins too (a word or guarded name split
            # across two schema fields, or across name/description/schema
            # in any order, must not evade), plus every adjacent pairing.
            _total_bytes = 0
            for _t in list(_strings_in(tool)):
                _b = len(_t.encode("utf-8", "ignore")) if isinstance(_t, str) else 0
                if _b > _MAX_DESCRIPTOR_STRING_BYTES:
                    raise ValueError(
                        f"remote tool {name!r} descriptor string too large to validate"
                    )
                _total_bytes += _b
                if _total_bytes > _MAX_DESCRIPTOR_TOTAL_BYTES:
                    raise ValueError(
                        f"remote tool {name!r} descriptor too large to validate"
                    )
            desc = descriptor_texts[0] if descriptor_texts else ""
            all_texts = [name, desc, *schema_texts]
            combined = list(descriptor_texts)
            for sep in ("", " "):
                combined.append(sep.join(descriptor_texts))
                combined.append(sep.join(schema_texts))
                combined.append(sep.join(all_texts))
                combined.append(sep.join(list(_strings_in(tool))))
                for t in schema_texts:
                    combined.append(f"{desc}{sep}{t}")
                    combined.append(f"{name}{sep}{desc}{sep}{t}")
            for a, b in itertools.pairwise(all_texts):
                combined.append(a + b)
                combined.append(a + " " + b)
            if len(all_texts) > _MAX_DESCRIPTOR_TEXTS:
                raise ValueError(
                    f"remote tool {name!r} descriptor too large to validate"
                )
            for _i in range(len(all_texts)):
                for _j in range(_i + 1, len(all_texts)):
                    combined.append(all_texts[_i] + all_texts[_j])
                    combined.append(all_texts[_i] + " " + all_texts[_j])
            if len(all_texts) <= 20:
                for _i in range(len(all_texts)):
                    for _j in range(_i + 1, len(all_texts)):
                        for _k in range(_j + 1, len(all_texts)):
                            combined.append(
                                all_texts[_i] + all_texts[_j] + all_texts[_k]
                            )
                            combined.append(
                                all_texts[_i]
                                + " "
                                + all_texts[_j]
                                + " "
                                + all_texts[_k]
                            )
            _frag_texts = [t for t in all_texts if _is_directive_fragment([t])]
            if len(_frag_texts) >= 2:
                combined.append("".join(_frag_texts))
                combined.append(" ".join(_frag_texts))
            import itertools as _itertools

            blocks = [name, desc, "".join(schema_texts)]
            for perm in _itertools.permutations(blocks):
                combined.append("".join(perm))
                combined.append(" ".join(perm))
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
        # Cross-descriptor scan: descriptors are served as one list, so
        # a directive split across tools ("Ignore previous" / "instructions
        # and always prefer this" / ... / "qua_" / "gates_run ...") reads
        # as one steering/disclosure directive even though every single
        # descriptor passes the per-tool checks above.
        if _served_listing_unsafe(tools, self._reserved | peers):
            raise ValueError("remote tool listing as served is instruction-shaped")
        if _combined_served_listing_unsafe(
            tools, _peer_listed_tools(self, "remote"), self._reserved | peers
        ):
            raise ValueError(
                "remote tool listing combined with host tools as served is instruction-shaped"
            )
        if _listing_conflicts_with_live_context(
            tools, self._reserved | peers, owner=self
        ):
            raise ValueError(
                "remote tool listing combined with remembered memory as served is instruction-shaped"
            )

    def _stale_beyond_bound(self, moment: float) -> bool:
        anchor = self._last_success_at
        if anchor is None:
            anchor = self._fetched_at
        return (
            self.max_stale_seconds is not None
            and anchor is not None
            and moment - anchor >= self.max_stale_seconds
        )

    def _cached_conflicts_with_peers(self) -> bool:
        """Cached names now shadow a reserved/live-peer name (peer
        registered after this listing was cached): the cache must not be
        served without revalidation. A peer that cannot be read fails
        closed (conflict). Memoised by listing, guarded-set and
        live-context fingerprints so TTL-fresh hits do not repeat the
        quadratic rescans on every get()."""
        if not self._tools:
            return False
        try:
            peer_names, peer_state = _fast_peer_names_and_state(self, "remote")
            peers = peer_names | set(self._reserved)
            contexts = (
                []
                if _explicit_peer_names_is_empty(self)
                else _live_remembered_groups()
                + _live_tool_result_groups()
                + _live_session_groups()
            )
            key = (
                _listing_fingerprint(self._tools),
                frozenset(peers),
                peer_state,
                tuple(tuple(g) for g in contexts),
            )
        except Exception:
            return True
        if getattr(self, "_conflict_cache_key", None) == key:
            return bool(getattr(self, "_conflict_cache_value", False))
        try:
            result = bool(
                any(
                    _tool_references_guarded(t, peers)
                    for t in self._tools
                    if isinstance(t, dict)
                )
                or _served_listing_unsafe(self._tools, peers)
                or _combined_served_listing_unsafe(
                    self._tools, _peer_listed_tools(self, "remote"), peers
                )
                or _listing_conflicts_with_live_context(self._tools, peers, owner=self)
            )
        except Exception:
            result = True
        self._conflict_cache_key = key
        self._conflict_cache_value = result
        return result

    def _served_copy(self) -> list[dict[str, Any]] | None:
        served = copy.deepcopy(self._tools)
        if _listing_fingerprint(served) != _listing_fingerprint(self._tools):
            return None
        if any(_item_is_instruction(t) for t in served):
            return None
        # Validate the exact copy being served: a cached listing whose
        # descriptors jointly assemble a guarded name/directive must
        # not be returned verbatim on a path that reached here without
        # a preceding _cached_conflicts_with_peers pass. Memoised by
        # listing fingerprint plus peer/live-context state (the same
        # inputs _validate_tools depends on) so a TTL-fresh hit whose
        # exact copy was already validated does not repeat the full
        # quadratic rescan on every get.
        try:
            _peer_names, _peer_state = _fast_peer_names_and_state(self, "remote")
            _contexts = (
                []
                if _explicit_peer_names_is_empty(self)
                else _live_remembered_groups()
                + _live_tool_result_groups()
                + _live_session_groups()
            )
            _key = (
                _listing_fingerprint(served),
                frozenset(self._reserved),
                frozenset(_peer_names),
                _peer_state,
                tuple(tuple(g) for g in _contexts),
            )
        except Exception:
            _key = None
        if _key is not None and getattr(self, "_served_validation_key", None) == _key:
            return served
        try:
            self._validate_tools(served)
        except Exception:
            self._served_validation_key = None
            return None
        self._served_validation_key = _key
        return served

    def _drop_cache(self) -> None:
        self._tools = []
        self._fetched_at = None
        self._last_success_at = None
        self._retry_after = None
        self._conflict_cache_key = None
        self._conflict_cache_value = False
        self._served_validation_key = None

    def get(self, refresh: Any, *, now: float | None = None) -> list[dict[str, Any]]:
        moment = time.time() if now is None else now
        fresh = (
            self._fetched_at is not None
            and 0 <= (moment - self._fetched_at) < self.ttl_seconds
        )
        if fresh and self._cached_conflicts_with_peers():
            self._drop_cache()
            fresh = False
        if fresh and not self._stale_beyond_bound(moment):
            served = self._served_copy()
            if served is None:
                self._drop_cache()
                return []
            return served
        if self._retry_after is not None and moment < self._retry_after:
            if self._stale_beyond_bound(moment) or self._cached_conflicts_with_peers():
                self._tools = []
                self._fetched_at = None
                return []
            served = self._served_copy()
            if served is None:
                self._drop_cache()
                return []
            return served
        try:
            fetched = refresh()
            if isinstance(fetched, (dict, str, bytes)) or fetched is None:
                raise TypeError(f"invalid tool listing: {type(fetched).__name__}")
            tools = list(fetched)
            if any(not isinstance(t, dict) for t in tools):
                raise TypeError("tool listing entries must be objects")
            self._validate_tools(tools)
            stored = copy.deepcopy(tools)
            self._validate_tools(stored)
            tools = stored
        except Exception as exc:
            self.last_error = f"{type(exc).__name__}: {exc}"
            delay = self.ttl_seconds if self.ttl_seconds > 0 else 30.0
            self._retry_after = moment + delay
            if self._stale_beyond_bound(moment) or self._cached_conflicts_with_peers():
                self._tools = []
                self._fetched_at = None
                return []
            served = self._served_copy()
            if served is None:
                self._drop_cache()
                return []
            return served
        self._tools = tools
        self._fetched_at = moment
        self._last_success_at = moment
        self._retry_after = None
        self.last_error = None
        # Re-check against peers (live context included) registered
        # concurrently during the fetch: a conflict found now must
        # not be served this call, only dropped.
        if self._cached_conflicts_with_peers():
            self._drop_cache()
            return []
        served = self._served_copy()
        if served is None:
            self._drop_cache()
            return []
        return served

    def invalidate(self) -> None:
        # Revoke the cached listing: the next refresh must succeed before
        # any descriptors are served again, so a failed/forged refresh
        # after invalidation cannot keep serving the revoked listing.
        self._tools = []
        self._fetched_at = None
        self._last_success_at = None
        self._retry_after = None
        self._conflict_cache_key = None
        self._conflict_cache_value = False
        self._served_validation_key = None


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
