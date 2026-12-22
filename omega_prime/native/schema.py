"""Golden-schema export of the PR #149 contract types.

Python is the canonical side of the binding contract (pyo3-contract.md
C-2): :func:`export_schema` introspects the landed dataclasses and
enums in ``omega_prime/agent/conversation_loop.py`` and describes them
in a small JSON-shaped document. The Rust mirrors in
``rust-core/crates/omega-core`` export the same document; the committed
golden file (``contract_schema.golden.json``, generated from this
export) is diffed against both by
``omega_prime/tests/test_native_contract_schema.py`` — drift on either
side fails the build.

Type vocabulary: ``string``, ``integer``, ``number``, ``boolean``,
``object``, ``any``, or the name of a contract enum (``RunState``,
``PromptStatus``). A field is ``optional`` when its type admits ``None``
or its default is ``None`` — the Rust export applies the same rule.
"""

from __future__ import annotations

import dataclasses
import enum
import types
import typing
from typing import Any

from omega_prime.agent.conversation_loop import (
    AgentEvent,
    PromptItem,
    PromptStatus,
    RunState,
    StreamDelta,
)

#: Version of the binding contract. Must match
#: ``omega_core::types::CONTRACT_VERSION``; a mismatch is refused
#: fail-closed to the pure-Python fallback.
CONTRACT_VERSION = "1.0"

#: The event-kind vocabulary both engines emit, with the detail keys
#: each kind carries (in emission order). This table is the canonical
#: declaration; ``omega_core::types::EVENT_VOCABULARY`` mirrors it and
#: the golden-schema test diffs the two.
EVENT_DETAILS: dict[str, list[str]] = {
    "prompt_queued": ["item_id", "prompt_kind"],
    "prompt_started": ["item_id", "prompt_kind"],
    "prompt_done": ["item_id"],
    "prompt_failed": ["item_id", "error"],
    "prompt_cancelled": ["item_id", "error"],
    "run_paused": [],
    "run_resumed": [],
    "run_finished": ["reason", "cancelled"],
}

_SCALARS: dict[Any, str] = {
    str: "string",
    int: "integer",
    float: "number",
    bool: "boolean",
    dict: "object",
}


def _type_name(hint: Any) -> tuple[str, bool]:
    """Map a type hint to (schema type name, admits-None)."""
    origin = typing.get_origin(hint)
    if origin is typing.Union or isinstance(hint, types.UnionType):
        args = typing.get_args(hint)
        non_none = [a for a in args if a is not type(None)]
        if len(non_none) == 1 and len(args) > 1:
            name, _ = _type_name(non_none[0])
            return name, True
        return "any", len(non_none) < len(args)
    if hint is typing.Any:
        return "any", False
    if hint in _SCALARS:
        return _SCALARS[hint], False
    if origin is dict:
        return "object", False
    if isinstance(hint, type) and issubclass(hint, enum.Enum):
        return hint.__name__, False
    return "any", False


def _dataclass_schema(cls: type) -> dict[str, Any]:
    hints = typing.get_type_hints(cls)
    fields: list[dict[str, Any]] = []
    for f in dataclasses.fields(cls):
        name, optional = _type_name(hints[f.name])
        if f.default is None:
            optional = True
        entry: dict[str, Any] = {"name": f.name, "type": name}
        if optional:
            entry["optional"] = True
        fields.append(entry)
    return {"kind": "dataclass", "fields": fields}


def _enum_schema(cls: type[enum.Enum]) -> dict[str, Any]:
    return {"kind": "enum", "values": [str(m.value) for m in cls]}


def export_schema() -> dict[str, Any]:
    """Describe the contract types as the golden-schema document."""
    return {
        "contract_version": CONTRACT_VERSION,
        "types": {
            "RunState": _enum_schema(RunState),
            "PromptStatus": _enum_schema(PromptStatus),
            "PromptItem": _dataclass_schema(PromptItem),
            "AgentEvent": _dataclass_schema(AgentEvent),
            "StreamDelta": _dataclass_schema(StreamDelta),
        },
        "events": {kind: list(keys) for kind, keys in EVENT_DETAILS.items()},
    }
