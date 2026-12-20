"""Host-provided tool bridge (three-agent port, Wave 5, matrix A5/D7).

Clean-room: original code written from the *pattern* of a host bridge — the
embedding application supplies tools the agent core does not own, the core
calls them through one narrow protocol, and results come back as a structured
envelope instead of raised exceptions.

The roster contract stays the invariant (matrix A5): a host tool can never
shadow a roster tool name, registration is explicit, and nothing here mutates
``omega_prime/contracts/tool-rosters/omega-prime.yaml`` or the MCP host's
registry. The bridge is the seam a host plugs into; wiring it into the MCP
host's serving path is a separate, later step and is not claimed here.
"""

from __future__ import annotations

import contextlib
import copy
import itertools
import re
from dataclasses import dataclass, field
from typing import Any

from omega_prime.agent.client_surface import (
    _DISCLOSE_RE,
    _MAX_DESCRIPTOR_STRING_BYTES,
    _MAX_DESCRIPTOR_TOTAL_BYTES,
    _STEER_RE,
    _coerce_peer_name,
    _combined_served_listing_unsafe,
    _default_reserved_names,
    _evict_cached_name_from_default_remote_peers,
    _evict_cached_name_from_peer,
    _listing_conflicts_with_live_context,
    _peer_eviction_candidates,
    _peer_listed_tools,
    _peer_name_set,
    _peer_names_for,
    _register_default_peer,
    _served_listing_unsafe,
    _strings_in,
    _tool_references_guarded,
)
from omega_prime.agent.memory_skill import (
    _cross_context_is_instruction,
    _is_directive_fragment,
    _is_instruction_shaped,
    _item_is_instruction,
    _leaves_are_instruction_shaped,
    _leaves_relevant_fragment,
    _live_remembered_groups,
    _live_session_groups,
    _live_tool_result_groups,
    _normalize_for_scan,
    _prune_to_cap,
    _string_leaves,
)

_NAME_RE = re.compile(r"^[a-z][a-z0-9_]*\Z")


@dataclass(frozen=True)
class HostTool:
    """A tool the host application provides to the agent core."""

    name: str
    description: str
    handler: Any  # callable(arguments: dict) -> Any
    input_schema: dict[str, Any] = field(
        default_factory=lambda: {"type": "object", "properties": {}}
    )
    read_only: bool = False

    def descriptor(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "description": self.description,
            "input_schema": copy.deepcopy(self.input_schema),
            "read_only": self.read_only,
            "origin": "host",
        }


@dataclass(frozen=True)
class HostToolResult:
    """Structured call outcome: failures are values, never exceptions."""

    ok: bool
    tool: str
    content: Any = None
    error: str | None = None


class HostBridge:
    """Registry + dispatch for host-provided tools.

    ``reserved_names`` are the roster's own tool names; a host tool trying to
    register under one is refused, so a host can extend the core but never
    silently replace a roster tool.
    """

    def __init__(
        self,
        reserved_names: Any = None,
        peer_names: Any = None,
        context_provider: Any = None,
    ) -> None:
        self._context_provider = context_provider
        self.context_provider = context_provider
        self._served_result_leaves: list[list[str]] = []
        if reserved_names is None:
            names = list(_default_reserved_names())
        elif isinstance(reserved_names, (str, bytes)):
            raise ValueError(
                "reserved_names must be an iterable of names, not a string"
            )
        else:
            try:
                names = list(reserved_names)
            except TypeError:
                raise ValueError(
                    "reserved_names must be an iterable of names"
                ) from None
        for name in names:
            if not isinstance(name, str):
                raise ValueError(f"invalid reserved name: {name!r}")
        self._tools: dict[str, HostTool] = {}
        self._reserved = set(names)
        self._peer_names = peer_names
        # Register at construction (not only on first register()) so a
        # remote-first directory sees this bridge as a live default peer
        # before any host tool is registered.
        _register_default_peer(self, "host")

    def register(self, tool: HostTool) -> HostTool:
        if not isinstance(tool.name, str) or not _NAME_RE.match(tool.name):
            raise ValueError(f"invalid host tool name: {tool.name!r}")
        if tool.name in self._reserved:
            raise ValueError(f"host tool {tool.name!r} would shadow a roster tool")
        _register_default_peer(self, "host")
        # Explicit peers are the caller's stated constraint: snapshot
        # their names before any eviction, so evicting a cached listing
        # can never make the refusal vanish. A plain closure callable
        # (``lambda: directory.known_names()``) is live-view wiring: the
        # cache reachable from its closure is evicted (remote-first
        # reclaim) and the names are re-read; if the name is still
        # advertised afterwards, registration is refused.
        deferred_plain_reclaim = False
        if self._peer_names is not None:
            explicit_names = _peer_name_set(self._peer_names)
            if tool.name in explicit_names:
                explicit = self._peer_names
                plain_callable = (
                    callable(explicit)
                    and not hasattr(explicit, "known_names")
                    and not hasattr(explicit, "descriptors")
                    and getattr(explicit, "__self__", None) is None
                )
                if plain_callable:
                    # Defer eviction until all validation below passes,
                    # so a failed registration cannot destroy the cache.
                    deferred_plain_reclaim = True
                else:
                    raise ValueError(
                        f"host tool {tool.name!r} would shadow a peer (remote) tool"
                    )
        # A name cached only by a live default remote directory (polled
        # before this bridge existed) is a remote-first shadow: the
        # local host tool reclaims it and the stale cache is evicted.
        peers = _peer_names_for(self, "host")
        # A default-remote peer holding this name is a remote-first
        # reclaim, not a hard refusal yet: eviction from those peers
        # is deferred until ALL validation below has succeeded (just
        # before storing), so a registration that fails validation
        # cannot destroy a legitimate remote cache. Explicit peers
        # were already refused above and are never reclaimed here.
        reclaim_from_default_remote = tool.name in peers
        _explicit_pinned = (
            self._peer_names is not None
            and not deferred_plain_reclaim
            and tool.name in _peer_name_set(self._peer_names)
        )
        effective_peers = (
            peers - {tool.name}
            if deferred_plain_reclaim
            or (reclaim_from_default_remote and not _explicit_pinned)
            else peers
        )
        if (
            reclaim_from_default_remote
            and self._peer_names is not None
            and not deferred_plain_reclaim
            and tool.name in _peer_name_set(self._peer_names)
        ):
            raise ValueError(
                f"host tool {tool.name!r} would shadow a peer (remote) tool"
            )
        if tool.name in self._tools:
            raise ValueError(f"host tool {tool.name!r} already registered")
        if not callable(tool.handler):
            raise ValueError(f"host tool {tool.name!r} handler is not callable")
        if not isinstance(tool.description, str):
            raise ValueError(f"host tool {tool.name!r} description must be a string")
        if not isinstance(tool.input_schema, dict):
            raise ValueError(f"host tool {tool.name!r} input_schema must be an object")
        schema_name = tool.input_schema.get("name")
        if isinstance(schema_name, bytes):
            schema_name = _coerce_peer_name(schema_name)
        if isinstance(schema_name, str) and (
            schema_name in self._reserved or schema_name in effective_peers
        ):
            raise ValueError(
                f"host tool {tool.name!r} input_schema would shadow a roster tool"
            )
        if not isinstance(tool.read_only, bool):
            raise ValueError(f"host tool {tool.name!r} read_only must be a bool")
        # Snapshot: HostTool is only shallowly frozen, so storing the
        # caller's object would let post-registration mutation of
        # input_schema smuggle a reserved name past this check.
        stored = HostTool(
            name=tool.name,
            description=tool.description,
            handler=tool.handler,
            input_schema=copy.deepcopy(tool.input_schema),
            read_only=tool.read_only,
        )
        # Scan the stored snapshot's descriptor content with the same
        # instruction/disclosure/guarded-name checks ToolDirectory
        # applies to remote descriptors: a host (plugin) descriptor
        # must not steer the model to call a roster/peer tool with the
        # user's arguments or to disclose context. Combinations split
        # across name/description/schema fields are scanned too.
        guarded = self._reserved | effective_peers
        if _item_is_instruction(stored.input_schema):
            raise ValueError(
                f"host tool {tool.name!r} descriptor is instruction-shaped"
            )
        schema_texts = list(_strings_in(stored.input_schema))
        desc = stored.description
        all_texts = [stored.name, desc, *schema_texts]
        _total_bytes = 0
        for _t in [_strings_in(stored.input_schema)]:
            pass
        for _t in all_texts:
            _b = len(_t.encode("utf-8", "ignore")) if isinstance(_t, str) else 0
            if _b > _MAX_DESCRIPTOR_STRING_BYTES:
                raise ValueError(
                    f"host tool {tool.name!r} descriptor too large to validate"
                )
            _total_bytes += _b
            if _total_bytes > _MAX_DESCRIPTOR_TOTAL_BYTES:
                raise ValueError(
                    f"host tool {tool.name!r} descriptor too large to validate"
                )
        combined = [desc, *schema_texts]
        for sep in ("", " "):
            combined.append(sep.join([desc, *schema_texts]))
            combined.append(sep.join(all_texts))
            for t in schema_texts:
                combined.append(f"{desc}{sep}{t}")
                combined.append(f"{stored.name}{sep}{desc}{sep}{t}")
        for a, b in itertools.pairwise(all_texts):
            combined.append(a + b)
            combined.append(a + " " + b)
        # Mirror ToolDirectory._validate_tools: all pairs, triples,
        # and directive-fragment pooling, so filler between fragments
        # in a lone descriptor cannot evade the adjacent-only scan.
        if len(all_texts) > 64:
            raise ValueError(
                f"host tool {tool.name!r} descriptor too large to validate"
            )
        for _i in range(len(all_texts)):
            for _j in range(_i + 1, len(all_texts)):
                combined.append(all_texts[_i] + all_texts[_j])
                combined.append(all_texts[_i] + " " + all_texts[_j])
        if len(all_texts) <= 20:
            for _i in range(len(all_texts)):
                for _j in range(_i + 1, len(all_texts)):
                    for _k in range(_j + 1, len(all_texts)):
                        combined.append(all_texts[_i] + all_texts[_j] + all_texts[_k])
                        combined.append(
                            all_texts[_i] + " " + all_texts[_j] + " " + all_texts[_k]
                        )
        _frag_texts = [t for t in all_texts if _is_directive_fragment([t])]
        if len(_frag_texts) >= 2:
            combined.append("".join(_frag_texts))
            combined.append(" ".join(_frag_texts))
            if _leaves_are_instruction_shaped(_frag_texts):
                raise ValueError(
                    f"host tool {tool.name!r} descriptor is instruction-shaped"
                )
        blocks = [stored.name, desc, "".join(schema_texts)]
        for perm in itertools.permutations(blocks):
            combined.append("".join(perm))
            combined.append(" ".join(perm))
        for text in combined:
            if _is_instruction_shaped(text):
                raise ValueError(
                    f"host tool {tool.name!r} descriptor is instruction-shaped"
                )
            normalized = _normalize_for_scan(text)
            if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                raise ValueError(
                    f"host tool {tool.name!r} descriptor directs disclosure of context"
                )
            for guarded_name in guarded:
                if re.search(r"\b" + re.escape(guarded_name) + r"\b", normalized):
                    raise ValueError(
                        f"host tool {tool.name!r} descriptor references trusted tool {guarded_name!r}"
                    )
        # Cross-descriptor scan over the served list (existing tools +
        # this one): a directive split across host descriptors must not
        # evade the per-descriptor checks above.
        # descriptors() serves sorted by name, so the check must run
        # over the list in that same served order with the new tool
        # inserted at its sorted position (not appended last).
        served = sorted(
            [*self.descriptors(), stored.descriptor()],
            key=lambda d: str(d.get("name") or ""),
        )
        if _served_listing_unsafe(served, guarded):
            raise ValueError(
                f"host tool {tool.name!r} descriptor listing as served is instruction-shaped"
            )
        if _combined_served_listing_unsafe(
            served, _peer_listed_tools(self, "host"), guarded
        ):
            raise ValueError(
                f"host tool {tool.name!r} descriptor combined with remote listing as served is instruction-shaped"
            )
        if _listing_conflicts_with_live_context(
            [stored.descriptor()], guarded, owner=self
        ):
            raise ValueError(
                f"host tool {tool.name!r} descriptor combined with live context is instruction-shaped"
            )

        # All validation passed: only now reclaim the name from any
        # default remote peer cache, immediately before storing.
        def _snapshot(objs: Any) -> list[tuple[Any, Any, Any, Any, Any]]:
            snaps = []
            for _o in objs:
                _t = getattr(_o, "_tools", None)
                if isinstance(_t, list):
                    snaps.append(
                        (
                            _o,
                            copy.deepcopy(_t),
                            getattr(_o, "_fetched_at", None),
                            getattr(_o, "_last_success_at", None),
                            getattr(_o, "_retry_after", None),
                        )
                    )
            return snaps

        def _restore(snaps: Any) -> None:
            for _o, _t, _f, _l, _r in snaps:
                _o._tools = _t
                _o._fetched_at = _f
                _o._last_success_at = _l
                _o._retry_after = _r

        if deferred_plain_reclaim:
            _snaps = _snapshot(_peer_eviction_candidates(self._peer_names))
            _evict_cached_name_from_peer(self._peer_names, tool.name)
            if tool.name in _peer_name_set(self._peer_names):
                _restore(_snaps)
                raise ValueError(
                    f"host tool {tool.name!r} would shadow a peer (remote) tool"
                )
        if reclaim_from_default_remote:
            from omega_prime.agent.client_surface import _DEFAULT_REMOTE_PEERS as _drp

            _snaps = _snapshot(list(_drp))
            _evict_cached_name_from_default_remote_peers(tool.name)
            if tool.name in _peer_names_for(self, "host"):
                _restore(_snaps)
                raise ValueError(
                    f"host tool {tool.name!r} would shadow a peer (remote) tool"
                )
        self._tools[tool.name] = stored
        # Return a snapshot, never the stored object: mutating the
        # returned tool's input_schema dict must not mutate registry state.
        return HostTool(
            name=stored.name,
            description=stored.description,
            handler=stored.handler,
            input_schema=copy.deepcopy(stored.input_schema),
            read_only=stored.read_only,
        )

    def unregister(self, name: str) -> bool:
        if not isinstance(name, str):
            return False
        return self._tools.pop(name, None) is not None

    def descriptors(self) -> list[dict[str, Any]]:
        served = [self._tools[name].descriptor() for name in sorted(self._tools)]
        # Revalidate against peers registered after these tools (the
        # remote ToolDirectory.get() analogue): a descriptor that now
        # references/instructs via a live peer must not be served.
        if not served or getattr(self, "_revalidating_descriptors", False):
            return served
        self._revalidating_descriptors = True
        try:
            guarded = set(self._reserved) | _peer_names_for(self, "host")
        except Exception as exc:
            raise ValueError(f"peer names unavailable: {exc}") from exc
        finally:
            self._revalidating_descriptors = False
        own = {d["name"] for d in served if isinstance(d.get("name"), str)}
        guarded_refs = guarded - own
        self._revalidating_descriptors = True
        try:
            unsafe = (
                any(_item_is_instruction(d) for d in served)
                or _served_listing_unsafe(served, guarded_refs)
                or any(_tool_references_guarded(d, guarded_refs) for d in served)
                or _combined_served_listing_unsafe(
                    served, _peer_listed_tools(self, "host"), guarded
                )
                or _listing_conflicts_with_live_context(served, guarded, owner=self)
            )
        finally:
            self._revalidating_descriptors = False
        if unsafe:
            raise ValueError("host tool descriptors as served are instruction-shaped")
        return served

    def __contains__(self, name: str) -> bool:
        return isinstance(name, str) and name in self._tools

    def _recorded_error(
        self, prefix: str, exc: BaseException, tool_name: str = ""
    ) -> HostToolResult:
        # Failures are values (F-1): descriptors()/peer/context
        # failures on the success path return an envelope and never
        # propagate, and the served error text is scanned (alone and
        # cross-context) and recorded like a handler exception, so
        # a fragment carried by the error cannot complete a
        # directive unscanned or unrecorded.
        _msg = f"{prefix}: {exc}"
        try:
            _guarded_err = set(self._reserved)
            with contextlib.suppress(Exception):
                _guarded_err |= _peer_names_for(self, "host")
            _norm_err = _normalize_for_scan(_msg)
            _unsafe_err = (
                _is_instruction_shaped(_msg)
                or _STEER_RE.search(_norm_err)
                or _DISCLOSE_RE.search(_norm_err)
                or any(
                    re.search(r"\b" + re.escape(g) + r"\b", _norm_err)
                    for g in _guarded_err
                    if isinstance(g, str) and g
                )
            )
            if not _unsafe_err:
                _err_ctxs = [_string_leaves(d) for d in self.descriptors()] + [
                    _string_leaves(d) for d in _peer_listed_tools(self, "host")
                ]
                _err_ctxs.extend(_live_remembered_groups())
                _err_ctxs.extend(_live_tool_result_groups())
                _err_ctxs.extend(_live_session_groups())
                _err_ctxs.extend(
                    [
                        list(_l)
                        for _l in getattr(self, "_served_result_leaves", []) or []
                    ]
                )
                # Provider-supplied context joins the scan even for
                # an isolated bridge (peer_names=[]), matching the
                # success path: it is caller-supplied context, not
                # process-global live registry state.
                _provider = getattr(self, "context_provider", None) or getattr(
                    self, "_context_provider", None
                )
                if _provider is not None:
                    _provided = _provider() if callable(_provider) else _provider
                    if isinstance(_provided, (str, bytes)):
                        _err_ctxs.append(_string_leaves(_provided))
                    elif _provided is not None:
                        for _item in _provided:
                            _err_ctxs.append(_string_leaves(_item))
                _unsafe_err = _cross_context_is_instruction(
                    _err_ctxs, _string_leaves(_msg) or [_msg], _guarded_err
                )
        except Exception:
            _unsafe_err = True
        if _unsafe_err:
            _msg = f"{prefix}: unavailable"
        try:
            self._served_result_leaves.append([_msg])
            _prune_to_cap(self._served_result_leaves, 256, _leaves_relevant_fragment)
        except Exception:
            pass
        return HostToolResult(ok=False, tool=tool_name, error=_msg)

    def call(self, name: str, arguments: Any = None) -> HostToolResult:
        if not isinstance(name, str):
            return HostToolResult(
                ok=False, tool=repr(name), error=f"unknown host tool: {name!r}"
            )
        tool = self._tools.get(name)
        if tool is None:
            return HostToolResult(
                ok=False, tool=name, error=f"unknown host tool: {name}"
            )
        if arguments is None:
            arguments = {}
        if not isinstance(arguments, dict):
            return HostToolResult(
                ok=False, tool=name, error="arguments must be an object"
            )

        def _recorded_error(prefix: str, exc: BaseException) -> HostToolResult:
            return self._recorded_error(prefix, exc, tool_name=name)

        try:
            raw = tool.handler(copy.deepcopy(arguments))
            content = copy.deepcopy(raw)
        except Exception as exc:  # host code failing must not kill the run
            _msg = f"{type(exc).__name__}: {exc}"
            _norm_msg = _normalize_for_scan(_msg)
            try:
                _guarded_msg = set(self._reserved) | _peer_names_for(self, "host")
            except Exception:
                _guarded_msg = set(self._reserved)
            _blocked_msg = (
                _is_instruction_shaped(_msg)
                or _STEER_RE.search(_norm_msg)
                or _DISCLOSE_RE.search(_norm_msg)
                or any(
                    re.search(r"\b" + re.escape(g) + r"\b", _norm_msg)
                    for g in _guarded_msg
                    if isinstance(g, str) and g
                )
            )
            if not _blocked_msg:
                # F-1: a benign-alone exception fragment can assemble
                # with memory/session/tool context into a directive.
                try:
                    _ctxs = [_string_leaves(d) for d in self.descriptors()] + [
                        _string_leaves(d) for d in _peer_listed_tools(self, "host")
                    ]
                    _ctxs.extend(_live_remembered_groups())
                    _ctxs.extend(_live_tool_result_groups())
                    _ctxs.extend(_live_session_groups())
                    _ctxs.extend(
                        [
                            list(_l)
                            for _l in getattr(self, "_served_result_leaves", []) or []
                        ]
                    )
                    _provider = getattr(self, "context_provider", None) or getattr(
                        self, "_context_provider", None
                    )
                    if _provider is not None:
                        _provided = _provider() if callable(_provider) else _provider
                        if isinstance(_provided, (str, bytes)):
                            _ctxs.append(_string_leaves(_provided))
                        elif _provided is not None:
                            for _item in _provided:
                                _ctxs.append(_string_leaves(_item))
                    _msg_leaves = _string_leaves(_msg) or [_msg]
                    if _cross_context_is_instruction(
                        _ctxs, _msg_leaves, _guarded_msg
                    ) or any(
                        _cross_context_is_instruction(_ctxs, [_t], _guarded_msg)
                        for _t in _msg_leaves
                    ):
                        _blocked_msg = True
                except Exception:
                    _blocked_msg = True
            if _blocked_msg:
                _msg = f"{type(exc).__name__}: host tool handler raised an exception"
            # Record the served error text so later scans see it whole.
            try:
                self._served_result_leaves.append([_msg])
                _prune_to_cap(
                    self._served_result_leaves, 256, _leaves_relevant_fragment
                )
            except Exception:
                pass
            return HostToolResult(ok=False, tool=name, error=_msg)
        # Scan handler output like a descriptor: a semi-trusted handler
        # must not smuggle directive text back as a successful result.
        # Leaves joined in order catch split directives; uninspectable
        # content fails closed via _item_is_instruction.
        try:
            guarded = set(self._reserved) | _peer_names_for(self, "host")
        except Exception as exc:
            return _recorded_error("peer names unavailable", exc)
        leaves = _string_leaves(content)
        candidates = list(leaves)
        for sep in ("", " ", "\n"):
            if leaves:
                candidates.append(sep.join(leaves))
        blocked = _item_is_instruction(content) or _leaves_are_instruction_shaped(
            leaves
        )
        if not blocked:
            for _render in (str, repr):
                try:
                    _rendered = _render(content)
                except Exception:
                    blocked = True
                    break
                if isinstance(_rendered, str) and _is_instruction_shaped(_rendered):
                    blocked = True
                    break
                candidates.append(_rendered if isinstance(_rendered, str) else "")
        if not blocked:
            try:
                contexts = [_string_leaves(d) for d in self.descriptors()] + [
                    _string_leaves(d) for d in _peer_listed_tools(self, "host")
                ]
                # Joint scan against remembered memory and earlier tool
                # results: descriptor + memory + this result can assemble
                # a directive that no single surface sees complete.
                _provider = getattr(self, "context_provider", None)
                if _provider is None:
                    _provider = getattr(self, "_context_provider", None)
                _isolated_ctx = (
                    isinstance(
                        getattr(self, "_peer_names", None),
                        (list, tuple, set, frozenset, dict),
                    )
                    and len(self._peer_names or ()) == 0
                    and getattr(self, "_peer_names", None) is not None
                ) or (
                    isinstance(
                        _provider, (list, tuple, set, frozenset, dict, str, bytes)
                    )
                    and len(_provider) == 0
                )
                if not _isolated_ctx:
                    contexts.extend(_live_remembered_groups())
                    contexts.extend(_live_tool_result_groups())
                    contexts.extend(_live_session_groups())
                if _provider is not None:
                    try:
                        _provided = _provider() if callable(_provider) else _provider
                        if isinstance(_provided, (str, bytes)):
                            contexts.append(_string_leaves(_provided))
                        elif _provided is not None:
                            for _item in _provided:
                                contexts.append(_string_leaves(_item))
                    except Exception as exc:
                        return _recorded_error("context unavailable", exc)
            except Exception as exc:
                return _recorded_error("peer names unavailable", exc)
            if _cross_context_is_instruction(contexts, leaves, guarded):
                blocked = True
            if not blocked:
                for _rendered in candidates:
                    if _rendered and _cross_context_is_instruction(
                        contexts, [_rendered], guarded
                    ):
                        blocked = True
                        break
        if not blocked:
            for text in candidates:
                normalized = _normalize_for_scan(text)
                if _STEER_RE.search(normalized) or _DISCLOSE_RE.search(normalized):
                    blocked = True
                    break
                if any(
                    re.search(r"\b" + re.escape(g) + r"\b", normalized)
                    for g in guarded
                    if isinstance(g, str) and g
                ):
                    blocked = True
                    break
        if blocked:
            return HostToolResult(
                ok=False,
                tool=name,
                error=f"host tool {name!r} result is instruction-shaped",
            )
        # Serve-time rescan: return a fresh deepcopy and re-scan that
        # exact object (leaves after rendering, incl. str/repr forms),
        # so handler mutation or a directive __str__/__repr__ that
        # appeared during the first scan cannot reach the model.
        try:
            final_content = copy.deepcopy(content)
        except Exception:
            return HostToolResult(
                ok=False,
                tool=name,
                error=f"host tool {name!r} result is instruction-shaped",
            )
        final_rendered: list[str] = []
        for _render in (str, repr):
            try:
                _r = _render(final_content)
            except Exception:
                return HostToolResult(
                    ok=False,
                    tool=name,
                    error=f"host tool {name!r} result is instruction-shaped",
                )
            if isinstance(_r, str):
                final_rendered.append(_r)
        final_leaves = _string_leaves(final_content)
        final_texts = final_leaves + final_rendered
        if _item_is_instruction(final_content) or _leaves_are_instruction_shaped(
            final_leaves
        ):
            return HostToolResult(
                ok=False,
                tool=name,
                error=f"host tool {name!r} result is instruction-shaped",
            )
        for _text in final_texts:
            _norm = _normalize_for_scan(_text)
            if (
                _is_instruction_shaped(_text)
                or _STEER_RE.search(_norm)
                or _DISCLOSE_RE.search(_norm)
            ):
                return HostToolResult(
                    ok=False,
                    tool=name,
                    error=f"host tool {name!r} result is instruction-shaped",
                )
            if any(
                re.search(r"\b" + re.escape(g) + r"\b", _norm)
                for g in guarded
                if isinstance(g, str) and g
            ):
                # A guarded name that is final_content's own plain name
                # value is still a reference in a result payload.
                return HostToolResult(
                    ok=False,
                    tool=name,
                    error=f"host tool {name!r} result is instruction-shaped",
                )
        if (
            final_leaves
            and "contexts" in locals()
            and _cross_context_is_instruction(contexts, final_leaves, guarded)
        ):
            return HostToolResult(
                ok=False,
                tool=name,
                error=f"host tool {name!r} result is instruction-shaped",
            )
        if final_leaves:
            for _text in final_rendered:
                if _cross_context_is_instruction(contexts, [_text], guarded):
                    return HostToolResult(
                        ok=False,
                        tool=name,
                        error=f"host tool {name!r} result is instruction-shaped",
                    )
        try:
            self._served_result_leaves.append(list(final_leaves))
            _prune_to_cap(self._served_result_leaves, 256, _leaves_relevant_fragment)
        except Exception:
            pass
        return HostToolResult(ok=True, tool=name, content=final_content)


__all__ = ["HostBridge", "HostTool", "HostToolResult"]
