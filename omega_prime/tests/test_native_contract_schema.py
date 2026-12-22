"""Golden-schema drift check for the native-core binding contract.

Python is canonical (pyo3-contract.md C-2): the committed golden file
is generated from ``omega_prime.native.schema.export_schema()``, and
both the Python export and the Rust mirror
(``omega_core::schema::contract_schema``, served by the shim as
``omega_prime._native.contract_schema()``) are diffed against it.
Drift on either side fails here, in the normal suite.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from omega_prime.native.schema import export_schema

GOLDEN_PATH = (
    Path(__file__).resolve().parent.parent / "native" / "contract_schema.golden.json"
)


def _golden() -> dict:
    return json.loads(GOLDEN_PATH.read_text(encoding="utf-8"))


def test_python_export_matches_golden():
    assert export_schema() == _golden()


def test_golden_covers_the_whole_contract_surface():
    golden = _golden()
    assert golden["contract_version"] == "1.0"
    assert set(golden["types"]) == {
        "RunState",
        "PromptStatus",
        "PromptItem",
        "AgentEvent",
        "StreamDelta",
    }
    assert set(golden["events"]) == {
        "prompt_queued",
        "prompt_started",
        "prompt_done",
        "prompt_failed",
        "prompt_cancelled",
        "run_paused",
        "run_resumed",
        "run_finished",
    }


@pytest.mark.native
def test_rust_schema_matches_golden():
    native = pytest.importorskip(
        "omega_prime._native", reason="native core not built in this environment"
    )
    assert native.contract_schema() == _golden()
