# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Guard semantics of KernelConnector (three-agent port Wave 4 fix round).

The bridge-entry guard converts only entry-phase failures (import/load
of the pinned runtime or native extension) into PrimeError('unavailable').
Errors raised while the loaded operation actually runs are genuine
runtime errors and must propagate unmasked — and the crates probe,
which bypassed the guard entirely, must degrade like every other
kernel-coupled surface.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from omega_prime.prime.errors import PrimeError
from omega_prime.prime.kernel import (
    CellRequest,
    CratesRequest,
    GoalCommandRequest,
    KernelConnector,
    RunRequest,
)


def _connector(tmp_path: Path, kernel_for: Any = None) -> KernelConnector:
    return KernelConnector(tmp_path, None, kernel_for or (lambda base, run_child: None))


def _versioned(**fields: Any) -> dict:
    return {"schema_version": 1, **fields}


# --- F-1: crates goes through the guard ---------------------------------


def test_crates_probe_oserror_becomes_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _boom() -> dict:
        raise OSError("libomega_prime_prime.so: cannot open shared object file")

    monkeypatch.setattr("omega_prime.prime_kernel.native.native_status", _boom)
    connector = _connector(tmp_path)
    with pytest.raises(PrimeError) as excinfo:
        connector.crates(CratesRequest.from_dict(_versioned()))
    assert excinfo.value.code == "unavailable"


def test_crates_probe_importerror_becomes_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _boom() -> dict:
        raise ImportError("omega_prime_prime extension is not built")

    monkeypatch.setattr("omega_prime.prime_kernel.native.native_status", _boom)
    connector = _connector(tmp_path)
    with pytest.raises(PrimeError) as excinfo:
        connector.crates(CratesRequest.from_dict(_versioned()))
    assert excinfo.value.code == "unavailable"


def test_crates_probe_result_passes_through(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        "omega_prime.prime_kernel.native.native_status",
        lambda: {"loaded": False, "crates": [], "error": "not built"},
    )
    connector = _connector(tmp_path)
    assert connector.crates(CratesRequest.from_dict(_versioned())) == {
        "loaded": False,
        "crates": [],
        "error": "not built",
    }


# --- F-2: operation-phase errors are not masked --------------------------


def test_goal_operation_oserror_propagates_unmasked(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        "omega_prime.prime_kernel.native.load_extension", lambda: object()
    )

    def _disk_full(root: Any, args: str) -> dict:
        raise OSError("No space left on device")

    monkeypatch.setattr("omega_prime.prime_kernel.bound.apply_goal", _disk_full)
    connector = _connector(tmp_path)
    with pytest.raises(OSError, match="No space left"):
        connector.goal(GoalCommandRequest.from_dict(_versioned(args="status")))


def test_goal_missing_extension_is_unavailable_and_never_runs(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _not_built() -> Any:
        raise ImportError("omega_prime_prime extension is not built")

    monkeypatch.setattr("omega_prime.prime_kernel.native.load_extension", _not_built)
    called: list[str] = []

    def _apply_goal(root: Any, args: str) -> dict:
        called.append(args)
        return {}

    monkeypatch.setattr("omega_prime.prime_kernel.bound.apply_goal", _apply_goal)
    connector = _connector(tmp_path)
    with pytest.raises(PrimeError) as excinfo:
        connector.goal(GoalCommandRequest.from_dict(_versioned(args="status")))
    assert excinfo.value.code == "unavailable"
    assert called == []


def test_cell_kernel_load_failure_is_unavailable(tmp_path: Path) -> None:
    def _kernel_for(base: Path, run_child: Any) -> Any:
        raise ImportError("prime runtime unavailable: prime-agent checkout is absent")

    connector = _connector(tmp_path, kernel_for=_kernel_for)
    with pytest.raises(PrimeError) as excinfo:
        connector.cell(CellRequest.from_dict(_versioned(code="1 + 1")))
    assert excinfo.value.code == "unavailable"


def test_cell_operation_oserror_propagates_unmasked(tmp_path: Path) -> None:
    class _Kernel:
        async def execute(self, code: str) -> dict:
            raise OSError("session store vanished mid-run")

    connector = _connector(tmp_path, kernel_for=lambda base, run_child: _Kernel())
    with pytest.raises(OSError, match="session store vanished"):
        connector.cell(CellRequest.from_dict(_versioned(code="1 + 1")))


def test_factory_runtime_absent_is_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _absent() -> Any:
        raise ImportError("prime runtime unavailable: prime-agent checkout is absent")

    monkeypatch.setattr(
        "omega_prime.prime_kernel.checkout.ensure_runtime_imported", _absent
    )
    connector = _connector(tmp_path)
    with pytest.raises(PrimeError) as excinfo:
        connector.factory_status(RunRequest.from_dict(_versioned(run_id="run-1")))
    assert excinfo.value.code == "unavailable"
