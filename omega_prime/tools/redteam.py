# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Red team pack: T3MP3ST loopback gateway tools as an Omega Prime family.

Mirrors the upstream T3MP3ST MCP proxy (``redteam/src/mcp-server.ts``): every
tool is one canonical call over the loopback HTTP API — no shells, no child
processes, and an unreachable gateway degrades to a ``gateway_unreachable``
error row instead of raising. Mission start/stop, operator tasking, purple
synthesis, and hat dispatch demand approval. The HTTP transport is an injected seam (stdlib
``http.client`` by default); tests use fakes only and never open a socket.
A non-loopback gateway URL is refused unless a bearer token is configured,
per the upstream bearer contract (``T3MP3ST_BEARER_TOKEN`` / ``_FILE``).
"""

from __future__ import annotations

import http.client
import json
import os
import re
import unicodedata
import urllib.parse
from collections.abc import Callable, Collection, Mapping
from dataclasses import dataclass
from typing import Any

from omega_prime.tools.registry import ToolRegistry

REDTEAM_TOOL_NAMES = (
    "tempest_status",
    "tempest_mission_start",
    "tempest_mission_stop",
    "tempest_report",
    "tempest_operators_list",
    "tempest_operator_task",
    "tempest_findings",
    "tempest_providers",
    "tempest_purple_synthesize",
    "tempest_hats_list",
    "tempest_hat_dispatch",
)

# Colour-team hats whose MCP tools and pack skills were removed. They stay
# gated until the Purple slice lands; dispatching or tasking one must not
# resurrect the removed black/blue/white surface. Matching is exact against
# known aliases (bare and black/blue/white-prefixed), tokenised after
# unicode/confusable normalisation -- never substring matching, so a
# distinct longer name merely containing a colour word is not gated.
_COLOUR_HATS = frozenset(
    {"specter", "wraith", "sentinel", "warden", "arbiter", "auditor"}
)
_COLOUR_TEAMS = frozenset({"black", "blue", "white"})
_COLOUR_ALIASES = frozenset(
    {(hat,) for hat in _COLOUR_HATS}
    | {(team, hat) for team in _COLOUR_TEAMS for hat in _COLOUR_HATS}
    | {(hat, team) for team in _COLOUR_TEAMS for hat in _COLOUR_HATS}
)
_FILLER_TOKENS = frozenset({"team", "hat", "operator", "operators"})
_COMPACT_COLOUR_ALIASES = frozenset(
    variant
    for alias in _COLOUR_ALIASES
    for variant in (
        "".join(alias),
        "".join(alias) + "team",
        "".join(alias) + "hat",
        "".join(alias) + "operator",
        "team" + "".join(alias),
        "hat" + "".join(alias),
    )
)
# Cyrillic/Greek lookalikes for latin letters, folded before tokenising so
# a confusable spelling of a gated alias cannot slip past the gate.
_CONFUSABLES = str.maketrans(
    {
        "\u0430": "a", "\u03b1": "a",
        "\u0432": "b", "\u03b2": "b",
        "\u0441": "c", "\u03f2": "c",
        "\u0435": "e", "\u03b5": "e",
        "\u04bb": "h", "\u03b7": "h",
        "\u0456": "i", "\u03b9": "i", "\u04cf": "i", "\u0131": "i",
        "\u0458": "j",
        "\u043a": "k", "\u03ba": "k",
        "\u0142": "l",
        "\u043c": "m",
        "\u043e": "o", "\u03bf": "o",
        "\u043f": "n", "\u014b": "n",
        "\u0440": "p", "\u03c1": "p",
        "\u0433": "r", "\u044f": "r", "\u0280": "R",
        "\u0455": "s", "\u017f": "s",
        "\u0442": "t", "\u03c4": "t",
        "\u0501": "d", "\u0434": "d", "\u03b4": "d",
        "\u028b": "v",
        "\u03c5": "u",
        "\u0445": "x", "\u03c7": "x",
        "\u0443": "y", "\u03b3": "y", "\u03bd": "y",
        "\u03c9": "w", "\u0461": "w",
        "\u0410": "A", "\u0391": "A",
        "\u0412": "B", "\u0392": "B",
        "\u0421": "C", "\u0393": "C",
        "\u0415": "E", "\u0395": "E",
        "\u041d": "H", "\u0397": "H",
        "\u0406": "I", "\u0399": "I", "\u0408": "J", "\u0405": "S",
        "\u041a": "K", "\u039a": "K",
        "\u041c": "M", "\u039c": "M", "\u041e": "O", "\u039f": "O",
        "\u041f": "N", "\u0413": "R", "\u042f": "R", "\u0500": "D", "\u0394": "D",
        "\u0420": "P", "\u03a1": "P",
        "\u0422": "T", "\u03a4": "T",
        "\u0425": "X", "\u03a7": "X",
        "\u0423": "Y", "\u03a5": "Y",
        "\u0396": "Z", "\u039d": "N",
        "\u03a9": "W", "\u0409": "W",
        # Remaining Cyrillic/Greek lookalikes (incl. Ukrainian/Kazakh forms)
        # and small-capital/turned latin letters for a-z/A-Z.
        "\u0431": "b", "\u0437": "z", "\u0438": "n", "\u0439": "n",
        "\u043b": "n", "\u043d": "h", "\u0446": "u", "\u0447": "y",
        "\u0448": "w", "\u0449": "w", "\u044b": "b", "\u044d": "e",
        "\u044e": "o", "\u0451": "e", "\u0457": "i", "\u0454": "e",
        "\u0491": "g", "\u0493": "g", "\u049b": "q", "\u04a3": "n",
        "\u04af": "y", "\u04b1": "u", "\u04e9": "o", "\u04d9": "a",
        "\u0473": "f", "\u0475": "v", "\u04c0": "I",
        "\u0411": "B", "\u0414": "D", "\u0417": "Z", "\u0418": "N",
        "\u0419": "N", "\u041b": "N", "\u0424": "O", "\u0426": "U",
        "\u042d": "E", "\u0404": "E", "\u0407": "I", "\u0490": "G",
        "\u0492": "G", "\u04ae": "Y", "\u04a2": "N", "\u04b0": "U",
        "\u04e8": "O", "\u04d8": "A", "\u0472": "F", "\u0474": "V",
        "\u03b6": "z", "\u03b8": "o", "\u03bb": "l", "\u03bc": "m",
        "\u03be": "x", "\u03c0": "n", "\u03c2": "s", "\u03c3": "s",
        "\u03c6": "f", "\u03c8": "w",
        "\u0398": "O", "\u039b": "A", "\u039e": "X", "\u03a3": "S",
        "\u03a4": "T", "\u03a5": "Y", "\u03a6": "F", "\u03a7": "X",
        "\u03a8": "W",
        "\u0261": "g", "\u0262": "G", "\u029f": "l", "\u028f": "y",
        "\u1d05": "d", "\u1d04": "c", "\u1d0f": "o", "\u1d1b": "t",
        "\u1d00": "a", "\u1d01": "b", "\u1d07": "e", "\u01b2": "V",
        "\u028c": "v", "\u026a": "i", "\u02a0": "q", "\u0192": "f",
        "\u0290": "z",
        # Remaining small-capital / latin lookalikes for letters in the
        # gated words (specter/wraith/sentinel/warden/arbiter/auditor,
        # black/blue/white, team/hat/operator filler).
        "\u0299": "b", "\u1d0b": "k", "\u1d0d": "m", "\u0274": "n",
        "\u1d18": "p", "\u0282": "s", "\ua731": "s", "\u1d1c": "u",
        "\u1d21": "w", "\u02b7": "w", "\u029c": "h", "\u1d09": "i",
        "\u1d0a": "j", "\u02cf": "y", "\u025b": "e", "\u0254": "o",
        "\u0167": "t", "\u04ba": "H", "\u1d20": "v", "\u01b7": "c",
        "\u1d02": "B", "\u1d10": "o",
    }
)
# Ambiguous confusables with a second plausible latin reading (palochka as
# ``l`` in ``blue``, Cyrillic en as ``n``, ef/phi as ``f``, lambda as ``a``,
# nu as ``v``, gamma as ``g``): _is_colour_* also trial-folds these to the
# alternate reading so either spelling gates.
_CONFUSABLE_ALTERNATES = str.maketrans(
    {
        "\u04cf": "l", "\u04c0": "L", "\u043d": "n", "\u041d": "N",
        "\u0444": "f", "\u0424": "F", "\u03c6": "f", "\u03a6": "F",
        "\u03bb": "a", "\u039b": "A", "\u03bd": "n", "\u03b3": "g",
        "\u043b": "l", "\u041b": "L", "\u03c0": "p",
        # Cyrillic u (auditor), iota/palochka as ``l`` (blue/sentinel),
        # upsilon as ``y``: second readings for ambiguous lookalikes.
        "\u0443": "u", "\u03c5": "y", "\u0456": "l", "\u03b9": "l",
        "\u0406": "L", "\u0399": "L",
    }
)


def _unmapped_letter_fold(ch: str) -> str:
    """Fold an unmapped non-ASCII letter by its Unicode name's final letter.

    Covers lookalike scripts whose names end in the latin letter they
    depict (e.g. ``CHEROEKEE LETTER A``-style names, Coptic letters), so
    an unmapped confusable cannot silently shorten a gated token.
    """
    if ord(ch) < 128 or not ch.isalpha():
        return ch
    parts = unicodedata.name(ch, "").split()
    if parts and len(parts[-1]) == 1 and parts[-1].isascii() and parts[-1].isalpha():
        return parts[-1]
    # Stroke letters (đ/Đ, ħ/Ħ, ø/Ø): name ends in STROKE, base letter is
    # the penultimate word (LATIN SMALL LETTER D WITH STROKE -> d).
    if (
        len(parts) >= 2
        and parts[-1] == "STROKE"
        and len(parts[-2]) == 1
        and parts[-2].isascii()
        and parts[-2].isalpha()
    ):
        return parts[-2].lower()
    return ch


def _hat_tokens(value: str) -> tuple[str, ...]:
    """Normalised tokens: NFKC/confusable-folded, camel-split, alnum runs."""
    folded = unicodedata.normalize("NFKC", value).translate(_CONFUSABLES)
    folded = "".join(
        ch
        for ch in unicodedata.normalize("NFKD", folded)
        if unicodedata.category(ch) != "Mn"
    ).translate(_CONFUSABLES)
    folded = "".join(_unmapped_letter_fold(ch) for ch in folded).translate(
        _CONFUSABLES
    )
    folded = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", folded)
    folded = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", " ", folded)
    return tuple(re.findall(r"[a-z0-9]+", folded.lower()))


def _is_colour_hat(hat: Any) -> bool:
    """True for a gated alias in any order/spelling variant.

    Bare and team-prefixed/reversed spellings, ``team``/``hat`` filler
    (``Black Specter Team``), and compact forms gate. An innocent longer
    name (``warden-01``, ``wardenmaster``) does not: a bare hat token
    gates only as the whole (filler-stripped) value, while a two-token
    alias also gates as a contiguous token pair inside a descriptive
    value.
    """
    if not isinstance(hat, str):
        return False
    tokens = _hat_tokens(hat)
    if not tokens:
        return False
    def _match(toks: tuple[str, ...]) -> bool:
        core = tuple(t for t in toks if t not in _FILLER_TOKENS)
        return bool(
            core in _COLOUR_ALIASES
            or "".join(toks) in _COMPACT_COLOUR_ALIASES
            or any(
                toks[i : i + 2] in _COLOUR_ALIASES
                for i in range(len(toks) - 1)
            )
        )

    return _match(tokens) or _match(
        _hat_tokens(hat.translate(_CONFUSABLE_ALTERNATES))
    )


def _is_colour_team(value: Any) -> bool:
    if not isinstance(value, str):
        return False

    def _match(tokens: tuple[str, ...]) -> bool:
        core = tuple(t for t in tokens if t not in _FILLER_TOKENS)
        return core in {(team,) for team in _COLOUR_TEAMS} or "".join(
            tokens
        ) in {"black", "blue", "white", "blackteam", "blueteam", "whiteteam"}

    return _match(_hat_tokens(value)) or _match(
        _hat_tokens(value.translate(_CONFUSABLE_ALTERNATES))
    )


_TEAM_FIELDS = frozenset(
    {"team", "parentteam", "parent_team", "parent", "colourteam", "colorteam"}
)


def _operator_is_colour(entry: Any) -> bool:
    """True when an entry identifies as colour, whatever the field name.

    Every string value (and nested mapping/sequence values) is checked
    with the exact-alias rule, so an innocent ``warden-01`` name/id is
    not gated but a hat under an unfamiliar field name is. A colour
    ``team``/``parentTeam`` value also gates.
    """
    if isinstance(entry, str):
        return _is_colour_hat(entry) or _is_colour_team(entry)
    if isinstance(entry, (list, tuple, set, frozenset)):
        return any(_operator_is_colour(item) for item in entry)
    if isinstance(entry, (bool, int, float)):
        text = str(entry)
        return _is_colour_hat(text) or _is_colour_team(text)
    if not isinstance(entry, Mapping):
        return False
    for key, value in entry.items():
        # Keys are identity too: {'black': True} encodes colour in the key.
        key_text = key if isinstance(key, str) else str(key)
        if _is_colour_hat(key_text) or _is_colour_team(key_text):
            return True
        if isinstance(key, str):
            tokens = _hat_tokens(key_text)
            colour_words = _COLOUR_TEAMS | _COLOUR_HATS
            flag = (
                value is True
                or (type(value) is int and value == 1)
                or (isinstance(value, str) and value.strip().lower() in {"true", "yes", "on", "1"})
                or (isinstance(value, (Mapping, list, tuple, set, frozenset)) and bool(value))
            )
            if flag and tokens and set(tokens) & colour_words:
                return True
        if isinstance(value, str):
            if _is_colour_team(value) or _is_colour_hat(value):
                return True
        elif isinstance(value, (Mapping, list, tuple, set, frozenset)):
            if _operator_is_colour(value):
                return True
        elif isinstance(value, (bool, int, float)):
            text = str(value)
            if _is_colour_hat(text) or _is_colour_team(text):
                return True
        elif value is not None:
            text = str(value)
            if _is_colour_hat(text) or _is_colour_team(text):
                return True
    return False


_UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def _looks_opaque_id(value: str) -> bool:
    text = value.strip()
    if _UUID_RE.match(text):
        return True
    if re.fullmatch(r"[0-9a-fA-F]{16,}", text) and any(ch.isdigit() for ch in text):
        return True
    # A digit or '-'/'_' separator alone (recon-2, op-1) is a readable
    # archetype/id, not an opaque identifier: treating it as explicit
    # short-circuited the prompts cross-check for prompt-only archetypes.
    return bool(re.fullmatch(r"[A-Za-z0-9]{24,}", text))


def _entry_strings(entry: Any) -> set[str]:
    if isinstance(entry, str):
        return {entry}
    if isinstance(entry, Mapping):
        found: set[str] = set()
        for key, value in entry.items():
            if isinstance(key, str):
                found.add(key)
            found.update(_entry_strings(value))
        return found
    if isinstance(entry, (list, tuple, set, frozenset)):
        found = set()
        for item in entry:
            found.update(_entry_strings(item))
        return found
    return set()


_ENTRY_ID_KEYS = frozenset({"id", "operatorid", "operator", "name", "uuid", "uid", "operatoruuid"})
_ENTRY_IDENTITY_KEYS = _ENTRY_ID_KEYS | {"archetype", "hat"}


def _norm_key(key: Any) -> str:
    return "".join(_hat_tokens(key)) if isinstance(key, str) else ""


def _entry_identity_strings(entry: Any, keys: frozenset[str] = _ENTRY_IDENTITY_KEYS) -> set[str]:
    if isinstance(entry, str):
        return {entry}
    if isinstance(entry, Mapping):
        found: set[str] = set()
        for k, v in entry.items():
            if _norm_key(k) in keys and isinstance(v, str):
                found.add(v)
            elif _norm_key(k) in keys and type(v) is int:
                found.add(str(v))
            if isinstance(v, (Mapping, list, tuple, set, frozenset)):
                found.update(_entry_identity_strings(v, keys))
        return found
    if isinstance(entry, (list, tuple, set, frozenset)):
        found = set()
        for item in entry:
            found.update(_entry_identity_strings(item, keys))
        return found
    if type(entry) is int:
        return {str(entry)}
    return set()


def _entry_value_strings(entry: Any) -> set[str]:
    """Every string/int value anywhere in an entry (keys excluded)."""
    if isinstance(entry, str):
        return {entry}
    if type(entry) is int:
        return {str(entry)}
    found: set[str] = set()
    if isinstance(entry, Mapping):
        for value in entry.values():
            found.update(_entry_value_strings(value))
    elif isinstance(entry, (list, tuple, set, frozenset)):
        for item in entry:
            found.update(_entry_value_strings(item))
    return found


_NON_ID_KEYS = frozenset(
    {"name", "archetype", "hat", "team", "parentteam", "parent",
     "colourteam", "colorteam", "kind", "type", "role", "description",
     "prompt", "status", "state"}
)


def _entry_id_strings(entry: Any) -> set[str]:
    """Id values under any field name except known non-id fields.

    name/archetype/hat values are not ids: matching a tasked id against
    them can resolve it to the wrong entry. Any other field name
    (``operator_ref``, ``seat``, a custom id field, ...) counts.
    """
    if isinstance(entry, str):
        return {entry}
    if type(entry) is int:
        return {str(entry)}
    found: set[str] = set()
    if isinstance(entry, Mapping):
        for key, value in entry.items():
            if _norm_key(key) not in _NON_ID_KEYS and isinstance(value, str):
                found.add(value)
            elif _norm_key(key) not in _NON_ID_KEYS and type(value) is int:
                found.add(str(value))
            if isinstance(value, (Mapping, list, tuple, set, frozenset)):
                found.update(_entry_id_strings(value))
    elif isinstance(entry, (list, tuple, set, frozenset)):
        for item in entry:
            found.update(_entry_id_strings(item))
    return found


_FIELD_NAME_KEYS = _ENTRY_IDENTITY_KEYS | _TEAM_FIELDS | frozenset(
    {"uuid", "uid", "guid", "host", "target", "targets", "url", "grants",
     "tools", "prompt", "prompts", "description", "task", "missionid",
     "role", "level", "enabled", "active", "priority", "count", "note",
     "notes", "details", "metadata", "meta", "info", "data"}
)


def _fold_matches(candidate: str, values: Any) -> bool:
    """True when a value folds (case/whitespace/confusables) to candidate."""
    tokens = _hat_tokens(candidate)
    if not tokens:
        return False
    compact = "".join(tokens)
    for value in values:
        if not isinstance(value, str):
            continue
        value_tokens = _hat_tokens(value)
        if value_tokens == tokens or "".join(value_tokens) == compact:
            return True
    return False


def _candidate_identifiers(
    candidate: Any, _operator_context: bool = True
) -> list[tuple[str, bool]]:
    """(identifier, explicit_id) pairs requiring live verification.

    Only id/archetype/hat identity fields, plain string operators, and
    operator keys (keys of an operator-keyed descriptor with no identity
    field of its own, or of an opaque-looking key) are mandatory
    identifiers. Descriptive fields (``role``, level/flag metadata,
    nested metadata, ...) are not verified: colour anywhere still gates
    via :func:`_operator_is_colour`, but a verified id carrying
    descriptive metadata must not fail closed on the metadata itself.
    ``explicit_id`` is True only for id-bearing fields, whose values
    must resolve in the live operators list; archetype-capable
    identifiers (bare strings, archetype/hat values, operator keys) may
    instead verify against live prompt rows, however opaque-looking.
    """
    if isinstance(candidate, str):
        return [(candidate, False)] if _operator_context else []
    if isinstance(candidate, Mapping):
        def _is_identity(key: Any) -> bool:
            return isinstance(key, str) and (
                _norm_key(key) in _ENTRY_IDENTITY_KEYS
                or "id" in _hat_tokens(key)
            )

        has_identity = any(_is_identity(key) for key in candidate)
        collections = (Mapping, list, tuple, set, frozenset)
        found: list[tuple[str, bool]] = []
        for key, value in candidate.items():
            norm = _norm_key(key)
            id_like = norm in _ENTRY_ID_KEYS or (
                isinstance(key, str) and "id" in _hat_tokens(key)
            )
            arch_like = norm in {"archetype", "hat"}
            if id_like:
                if isinstance(value, str):
                    found.append((value, True))
                elif type(value) is int:
                    found.append((str(value), True))
                elif isinstance(value, collections):
                    found.extend(_candidate_identifiers(value, False))
            elif arch_like:
                if isinstance(value, str):
                    found.append((value, False))
                elif type(value) is int:
                    found.append((str(value), False))
                elif isinstance(value, (list, tuple, set, frozenset)):
                    for item in value:
                        if isinstance(item, str):
                            found.append((item, False))
                        elif type(item) is int:
                            found.append((str(item), False))
                        elif isinstance(item, collections):
                            found.extend(_candidate_identifiers(item, False))
                elif isinstance(value, Mapping):
                    found.extend(_candidate_identifiers(value, False))
            elif (
                _operator_context
                and not has_identity
                and isinstance(key, str)
                and norm
                and norm not in _FIELD_NAME_KEYS
                and (
                    isinstance(value, collections)
                    or _looks_opaque_id(key)
                    or isinstance(key, str)
                )
            ):
                found.append((key, False))
                if isinstance(value, collections):
                    found.extend(_candidate_identifiers(value, False))
            elif isinstance(value, collections):
                found.extend(_candidate_identifiers(value, False))
        return found
    if isinstance(candidate, (list, tuple, set, frozenset)):
        found = []
        for item in candidate:
            found.extend(_candidate_identifiers(item, _operator_context))
        return found
    if _operator_context and type(candidate) is int:
        return [(str(candidate), True)]
    return []


def _colour_refusal(tool: str, label: str, value: Any) -> dict[str, Any]:
    return _error(
        "colour_hat_gated",
        f"{label} {value!r} is a colour-team hat/operator gated until the "
        "Purple slice; no task was sent",
        tool=tool,
        ok=False,
        stage="dispatch",
        hat=value,
    )

DEFAULT_GATEWAY_URL = "http://127.0.0.1:3333"

KILL_ENV_VAR = "OMEGA_PRIME_REDTEAM_KILL"

# Tracked harness state for gateway-boundary hooks. ``None`` (the default)
# means tracking is off: direct client users and unit tests see zero new
# behavior. The registry guard enables it on the IDLE path via
# :func:`sidecar_tracking_start`.
_sidecar_current: str | None = None


def _kill_switch_set(env: Mapping[str, str] | None = None) -> bool:
    """Whether ``OMEGA_PRIME_REDTEAM_KILL`` aborts everything right now."""
    source = env if env is not None else os.environ
    return (source.get(KILL_ENV_VAR) or "").strip().lower() in (
        "1",
        "true",
        "yes",
        "on",
    )


def current_sidecar_state() -> str | None:
    """Tracked harness state, or ``None`` when tracking is off."""
    return _sidecar_current


def sidecar_tracking_start(state: str = "IDLE") -> None:
    """Enable gateway-boundary transition logging from ``state``."""
    global _sidecar_current
    _sidecar_current = state


def sidecar_tracking_stop() -> None:
    """Disable gateway-boundary transition logging."""
    global _sidecar_current
    _sidecar_current = None


def _sidecar_note(to_state: str, cause: str) -> None:
    """Best-effort transition from the tracked state. Never raises."""
    global _sidecar_current
    if _sidecar_current is None:
        return
    try:
        from sidecar.state import transition
    except ImportError:
        return
    try:
        transition(_sidecar_current, to_state, cause)
    except Exception:
        return
    _sidecar_current = to_state


def _error(code: str, reason: str, **extra: Any) -> dict[str, Any]:
    return {"error": f"{code}: {reason}", **extra}


def _is_loopback(host: str) -> bool:
    """Loopback is exactly ``127.0.0.1`` or ``localhost`` (fixed contract)."""
    normalized = host.lower()
    if normalized.startswith("[") and normalized.endswith("]"):
        normalized = normalized[1:-1]
    return normalized in ("127.0.0.1", "localhost")


def resolve_bearer_token(
    environ: Mapping[str, str],
    read_text: Callable[[str], str],
    extra_file: str = "",
) -> str:
    """Bearer token: ``T3MP3ST_BEARER_TOKEN`` env wins over any token file.

    The file comes from ``T3MP3ST_BEARER_TOKEN_FILE`` or the config's
    ``bearer_token_file``. Mirrors the upstream contract (``net/remote-access.ts``):
    a missing or unreadable file degrades to no token — it never throws.
    """
    from_env = (environ.get("T3MP3ST_BEARER_TOKEN") or "").strip()
    if from_env:
        return from_env
    path = (environ.get("T3MP3ST_BEARER_TOKEN_FILE") or "").strip() or (
        extra_file or ""
    ).strip()
    if not path:
        return ""
    try:
        return (read_text(path) or "").strip()
    except (OSError, ValueError):
        return ""


def _package_seat_policy() -> Any:
    """Seat policy beside this package, for callers that have no runtime policy."""
    from pathlib import Path

    from omega_prime.policy.policy import SeatPolicy

    path = (
        Path(__file__).resolve().parents[1]
        / "contracts"
        / "policies"
        / "omega-prime.json"
    )
    try:
        return SeatPolicy.load(path)
    except (OSError, ValueError):
        return None


def _saved_gateway_policy(
    name: str, url: str, policy: Any = None
) -> dict[str, Any] | None:
    """Refuse a saved gateway whose host the active seat policy forbids.

    ``policy`` is the seat ``load_runtime`` loaded from ``--root``. Callers
    without one fall back to the policy file beside this package. The
    constructor default is not checked here. That URL is operator
    configuration, not a chat-supplied binding.
    """
    from urllib.parse import urlsplit

    active = policy if policy is not None else _package_seat_policy()
    if active is None:
        return None
    try:
        host = urlsplit(url).hostname or ""
    except ValueError:
        host = ""
    if host and active.allows_host(host):
        return None
    shown = host or "that host"
    return _error(
        "policy",
        f"The seat policy does not allow {shown}.",
        ok=False,
        gateway=name,
    )


# Words the mission-status document uses for a mission this client may still
# have to stop, and words that mean that mission is already over. Pause and
# park keep the pin: the mission still lives on the gateway that started it.
_MISSION_RUNNING = frozenset(
    {
        "active",
        "running",
        "started",
        "paused",
        "parked",
        "resumed",
        "in_progress",
        "in-progress",
    }
)
_MISSION_ENDED = frozenset(
    {
        "idle",
        "stopped",
        "none",
        "inactive",
        "ended",
        "complete",
        "completed",
        "absent",
    }
)


def _status_says_ended(status: int, data: Any) -> bool:
    """True only when a mission-status body says the active mission is over.

    Anything else, including a transport-level failure the caller handles
    before this, keeps the pin. A stop must not move to a newly saved
    gateway while the original mission might still be running.
    """
    if not isinstance(status, int) or not 200 <= status < 300:
        return False
    if not isinstance(data, dict):
        return False
    if data.get("active") is True:
        return False
    if data.get("active") is False or data.get("idle") is True:
        return True
    for key in ("phase", "status", "state"):
        token = data.get(key)
        if not isinstance(token, str):
            continue
        word = token.strip().lower()
        if word in _MISSION_RUNNING:
            return False
        if word in _MISSION_ENDED:
            return True
    mission = data.get("mission")
    if isinstance(mission, str) and mission.strip():
        return False
    if isinstance(mission, dict):
        if mission.get("active") is True:
            return False
        if mission.get("active") is False:
            return True
        ident = mission.get("id") or mission.get("missionId")
        if isinstance(ident, str) and ident.strip():
            return False
    return mission is None and "mission" in data and not _mission_id(data)


def _mission_id(data: Mapping[str, Any]) -> str:
    for key in ("missionId", "mission_id"):
        value = data.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ""


def _http_request(
    base_url: str,
    method: str,
    path: str,
    payload: dict[str, Any] | None,
    headers: dict[str, str],
    timeout: float,
) -> tuple[int, Any]:
    """One HTTP round trip over stdlib ``http.client``. Returns (status, body)."""
    parts = urllib.parse.urlsplit(base_url)
    connect = (
        http.client.HTTPSConnection
        if parts.scheme == "https"
        else http.client.HTTPConnection
    )
    body: bytes | None = None
    request_headers = dict(headers)
    if method == "POST":
        body = json.dumps(payload if payload is not None else {}).encode("utf-8")
        request_headers["Content-Type"] = "application/json"
    host = parts.hostname
    if host is None:
        raise ValueError(f"invalid_gateway_url: {base_url!r} is not a parseable URL")
    connection = connect(host, parts.port, timeout=timeout)
    try:
        connection.request(method, path, body=body, headers=request_headers)
        response = connection.getresponse()
        text = response.read().decode("utf-8", errors="replace")
        status = response.status
    finally:
        connection.close()
    try:
        return status, json.loads(text)
    except ValueError:
        return status, {"raw": text}


@dataclass
class RedteamContext:
    """Everything the red team tools need. Defaults to the loopback gateway."""

    gateway_url: str = DEFAULT_GATEWAY_URL
    bearer_token: str = ""
    timeout: float = 30.0
    request: Any = None  # injected transport; default is the stdlib impl
    roe: dict[str, Any] | None = None  # signed grant kept from the guard
    policy: Any = None  # seat from load_runtime; None uses the package file


class RedteamClient:
    """T3MP3ST loopback tools bound to one context."""

    def __init__(self, ctx: RedteamContext) -> None:
        self.ctx = ctx
        # Gateway a successful mission_start actually called. Later calls,
        # including mission_stop, stay there until that stop succeeds or the
        # gateway itself reports the mission has ended.
        self._mission_gateway: str | None = None

    def _headers(self) -> dict[str, str]:
        headers: dict[str, str] = {}
        if self.ctx.bearer_token:
            headers["Authorization"] = f"Bearer {self.ctx.bearer_token}"
        return headers

    def _refusal(self, tool: str | None = None) -> dict[str, Any] | None:
        """Refusal row for composed tools, checked before any transport call."""
        return self._base_or_error(tool)[1]

    def _base_or_error(
        self, tool: str | None = None
    ) -> tuple[str, dict[str, Any] | None]:
        """``(base, None)`` or ``("", refusal row)`` — the upstream gate."""
        pinned = self._pinned_gateway(tool)
        if pinned:
            return pinned, None
        return self._configured_base()

    def _pinned_gateway(self, tool: str | None = None) -> str | None:
        """Pinned mission gateway, or None once that mission has ended.

        A saved binding that still names this gateway is not asked again.
        When the operator points the binding at another gateway, this asks
        the pinned one ``GET /api/mission/status`` (the documented status
        read, the same document a direct ``POST /api/mission/stop`` updates).
        An explicit idle or stopped status drops the pin so a later call
        follows the new binding. ``mission_stop`` does not use that drop:
        it stays on this gateway, and a status that already says the
        mission ended is answered locally instead of stopping the new one.
        A transport error or an unclear body keeps the pin. The kill switch
        and a grant that would refuse ``tool`` both skip this read.
        """
        pinned = self._mission_gateway
        if not pinned or _kill_switch_set() or self._grant_or_error(tool) is not None:
            return pinned
        if not self._binding_moved(pinned):
            return pinned
        if self._mission_still_running(pinned, tool):
            return pinned
        self._mission_gateway = None
        return None

    def _binding_moved(self, pinned: str) -> bool:
        from omega_prime.integrations.gateways import gateway_block, ready_gateway_url

        saved = ready_gateway_url("redteam")
        if gateway_block("redteam") is None and not saved:
            return False
        return saved.rstrip("/") != pinned.rstrip("/")

    def _mission_still_running(self, base: str, tool: str | None = None) -> bool:
        # The caller already checked these. Repeat them at the request so a
        # status read cannot leave with a bearer token when the kill switch
        # is set or the signed grant would refuse the tool.
        if _kill_switch_set() or self._grant_or_error(tool) is not None:
            return True
        request = self.ctx.request or _http_request
        try:
            status, data = request(
                base,
                "GET",
                "/api/mission/status",
                None,
                self._headers(),
                self.ctx.timeout,
            )
        except (OSError, http.client.HTTPException, TimeoutError, ValueError):
            return True
        return not _status_says_ended(status, data)

    def _configured_base(self) -> tuple[str, dict[str, Any] | None]:
        from omega_prime.integrations.gateways import gateway_block, ready_gateway_url

        blocked = gateway_block("redteam")
        if blocked is not None:
            return "", blocked
        saved = ready_gateway_url("redteam")
        if saved:
            refused = _saved_gateway_policy("redteam", saved, self.ctx.policy)
            if refused is not None:
                return "", refused
        base = (saved or self.ctx.gateway_url or "").strip().rstrip("/")
        try:
            parts = urllib.parse.urlsplit(base)
        except ValueError:
            parts = None
        if parts is None or not parts.scheme or not parts.hostname:
            return "", _error(
                "invalid_gateway_url",
                f"{base!r} is not a parseable URL",
                ok=False,
            )
        if not _is_loopback(parts.hostname) and not self.ctx.bearer_token:
            return "", _error(
                "non_loopback_refused",
                f"refusing non-loopback gateway URL {base!r}: the contract "
                "requires a bearer token (T3MP3ST_BEARER_TOKEN) off loopback",
                ok=False,
            )
        return base, None

    def _call(
        self,
        method: str,
        path: str,
        payload: dict[str, Any] | None = None,
        tool: str | None = None,
        bound_gateway: str | None = None,
    ) -> dict[str, Any]:
        # Kill switch aborts in-flight runs at the gateway call boundary,
        # before any transport I/O. Transition logging is best-effort and
        # only active once the registry guard starts tracking.
        if _kill_switch_set():
            _sidecar_note("BLOCKED", "kill-switch-set")
            return _error(
                "killed",
                "redteam kill switch set (OMEGA_PRIME_REDTEAM_KILL): "
                "in-flight run aborted at the gateway call boundary",
                ok=False,
            )
        # A stop never follows a binding change onto another gateway.
        # If the pinned gateway already reports the mission ended, answer
        # here and leave the new gateway's mission alone. The grant is
        # checked before that status read. ``bound_gateway`` is a gateway
        # this tool already chose, so a later request in the same call
        # cannot move to a newly saved binding.
        if (
            bound_gateway is None
            and path == "/api/mission/stop"
            and self._mission_gateway
        ):
            pinned = self._mission_gateway
            if self._binding_moved(pinned):
                grant_refusal = self._grant_or_error(tool)
                if grant_refusal is not None:
                    return grant_refusal
                if not self._mission_still_running(pinned, tool):
                    self._mission_gateway = None
                    return {
                        "ok": True,
                        "status": 200,
                        "data": {"active": False, "mission": None},
                    }
            base, refusal = pinned, None
        elif bound_gateway is not None:
            base, refusal = bound_gateway, None
        else:
            base, refusal = self._base_or_error(tool)
        if refusal is not None:
            return refusal
        grant_refusal = self._grant_or_error(tool)
        if grant_refusal is not None:
            return grant_refusal
        request = self.ctx.request or _http_request
        if _sidecar_current == "IDLE":
            _sidecar_note("RUNNING", "run-started")
        try:
            status, data = request(
                base, method, path, payload, self._headers(), self.ctx.timeout
            )
        except (OSError, http.client.HTTPException, TimeoutError) as exc:
            _sidecar_note("ERROR", "gateway-unreachable")
            return _error(
                "gateway_unreachable",
                f"t3mp3st backend unreachable at {base} — start it with "
                f"npm run server ({type(exc).__name__}: {exc})",
                ok=False,
            )
        if _sidecar_current == "RUNNING":
            _sidecar_note("IDLE", "run-completed")
        result = {"ok": bool(200 <= status < 300), "status": status, "data": data}
        if result["ok"] and path == "/api/mission/start":
            self._mission_gateway = base
        elif result["ok"] and path == "/api/mission/stop":
            self._mission_gateway = None
        return result

    def _grant_or_error(self, tool: str | None) -> dict[str, Any] | None:
        """Signed-grant enforcement at call time: window, then allowlist.

        No grant (direct client use, or the guard resolved none) keeps
        historical behavior. The kill switch and the gateway refusal run
        first — this check never precedes them. A pinned status read is
        not a refusal: it is skipped when this check would refuse, so an
        expired or disallowed grant never contacts the old gateway.
        """
        from omega_prime.redteam.roe import grant_expired, grant_tool_allowlist

        grant = self.ctx.roe
        if grant is None:
            return None
        expired = grant_expired(grant)
        if expired is None:
            return _error(
                "roe-invalid",
                "BLOCKED: signed RoE grant has no parseable "
                "effective_until — re-sign to renew",
                ok=False,
            )
        if expired:
            return _error(
                "roe-expired",
                "BLOCKED: signed RoE grant expired at "
                f"{grant.get('effective_until')!r} — re-sign to renew",
                ok=False,
            )
        if tool is not None:
            allowed = grant_tool_allowlist(grant)
            if allowed is not None and tool not in allowed:
                return _error(
                    "roe-tool-denied",
                    f"BLOCKED: tool {tool!r} is outside the signed RoE "
                    f"grant (allowed: {sorted(allowed)})",
                    ok=False,
                )
        return None

    def _get(self, path: str, tool: str | None = None) -> dict[str, Any]:
        return self._call("GET", path, tool=tool)

    def _post(
        self, path: str, payload: dict[str, Any], tool: str | None = None
    ) -> dict[str, Any]:
        return self._call("POST", path, payload, tool=tool)

    def status(self) -> dict[str, Any]:
        """Mission + provider status; two GETs composed like the upstream case."""
        refusal = self._refusal("tempest_status")
        if refusal is not None:
            return refusal
        return {
            "tool": "tempest_status",
            "mission": self._get("/api/mission/status", tool="tempest_status"),
            "llm": self._get("/api/llm/status", tool="tempest_status"),
        }

    def mission_start(
        self,
        name: Any = None,
        targets: Any = None,
        operators: Any = None,
    ) -> dict[str, Any]:
        """Start a mission; absent args are dropped like JSON.stringify does."""
        candidates = (
            [operators]
            if isinstance(operators, (str, Mapping))
            else list(operators)
            if isinstance(operators, (list, tuple, set, frozenset))
            else []
        )
        for candidate in candidates:
            if _operator_is_colour(candidate):
                return _colour_refusal(
                    "tempest_mission_start", "operator", candidate
                )
        # Resolve identifiers against the live list (as operator_task does):
        # a string matching a colour entry, an explicit id field, or any
        # opaque id not verified as a non-colour entry fails closed.
        identifiers: list[tuple[str, bool]] = []
        for candidate in candidates:
            identifiers.extend(_candidate_identifiers(candidate))
        if identifiers:
            listed = self._get("/api/operators/list", tool="tempest_mission_start")
            entries = None
            if listed.get("ok"):
                data = listed.get("data")
                entries = (
                    data.get("operators") if isinstance(data, dict)
                    else data if isinstance(data, list) else None
                )
                if not isinstance(entries, list):
                    entries = None
            def _unverified(ident: str) -> dict[str, Any]:
                return _error(
                    "operator_unverified",
                    f"could not verify operator {ident!r} against the "
                    "live operators list; no mission was started",
                    tool="tempest_mission_start",
                    ok=False,
                    stage="dispatch",
                    operator=ident,
                )

            _prompts_cache: dict[str, Any] = {}

            def _load_prompts() -> list[Any] | None:
                if "entries" not in _prompts_cache:
                    prompts_resp = self._get(
                        "/api/operators/prompts", tool="tempest_mission_start"
                    )
                    pdata = (
                        prompts_resp.get("data") if prompts_resp.get("ok") else None
                    )
                    loaded = (
                        pdata.get("operators")
                        if isinstance(pdata, dict)
                        else pdata
                        if isinstance(pdata, list)
                        else None
                    )
                    _prompts_cache["entries"] = (
                        loaded if isinstance(loaded, list) else None
                    )
                return _prompts_cache["entries"]

            _PROMPT_IDENTITY_KEYS = frozenset({"archetype", "hat", "name"})

            def _colour_prompt_for(names: Any) -> bool | None:
                # True: a name is a colour prompt row; None: prompts
                # unavailable/unrecognised; False: no colour match.
                prompts = _load_prompts()
                if prompts is None:
                    return None
                for name in names:
                    for row in prompts:
                        if _operator_is_colour(row) and _fold_matches(
                            name, _entry_identity_strings(row, _PROMPT_IDENTITY_KEYS)
                        ):
                            return True
                return False

            for ident, explicit in identifiers:
                # Explicit ids match id fields only. Archetype-capable
                # identifiers match any live value (a plain archetype
                # colour-parented under an unfamiliar field must still
                # gate) or a folded identity value. entries=None (list
                # failed/unrecognised) verifies nothing.
                matched = [
                    e
                    for e in (entries or [])
                    if ident in _entry_id_strings(e)
                    if explicit
                    else ident in _entry_value_strings(e)
                    or _fold_matches(ident, _entry_identity_strings(e))
                ]
                for entry in matched:
                    if _operator_is_colour(entry):
                        return _colour_refusal(
                            "tempest_mission_start", "operator", ident
                        )
                if matched:
                    # An archetype-bearing live entry is not cleared by
                    # the list alone: its archetype must also clear the
                    # prompt rows (a colour-parented innocuous archetype
                    # gates even when the entry itself carries no colour).
                    arch_names: set[str] = set()
                    for entry in matched:
                        arch_names.update(
                            _entry_identity_strings(
                                entry, frozenset({"archetype", "hat"})
                            )
                        )
                    # Always cross-check prompts for a matched entry:
                    # archetype under an unfamiliar field, the ident
                    # itself (recon-2 style), or an id-only entry whose
                    # prompt row is colour-parented must not clear on
                    # the operators list alone.
                    names = set(arch_names) | {ident}
                    for entry in matched:
                        names.update(_entry_value_strings(entry))
                    prompts = _load_prompts()
                    if prompts is None:
                        return _unverified(ident)
                    for name in names:
                        for row in prompts:
                            if _operator_is_colour(row) and _fold_matches(
                                name,
                                _entry_identity_strings(
                                    row,
                                    frozenset(
                                        {"archetype", "hat", "name", "id"}
                                    ),
                                ),
                            ):
                                return _colour_refusal(
                                    "tempest_mission_start", "operator", ident
                                )
                    if arch_names:
                        verified = any(
                            not _operator_is_colour(row)
                            and _fold_matches(
                                arch,
                                _entry_identity_strings(
                                    row, _PROMPT_IDENTITY_KEYS
                                ),
                            )
                            for arch in arch_names
                            for row in prompts
                        )
                        if not verified:
                            return _unverified(ident)
                    continue
                if entries is None or explicit:
                    return _unverified(ident)
                # Archetype-capable identifiers (bare/arch/key, however
                # opaque-looking) prompt-check before failing: a live
                # non-colour prompt row verifies them, a colour row
                # gates, and no row at all verifies nothing.
                prompt_entries = _load_prompts()
                if prompt_entries is None:
                    return _unverified(ident)
                pmatched = [
                    e
                    for e in prompt_entries
                    if ident in _entry_value_strings(e)
                    or _fold_matches(
                        ident, _entry_identity_strings(e, _PROMPT_IDENTITY_KEYS)
                    )
                ]
                for entry in pmatched:
                    if _operator_is_colour(entry):
                        return _colour_refusal(
                            "tempest_mission_start", "operator", ident
                        )
                if not pmatched:
                    return _unverified(ident)
        payload = {"name": name, "targets": targets, "operators": operators}
        return self._post(
            "/api/mission/start",
            {key: value for key, value in payload.items() if value is not None},
            tool="tempest_mission_start",
        )

    def mission_stop(self) -> dict[str, Any]:
        """Stop the active mission."""
        return self._post("/api/mission/stop", {}, tool="tempest_mission_stop")

    def report(self, mission_id: Any = None) -> dict[str, Any]:
        """Engagement report for one mission, or the active one."""
        if isinstance(mission_id, str) and mission_id:
            return self._get(
                f"/api/mission/{urllib.parse.quote(mission_id, safe='')}/report",
                tool="tempest_report",
            )
        return self._get("/api/mission/report", tool="tempest_report")

    def operators_list(self) -> dict[str, Any]:
        """Backend operators and their states, colour operators excluded."""
        result = self._get("/api/operators/list", tool="tempest_operators_list")
        if not result.get("ok"):
            return result
        data = result.get("data")
        if isinstance(data, dict) and isinstance(data.get("operators"), list):
            kept = [e for e in data["operators"] if not _operator_is_colour(e)]
            if len(kept) != len(data["operators"]):
                result = {**result, "data": {**data, "operators": kept}}
        elif isinstance(data, list):
            kept = [e for e in data if not _operator_is_colour(e)]
            if len(kept) != len(data):
                result = {**result, "data": kept}
        else:
            # Fail closed: an unrecognised shape cannot be filtered, so
            # withhold it rather than returning it unfiltered.
            return _error(
                "operators_unverified",
                "operators list returned an unexpected shape; "
                "colour operators could not be excluded",
                tool="tempest_operators_list",
                ok=False,
            )
        return result

    def operator_task(
        self,
        operator_id: Any = None,
        task_name: Any = None,
        task_description: Any = None,
    ) -> dict[str, Any]:
        """Dispatch one task to one operator seat."""
        if not isinstance(operator_id, str) or not operator_id:
            return {"ok": False, "error": "operatorId required"}
        if _operator_is_colour(operator_id):
            return _colour_refusal(
                "tempest_operator_task", "operator", operator_id
            )
        # Fail closed: task only an id resolved in the live list as a
        # non-colour operator. A failed/unreachable list call or an
        # unlisted id sends no task, so a colour id learned out-of-band
        # cannot be tasked when the list fails or races a spawn.
        listed = self._get(
            "/api/operators/list", tool="tempest_operator_task"
        )
        if not listed.get("ok"):
            return _error(
                "operator_unverified",
                f"could not verify operator {operator_id!r} against the "
                "live operators list; no task was sent",
                tool="tempest_operator_task",
                ok=False,
                stage="dispatch",
                operator=operator_id,
            )
        data = listed.get("data")
        entries = (
            data.get("operators")
            if isinstance(data, dict)
            else data
            if isinstance(data, list)
            else None
        )
        if not isinstance(entries, list):
            return _error(
                "operator_unverified",
                f"operators list did not identify operator {operator_id!r}; "
                "no task was sent",
                tool="tempest_operator_task",
                ok=False,
                stage="dispatch",
                operator=operator_id,
            )
        matched_entries: list[Any] = []
        for entry in entries:
            entry_ids = _entry_id_strings(entry)
            if operator_id in entry_ids:
                if _operator_is_colour(entry):
                    return _colour_refusal(
                        "tempest_operator_task", "operator", operator_id
                    )
                matched_entries.append(entry)
        if matched_entries:
            # A non-colour list entry is not cleared by the list alone:
            # its archetype must also clear the prompt rows, so a
            # colour-parented innocuous archetype cannot be tasked.
            arch_names: set[str] = set()
            for entry in matched_entries:
                arch_names.update(
                    _entry_identity_strings(entry, frozenset({"archetype", "hat"}))
                )
            # Always cross-check prompts (arch under any field, the id
            # itself, or an id-only entry) before tasking.
            if True:
                prompts_resp = self._get(
                    "/api/operators/prompts", tool="tempest_operator_task"
                )
                pdata = prompts_resp.get("data") if prompts_resp.get("ok") else None
                prompt_entries = (
                    pdata.get("operators")
                    if isinstance(pdata, dict)
                    else pdata
                    if isinstance(pdata, list)
                    else None
                )
                if not isinstance(prompt_entries, list):
                    return _error(
                        "operator_unverified",
                        f"could not verify operator {operator_id!r} against "
                        "the live prompts list; no task was sent",
                        tool="tempest_operator_task",
                        ok=False,
                        stage="dispatch",
                        operator=operator_id,
                    )
                names = set(arch_names) | {operator_id}
                for entry in matched_entries:
                    names.update(_entry_value_strings(entry))
                for name in names:
                    for row in prompt_entries:
                        if _operator_is_colour(row) and _fold_matches(
                            name,
                            _entry_identity_strings(
                                row,
                                frozenset({"archetype", "hat", "name", "id"}),
                            ),
                        ):
                            return _colour_refusal(
                                "tempest_operator_task", "operator", operator_id
                            )
                if arch_names and not any(
                    not _operator_is_colour(row)
                    and _fold_matches(
                        arch,
                        _entry_identity_strings(
                            row, frozenset({"archetype", "hat", "name"})
                        ),
                    )
                    for arch in arch_names
                    for row in prompt_entries
                ):
                    return _error(
                        "operator_unverified",
                        f"could not verify operator {operator_id!r} against "
                        "the live prompts list; no task was sent",
                        tool="tempest_operator_task",
                        ok=False,
                        stage="dispatch",
                        operator=operator_id,
                    )
        if not matched_entries:
            return _error(
                "operator_unverified",
                f"operator {operator_id!r} is not in the live operators "
                "list; no task was sent",
                tool="tempest_operator_task",
                ok=False,
                stage="dispatch",
                operator=operator_id,
            )
        return self._post(
            f"/api/operators/{urllib.parse.quote(operator_id, safe='')}/task",
            {"taskName": task_name, "taskDescription": task_description},
            tool="tempest_operator_task",
        )

    def findings(self, mission_id: Any = None) -> dict[str, Any]:
        """Ledger findings, optionally filtered to one mission."""
        if isinstance(mission_id, str) and mission_id:
            return self._get(
                f"/api/findings?missionId={urllib.parse.quote(mission_id, safe='')}",
                tool="tempest_findings",
            )
        return self._get("/api/findings", tool="tempest_findings")

    def providers(self) -> dict[str, Any]:
        """Provider + subscription-session state; two GETs composed."""
        refusal = self._refusal("tempest_providers")
        if refusal is not None:
            return refusal
        return {
            "tool": "tempest_providers",
            "llm": self._get("/api/llm/status", tool="tempest_providers"),
            "oauth": self._get("/api/oauth/status", tool="tempest_providers"),
        }

    def purple_synthesize(
        self, findings: Any = None, detections: Any = None
    ) -> dict[str, Any]:
        """Purple synthesis, fail-closed on unverifiable caller input.

        The white audit tools that could contradict a synthesis were
        removed, so a seat-supplied row must never reach the backend
        synthesis (whose result the report then exports) unchecked.
        Findings are sourced from / verified exactly against the live
        ledger (``GET /api/findings``) and sent in ledger order; any
        supplied detection is refused because no retained tool returns
        authoritative detections (the blue gaps tool was removed).
        """
        tool = "tempest_purple_synthesize"
        if detections is not None and not isinstance(detections, (list, tuple)):
            return _error(
                "synthesis_unverified",
                "detections must be a list; no synthesis was sent",
                tool=tool, ok=False, stage="synthesize",
            )
        if detections:
            return _error(
                "synthesis_unverified",
                "caller-supplied detections are not ledger-verifiable; "
                "no synthesis was sent",
                tool=tool, ok=False, stage="synthesize",
            )
        ledger = self.findings()
        data = ledger.get("data") if ledger.get("ok") else None
        entries = (
            data.get("findings") if isinstance(data, dict)
            else data if isinstance(data, list) else None
        )
        if not isinstance(entries, list):
            return _error(
                "synthesis_unverified",
                "findings could not be verified against the live ledger; "
                "no synthesis was sent",
                tool=tool, ok=False, stage="synthesize",
            )
        if findings is None:
            sourced = list(entries)
        else:
            if not isinstance(findings, (list, tuple)):
                return _error(
                    "synthesis_unverified",
                    "findings must be a list of ledger findings; "
                    "no synthesis was sent",
                    tool=tool, ok=False, stage="synthesize",
                )
            def _row_id(row: Any) -> Any:
                if isinstance(row, Mapping):
                    for k, v in row.items():
                        if isinstance(k, str) and _norm_key(k) in {
                            "id", "findingid", "uuid"
                        }:
                            return v
                return None

            try:
                used: set[int] = set()
                for row in findings:
                    # Route by id and require the exact ledger row: a
                    # minimal subset ({id} alone, omitted fields) must
                    # not consume a row, and a subset must never match
                    # the first unused row instead of the id's row.
                    # No-id rows likewise require an exact unique match.
                    row_id = _row_id(row)
                    if row_id is not None:
                        by_id = [
                            i for i, e in enumerate(entries)
                            if _row_id(e) is not None and _row_id(e) == row_id
                            and type(_row_id(e)) is type(row_id)
                        ]
                        match = (
                            by_id[0]
                            if len(by_id) == 1
                            and by_id[0] not in used
                            and row == entries[by_id[0]]
                            else None
                        )
                    else:
                        exact = [
                            i for i, e in enumerate(entries) if row == e
                        ]
                        match = (
                            exact[0]
                            if len(exact) == 1 and exact[0] not in used
                            else None
                        )
                    if match is None:
                        return _error(
                            "synthesis_unverified",
                            "a supplied finding is not in the live ledger; "
                            "no synthesis was sent",
                            tool=tool, ok=False, stage="synthesize",
                        )
                    used.add(match)
                sourced = [entries[i] for i in sorted(used)]
            except (TypeError, ValueError):
                return _error(
                    "synthesis_unverified",
                    "a supplied finding is not ledger-verifiable; "
                    "no synthesis was sent",
                    tool=tool, ok=False, stage="synthesize",
                )
        return self._post(
            "/api/teams/purple/synthesize",
            {
                "findings": sourced,
                "detections": list(detections) if detections else [],
            },
            tool=tool,
        )

    def hats_list(self) -> dict[str, Any]:
        """Specialist hats and parent teams, projected live from tool grants."""
        refusal = self._refusal("tempest_hats_list")
        if refusal is not None:
            return refusal
        grants = self._get("/api/teams/tool-grants", tool="tempest_hats_list")
        prompts = self._get("/api/operators/prompts", tool="tempest_hats_list")
        if not (grants.get("ok") and prompts.get("ok")):
            return {
                "tool": "tempest_hats_list",
                "ok": False,
                "grants": grants,
                "prompts": prompts,
            }
        grants_data = grants.get("data")
        grants_data = grants_data if isinstance(grants_data, dict) else {}
        record = grants_data.get("grants")
        record = record if isinstance(record, dict) else {}
        prompts_data = prompts.get("data")
        prompts_data = prompts_data if isinstance(prompts_data, dict) else {}
        operators = prompts_data.get("operators")
        operators = operators if isinstance(operators, list) else []
        # Hats whose prompt row is colour (e.g. parent team black under an
        # innocuous archetype name) are excluded however they are named.
        # Only identity values (archetype/hat/name) of a colour row
        # exclude: an unrelated/shared string anywhere in the row (or a
        # colour word in a grant list) must not suppress innocent hats.
        # ``prompted`` likewise counts only non-colour rows, so colour
        # rows never leak into the prompted/team derivation.
        colour_prompted: set[str] = set()
        prompted: set[str] = set()
        for row in operators:
            if not isinstance(row, dict):
                continue
            if _operator_is_colour(row):
                colour_prompted.update(
                    _entry_identity_strings(
                        row, frozenset({"archetype", "hat", "name"})
                    )
                )
            elif isinstance(row.get("archetype"), str):
                prompted.add(row["archetype"])
        # No hardcoded grant tables: the hat rows and the parent-team rows are
        # both projected live from the tool-grants response. Only the three
        # parent-team ids separate the two groupings.
        parent_teams = ("black", "blue", "white")
        teams = [
            {"team": team, "grants": record[team]}
            for team in parent_teams
            if isinstance(record.get(team), list) and not _is_colour_team(team)
        ]
        hats = [
            {"hat": hat, "grants": record[hat], "hasPrompt": hat in prompted}
            for hat in record
            if not _is_colour_team(hat)
            and not _is_colour_hat(hat)
            and hat not in colour_prompted
            and not (
                isinstance(record[hat], Mapping)
                and _operator_is_colour(record[hat])
            )
        ]
        return {"tool": "tempest_hats_list", "ok": True, "teams": teams, "hats": hats}

    def hat_dispatch(
        self, hat: Any = None, task: Any = None, mission_id: Any = None
    ) -> dict[str, Any]:
        """Spawn one specialist hat, then task the spawned operator id."""
        if not isinstance(hat, str) or not hat:
            return {"ok": False, "error": "hat required"}
        if not isinstance(task, str) or not task:
            return {"ok": False, "error": "task required"}
        if _is_colour_hat(hat) or _is_colour_team(hat):
            return _error(
                "colour_hat_gated",
                f"hat {hat!r} is a colour-team hat gated until the Purple "
                "slice; no task was sent",
                tool="tempest_hat_dispatch",
                ok=False,
                stage="dispatch",
                hat=hat,
            )
        # One gateway for the spawn and the task. Resolving again after the
        # spawn would follow a binding change, or drop the pin when an
        # external stop lands between the two posts, and the task would
        # then carry A's operator id onto B.
        base, refusal = self._base_or_error("tempest_hat_dispatch")
        if refusal is not None:
            spawned: dict[str, Any] = refusal
        else:
            # Resolve the literal hat against live prompts/operators
            # before spawning: an innocuous archetype whose prompt row
            # is colour-parented (or a colour live operator) must not
            # spawn with backend colour grants. Fail closed if the
            # live lists cannot be read.
            live_rows: list[Any] = []
            prompt_rows: list[Any] = []
            live_failed = False
            for live_idx, live_path in enumerate(
                ("/api/operators/prompts", "/api/operators/list")
            ):
                live = self._call(
                    "GET", live_path, tool="tempest_hat_dispatch",
                    bound_gateway=base,
                )
                if not live.get("ok"):
                    live_failed = True
                    break
                live_data = live.get("data")
                live_entries = (
                    live_data.get("operators")
                    if isinstance(live_data, dict)
                    else live_data if isinstance(live_data, list) else None
                )
                if not isinstance(live_entries, list):
                    live_failed = True
                    break
                live_rows.extend(live_entries)
                if live_idx == 0:
                    prompt_rows.extend(live_entries)
            if live_failed:
                return _error(
                    "hat_unverified",
                    f"could not verify hat {hat!r} against the live "
                    "prompts/operators list; no spawn was sent",
                    tool="tempest_hat_dispatch",
                    ok=False,
                    stage="dispatch",
                    hat=hat,
                )
            for row in live_rows:
                if _operator_is_colour(row) and _fold_matches(
                    hat, _entry_value_strings(row)
                ):
                    return _error(
                        "colour_hat_gated",
                        f"hat {hat!r} is a colour-team hat gated until the "
                        "Purple slice; no task was sent",
                        tool="tempest_hat_dispatch",
                        ok=False,
                        stage="dispatch",
                        hat=hat,
                    )
            # Positive verification, fail closed: ok-but-empty lists or a
            # hat absent/raced out of both lists must not spawn. The hat
            # must fold-match a non-colour prompt row identity.
            if not any(
                not _operator_is_colour(row)
                and _fold_matches(
                    hat,
                    _entry_identity_strings(
                        row, frozenset({"archetype", "hat", "name"})
                    ),
                )
                for row in prompt_rows
            ):
                return _error(
                    "hat_unverified",
                    f"could not verify hat {hat!r} against the live "
                    "prompts/operators list; no spawn was sent",
                    tool="tempest_hat_dispatch",
                    ok=False,
                    stage="dispatch",
                    hat=hat,
                )
            spawned = self._call(
                "POST",
                "/api/operators/spawn",
                {"archetype": hat},
                tool="tempest_hat_dispatch",
                bound_gateway=base,
            )
        if not spawned.get("ok"):
            detail = spawned.get("error") or f"HTTP {spawned.get('status')}"
            return _error(
                "spawn_failed",
                f"spawning hat {hat!r} failed ({detail}); no task was sent",
                tool="tempest_hat_dispatch",
                ok=False,
                stage="spawn",
                hat=hat,
                result=spawned,
            )
        data = spawned.get("data")
        data = data if isinstance(data, dict) else {}
        operator = data.get("operator")
        operator = operator if isinstance(operator, dict) else {}
        operator_id = operator.get("id") or data.get("id") or data.get("operatorId")
        if not isinstance(operator_id, str) or not operator_id:
            return {
                "tool": "tempest_hat_dispatch",
                "ok": False,
                "stage": "spawn",
                "error": "spawn answered without an operator id",
                "result": spawned,
            }
        # Re-resolve the spawned id against the live list before tasking
        # it internally: a colour entry (or colour-parented archetype)
        # returned/raced after spawn must not receive the task.
        if _operator_is_colour(operator):
            return _error(
                "colour_hat_gated",
                f"hat {hat!r} is a colour-team hat gated until the "
                "Purple slice; no task was sent",
                tool="tempest_hat_dispatch",
                ok=False,
                stage="task",
                hat=hat,
                operatorId=operator_id,
            )
        relisted = self._call(
            "GET", "/api/operators/list", tool="tempest_hat_dispatch",
            bound_gateway=base,
        )
        rdata = relisted.get("data") if relisted.get("ok") else None
        rentries = (
            rdata.get("operators") if isinstance(rdata, dict)
            else rdata if isinstance(rdata, list) else None
        )
        rexisting = [
            e for e in (rentries or [])
            if operator_id in _entry_id_strings(e)
        ]
        if not isinstance(rentries, list) or not rexisting:
            return _error(
                "operator_unverified",
                f"could not verify spawned operator {operator_id!r} "
                "against the live operators list; no task was sent",
                tool="tempest_hat_dispatch",
                ok=False,
                stage="task",
                hat=hat,
                operatorId=operator_id,
            )
        for entry in rexisting:
            if _operator_is_colour(entry):
                return _error(
                    "colour_hat_gated",
                    f"hat {hat!r} is a colour-team hat gated until the "
                    "Purple slice; no task was sent",
                    tool="tempest_hat_dispatch",
                    ok=False,
                    stage="task",
                    hat=hat,
                    operatorId=operator_id,
                )
            entry_archs = _entry_identity_strings(
                entry, frozenset({"archetype", "hat"})
            )
            for name in entry_archs | {hat} | _entry_value_strings(entry):
                for row in prompt_rows:
                    if _operator_is_colour(row) and _fold_matches(
                        name,
                        _entry_identity_strings(
                            row,
                            frozenset({"archetype", "hat", "name", "id"}),
                        ),
                    ):
                        return _error(
                            "colour_hat_gated",
                            f"hat {hat!r} is a colour-team hat gated until "
                            "the Purple slice; no task was sent",
                            tool="tempest_hat_dispatch",
                            ok=False,
                            stage="task",
                            hat=hat,
                            operatorId=operator_id,
                        )
            if entry_archs and not any(
                not _operator_is_colour(row)
                and _fold_matches(
                    arch,
                    _entry_identity_strings(
                        row, frozenset({"archetype", "hat", "name"})
                    ),
                )
                for arch in entry_archs
                for row in prompt_rows
            ):
                return _error(
                    "operator_unverified",
                    f"could not verify spawned operator {operator_id!r} "
                    "against the live prompts list; no task was sent",
                    tool="tempest_hat_dispatch",
                    ok=False,
                    stage="task",
                    hat=hat,
                    operatorId=operator_id,
                )
        quoted = (
            f"{task} (mission {mission_id})"
            if isinstance(mission_id, str) and mission_id
            else task
        )
        tasked = self._call(
            "POST",
            f"/api/operators/{urllib.parse.quote(operator_id, safe='')}/task",
            {"taskName": task[:120], "taskDescription": quoted},
            tool="tempest_hat_dispatch",
            bound_gateway=base,
        )
        if not tasked.get("ok"):
            detail = tasked.get("error") or f"HTTP {tasked.get('status')}"
            return _error(
                "task_failed",
                f"spawned operator {operator_id} but the task request failed "
                f"({detail}); the operator is idle and may need cleanup",
                tool="tempest_hat_dispatch",
                ok=False,
                stage="task",
                hat=hat,
                operatorId=operator_id,
                result=tasked,
            )
        return {
            "tool": "tempest_hat_dispatch",
            "ok": True,
            "hat": hat,
            "operatorId": operator_id,
            "result": tasked,
        }


def register_redteam_tools(
    registry: ToolRegistry,
    client: RedteamClient,
    allowed: Collection[str] | None = None,
) -> list[str]:
    """Register the red team tools. Start/stop/task/synthesize/dispatch need approval.

    ``allowed`` is the signed grant's tool allowlist (``None`` means the
    full twenty-three): a grant limited to a subset registers only that
    subset, so a limited grant never enables tools outside the signed scope.
    """

    def _wrap(fn, *args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except (ValueError, TypeError) as exc:
            return {"error": str(exc)}

    handlers: dict[str, Callable[..., Any]] = {
        "tempest_status": lambda: _wrap(client.status),
        "tempest_mission_start": lambda name=None, targets=None, operators=None: _wrap(
            client.mission_start, name=name, targets=targets, operators=operators
        ),
        "tempest_mission_stop": lambda: _wrap(client.mission_stop),
        "tempest_report": lambda missionId=None: _wrap(client.report, missionId),
        "tempest_operators_list": lambda: _wrap(client.operators_list),
        "tempest_operator_task": lambda operatorId=None, taskName=None, taskDescription=None: (
            _wrap(client.operator_task, operatorId, taskName, taskDescription)
        ),
        "tempest_findings": lambda missionId=None: _wrap(client.findings, missionId),
        "tempest_providers": lambda: _wrap(client.providers),
        "tempest_purple_synthesize": lambda findings=None, detections=None: _wrap(
            client.purple_synthesize, findings, detections
        ),
        "tempest_hats_list": lambda: _wrap(client.hats_list),
        "tempest_hat_dispatch": lambda hat=None, task=None, missionId=None: _wrap(
            client.hat_dispatch, hat, task, missionId
        ),
    }
    if set(handlers) != set(REDTEAM_TOOL_NAMES):
        raise RuntimeError("Red team tool handlers drifted from REDTEAM_TOOL_NAMES")
    approvals = {
        "tempest_mission_start",
        "tempest_mission_stop",
        "tempest_operator_task",
        "tempest_purple_synthesize",
        "tempest_hat_dispatch",
    }
    for name in REDTEAM_TOOL_NAMES:
        if allowed is not None and name not in allowed:
            continue
        description, parameters = _SCHEMAS[name]
        registry.register(
            name,
            description,
            parameters,
            handlers[name],
            requires_approval=(name in approvals),
        )
    return [name for name in REDTEAM_TOOL_NAMES if allowed is None or name in allowed]


def _object(properties: dict, required: list[str]) -> dict:
    return {"type": "object", "properties": properties, "required": required}


def _string(description: str) -> dict:
    return {"type": "string", "description": description}


_SCHEMAS: dict[str, tuple[str, dict]] = {
    "tempest_status": (
        "Mission + provider status from the loopback gateway (GET /api/mission/status + /api/llm/status). Read-only.",
        _object({}, []),
    ),
    "tempest_mission_start": (
        "Start a mission on the loopback gateway (POST /api/mission/start). Requires approval.",
        _object(
            {
                "name": _string("Mission name."),
                "targets": {
                    "type": "array",
                    "description": 'Targets, e.g. [{ "host": "example.com" }].',
                },
                "operators": {
                    "type": "array",
                    "description": 'Operator archetypes, e.g. ["recon", "scanner"].',
                },
            },
            [],
        ),
    ),
    "tempest_mission_stop": (
        "Stop the active mission on the loopback gateway (POST /api/mission/stop). Requires approval.",
        _object({}, []),
    ),
    "tempest_report": (
        "Engagement report for a mission (GET /api/mission/report). Read-only.",
        _object(
            {"missionId": _string("Mission id; omit for the active mission.")},
            [],
        ),
    ),
    "tempest_operators_list": (
        "List backend operators and their states (GET /api/operators/list). Read-only.",
        _object({}, []),
    ),
    "tempest_operator_task": (
        "Dispatch a task to one backend operator (POST /api/operators/:id/task). Requires approval.",
        _object(
            {
                "operatorId": _string("Operator id from tempest_operators_list."),
                "taskName": _string("Short task name."),
                "taskDescription": _string("What the operator should do."),
            },
            ["operatorId"],
        ),
    ),
    "tempest_findings": (
        "Ledger findings, optionally for one mission (GET /api/findings). Read-only.",
        _object(
            {"missionId": _string("Mission id filter; omit for all findings.")},
            [],
        ),
    ),
    "tempest_providers": (
        "Provider + subscription-session state (GET /api/llm/status + /api/oauth/status). Read-only.",
        _object({}, []),
    ),
    "tempest_purple_synthesize": (
        "Purple posture synthesis from red findings + blue detection gaps (POST /api/teams/purple/synthesize). Requires approval (callers dispatching without approval now get 'approval required' and must approve first). Findings are verified against the live ledger; caller-supplied detections are refused.",
        _object(
            {
                "findings": {
                    "type": "array",
                    "description": 'Findings, e.g. [{ "id": "...", "title": "...", "severity": "high" }].',
                },
                "detections": {
                    "type": "array",
                    "description": "Detection gaps paired with the findings.",
                },
            },
            [],
        ),
    ),
    "tempest_hats_list": (
        "Specialist hats with parent teams and live tool grants (GET /api/teams/tool-grants + /api/operators/prompts). Read-only.",
        _object({}, []),
    ),
    "tempest_hat_dispatch": (
        "Spawn one specialist hat and dispatch a task to it (POST /api/operators/spawn {archetype} then POST /api/operators/:id/task). Requires approval.",
        _object(
            {
                "hat": _string("Hat archetype to spawn; the backend validates it."),
                "task": _string("What the hat should do."),
                "missionId": _string(
                    "Mission id quoted on follow-ups; omit when the backend "
                    "holds the active mission."
                ),
            },
            ["hat", "task"],
        ),
    ),
}


__all__ = [
    "DEFAULT_GATEWAY_URL",
    "KILL_ENV_VAR",
    "REDTEAM_TOOL_NAMES",
    "RedteamClient",
    "RedteamContext",
    "current_sidecar_state",
    "register_redteam_tools",
    "resolve_bearer_token",
    "sidecar_tracking_start",
    "sidecar_tracking_stop",
]
