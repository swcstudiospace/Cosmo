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


def test_cell_construction_oserror_propagates(tmp_path):
    def kernel_for(*_a):
        raise PermissionError("session dir unreadable")

    connector = _connector(tmp_path, kernel_for)
    with pytest.raises(PermissionError, match="unreadable"):
        connector.cell(CellRequest(code="1"))


def test_cell_construction_importerror_becomes_unavailable(tmp_path):
    def kernel_for(*_a):
        raise ImportError("prime runtime unavailable")

    connector = _connector(tmp_path, kernel_for)
    with pytest.raises(PrimeError) as caught:
        connector.cell(CellRequest(code="1"))
    assert caught.value.code == "unavailable"


def test_crates_native_oserror_becomes_unavailable(tmp_path, monkeypatch):
    def boom():
        raise OSError("broken shared object")

    monkeypatch.setattr(native_module, "native_status", boom)
    with pytest.raises(PrimeError) as caught:
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())
    assert caught.value.code == "unavailable"


def test_factory_enable_oserror_propagates(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import factory_api as factory_module
    from omega_prime.prime.kernel import FactoryRunRequest

    def boom(_root):
        raise OSError("settings.json unwritable")

    monkeypatch.setattr(factory_module, "enable_factory", boom)
    with pytest.raises(OSError, match="unwritable"):
        _connector(tmp_path, lambda *_a: None).factory_run(
            FactoryRunRequest(spec_id="x")
        )


def test_unreadable_submodule_reports_partial_state(tmp_path, monkeypatch):
    from omega_prime.integrations.submodules import check_submodules

    (tmp_path / "prime-agent").mkdir()

    def boom(_self):
        raise PermissionError("unreadable")

    monkeypatch.setattr(Path, "iterdir", boom)
    ok, detail = check_submodules(tmp_path)
    assert ok is False
    assert "prime-agent submodule is empty" in detail


def test_cell_execution_importerror_propagates(tmp_path):
    class Kernel:
        def execute(self, code):
            raise ModuleNotFoundError("user cell import")

    connector = _connector(tmp_path, lambda *_a: Kernel())
    with pytest.raises(ModuleNotFoundError, match="user cell import"):
        connector.cell(CellRequest(code="1"))


def test_factory_mkdir_oserror_propagates(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import factory_api as factory_module
    from omega_prime.prime.kernel import BashRequest, FactoryRunRequest

    (tmp_path / "prime-agent-dir").write_text("x", encoding="utf-8")
    monkeypatch.setattr(factory_module, "enable_factory", lambda _r: None)
    with pytest.raises(OSError):
        _connector(tmp_path, lambda *_a: None).factory_run(
            FactoryRunRequest(spec_id="x")
        )


def test_bash_does_not_construct_kernel(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import bash_api as bash_module
    from omega_prime.prime.kernel import BashRequest

    calls = []
    async def fake_run(command):
        return {"exit_code": 0, "stdout": command}

    from omega_prime.prime_kernel import checkout as checkout_module

    monkeypatch.setattr(bash_module, "run_bash", fake_run)
    monkeypatch.setattr(checkout_module, "ensure_runtime_imported", lambda: None)
    connector = _connector(tmp_path, lambda *_a: calls.append(1))
    assert connector.bash(BashRequest(command="true")) == {"exit_code": 0, "stdout": "true"}
    assert calls == []


def test_runtime_refuses_tree_without_git(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    (root / "prime-agent-runtime" / "src" / "rlm").mkdir(parents=True)
    (root / "Cargo.toml").write_text("", encoding="utf-8")
    monkeypatch.setattr(checkout_module, "checkout_root", lambda: root)
    monkeypatch.setattr(checkout_module, "runtime_src", lambda: root / "prime-agent-runtime" / "src")
    monkeypatch.setattr(checkout_module, "_RUNTIME", None)
    with pytest.raises(ImportError, match="unverified"):
        checkout_module.ensure_runtime_imported()


def test_runtime_refuses_tree_without_cargo_marker(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    (root / "prime-agent-runtime" / "src" / "rlm").mkdir(parents=True)
    monkeypatch.setattr(checkout_module, "checkout_root", lambda: root)
    monkeypatch.setattr(checkout_module, "runtime_src", lambda: root / "prime-agent-runtime" / "src")
    monkeypatch.setattr(checkout_module, "_RUNTIME", None)
    with pytest.raises(ImportError, match="unverified"):
        checkout_module.ensure_runtime_imported()
