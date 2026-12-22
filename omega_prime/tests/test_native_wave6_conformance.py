"""Conformance: the Wave 6 native port (row O-3), two engines, one
protocol.

Speculative execution bookkeeping (`SpeculativeLedger`) and the
output budget (`OutputBudget`) run unchanged against the pure-Python
fallback and, when the compiled module is present, the Rust core
through the PyO3 shim. Both engines must produce identical outcomes —
including the negative-cap `ValueError` message — because the fallback
is a supported configuration, not a degradation (pyo3-contract.md
§6/§7). These are the same mechanics the production harness now runs
on (`harness.SpeculativeCache`, `budget.OutputBudget` delegate here).
"""

from __future__ import annotations

from typing import Any

import pytest

from omega_prime.native import fallback as fb

IMPLS: list[dict[str, Any]] = [
    {
        "SpeculativeLedger": fb.FallbackSpeculativeLedger,
        "OutputBudget": fb.FallbackOutputBudget,
    }
]

try:
    from omega_prime.native import native_impl as ni

    IMPLS.append(
        {
            "SpeculativeLedger": ni.NativeSpeculativeLedger,
            "OutputBudget": ni.NativeOutputBudget,
        }
    )
except Exception:  # compiled module absent: fallback-only run
    pass


@pytest.fixture(params=IMPLS, ids=["fallback", "native"][: len(IMPLS)])
def impl(request: Any) -> dict[str, Any]:
    return request.param


def test_ledger_commit_is_single_shot(impl: dict[str, Any]) -> None:
    ledger = impl["SpeculativeLedger"]()
    ledger.store("fp1", "content", False, True)
    assert len(ledger) == 1
    assert ledger.contains("fp1")
    assert ledger.commit("fp1") == ("content", False, True)
    assert ledger.commit("fp1") is None
    assert ledger.commit("never-stored") is None
    assert len(ledger) == 0


def test_ledger_store_replaces_and_clear_discards(impl: dict[str, Any]) -> None:
    ledger = impl["SpeculativeLedger"]()
    ledger.store("fp", "first", False, False)
    ledger.store("fp", "second", True, False)
    assert len(ledger) == 1
    assert ledger.commit("fp") == ("second", True, False)
    ledger.store("fp2", "x", False, False)
    ledger.clear()
    assert len(ledger) == 0
    assert ledger.commit("fp2") is None


def test_budget_charges_and_reports(impl: dict[str, Any]) -> None:
    budget = impl["OutputBudget"](5)
    assert budget.max_chars == 5
    assert budget.add("abc") is True
    assert budget.used == 3
    assert budget.remaining == 2
    assert budget.exceeded is False
    assert budget.add("def") is False
    assert budget.used == 6
    assert budget.remaining == 0
    assert budget.exceeded is True


def test_budget_counts_unicode_code_points(impl: dict[str, Any]) -> None:
    budget = impl["OutputBudget"](2)
    assert budget.add("éé") is True
    assert budget.used == 2
    assert budget.add("x") is False


def test_budget_add_count_matches_add(impl: dict[str, Any]) -> None:
    budget = impl["OutputBudget"](10)
    assert budget.add_count(5) is True
    assert budget.used == 5
    assert budget.add("hello") is True
    assert budget.used == 10


def test_budget_zero_cap(impl: dict[str, Any]) -> None:
    budget = impl["OutputBudget"](0)
    assert budget.add("") is True
    assert budget.add("a") is False


def test_budget_negative_cap_refused_identically(impl: dict[str, Any]) -> None:
    with pytest.raises(ValueError) as excinfo:
        impl["OutputBudget"](-1)
    assert str(excinfo.value) == "max_chars must be >= 0, got -1"


def test_capabilities_report_speculation() -> None:
    from omega_prime import native

    caps = native.capabilities()
    assert caps["subsystems"]["speculation"] is True
    assert caps["native_core"] in ("rust", "python")
