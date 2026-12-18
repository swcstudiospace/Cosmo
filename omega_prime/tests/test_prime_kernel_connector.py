# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""KernelConnector bridge degradation (F-2/F-3)."""

from __future__ import annotations

from pathlib import Path

import pytest

from omega_prime.prime.errors import PrimeError
from omega_prime.prime.kernel import CellRequest, CratesRequest, KernelConnector
from omega_prime.prime_kernel import native as native_module


def _connector(tmp_path: Path, kernel_for) -> KernelConnector:
    return KernelConnector(tmp_path, None, kernel_for)


def test_crates_bridge_import_error_becomes_unavailable(tmp_path, monkeypatch):
    def boom():
        raise ImportError("extension missing")

    monkeypatch.setattr(native_module, "native_status", boom)
    with pytest.raises(PrimeError) as caught:
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())
    assert caught.value.code == "unavailable"


def test_cell_execution_oserror_propagates(tmp_path):
    class Kernel:
        def execute(self, code):
            raise OSError("disk full during execution")

    connector = _connector(tmp_path, lambda *_a: Kernel())
    with pytest.raises(OSError, match="disk full"):
        connector.cell(CellRequest(code="1"))


def test_cell_bridge_entry_oserror_becomes_unavailable(tmp_path):
    def kernel_for(*_a):
        raise OSError("native bridge missing")

    connector = _connector(tmp_path, kernel_for)
    with pytest.raises(PrimeError) as caught:
        connector.cell(CellRequest(code="1"))
    assert caught.value.code == "unavailable"
