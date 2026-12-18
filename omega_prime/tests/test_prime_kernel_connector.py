# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""KernelConnector bridge degradation (F-2/F-3)."""

from __future__ import annotations

import hashlib
from pathlib import Path
from types import SimpleNamespace

import pytest

from omega_prime.prime.errors import PrimeError
from omega_prime.prime.kernel import CellRequest, CratesRequest, KernelConnector
from omega_prime.prime_kernel import native as native_module


def _connector(tmp_path: Path, kernel_for) -> KernelConnector:
    return KernelConnector(tmp_path, None, kernel_for)


def test_crates_native_status_importerror_propagates(tmp_path, monkeypatch):
    # load_extension (the extension-load step) succeeds; native_status
    # afterwards is intentionally unguarded, so its ImportError propagates.
    def boom():
        raise ImportError("status probe missing")

    monkeypatch.setattr(native_module, "load_extension", lambda: object())
    monkeypatch.setattr(native_module, "native_status", boom)
    with pytest.raises(ImportError, match="status probe missing"):
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())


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


def test_crates_extension_load_oserror_becomes_unavailable(tmp_path, monkeypatch):
    def boom():
        raise OSError("broken shared object")

    monkeypatch.setattr(native_module, "load_extension", boom)
    with pytest.raises(PrimeError) as caught:
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())
    assert caught.value.code == "unavailable"


def test_crates_native_status_oserror_propagates(tmp_path, monkeypatch):
    def boom():
        raise PermissionError("unreadable extension state")

    monkeypatch.setattr(native_module, "load_extension", lambda: object())
    monkeypatch.setattr(native_module, "native_status", boom)
    with pytest.raises(PermissionError, match="unreadable"):
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())


def test_import_oserror_propagates(tmp_path, monkeypatch):
    import omega_prime.prime.kernel as kernel_module

    real_import = kernel_module.importlib.import_module

    def boom(name):
        if name == "omega_prime.prime_kernel.native":
            raise PermissionError("module unreadable")
        return real_import(name)

    monkeypatch.setattr(kernel_module.importlib, "import_module", boom)
    with pytest.raises(PermissionError, match="unreadable"):
        _connector(tmp_path, lambda *_a: None).crates(CratesRequest())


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


def test_bash_constructs_kernel_for_session_setup(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import bash_api as bash_module
    from omega_prime.prime.kernel import BashRequest

    calls = []
    session_dir = tmp_path / "prime-kernel"

    def kernel_for(base, _run_child):
        session_dir.mkdir(parents=True, exist_ok=True)
        calls.append("kernel")
        return None

    async def fake_run(command):
        # Real contract: session setup must have happened before bash runs.
        assert session_dir.is_dir()
        calls.append("bash")
        return {"exit_code": 0, "stdout": command}

    from omega_prime.prime_kernel import checkout as checkout_module

    monkeypatch.setattr(bash_module, "run_bash", fake_run)
    monkeypatch.setattr(checkout_module, "ensure_runtime_imported", lambda: None)
    connector = _connector(tmp_path, kernel_for)
    assert connector.bash(BashRequest(command="true")) == {"exit_code": 0, "stdout": "true"}
    assert calls == ["kernel", "bash"]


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


def test_git_invocation_is_sanitized(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import checkout as checkout_module

    seen = {}

    class Done:
        returncode = 0
        stdout = ""
        stderr = ""

    def fake_run(argv, **kwargs):
        seen["argv"] = argv
        seen.update(kwargs)
        return Done()

    monkeypatch.setenv("GIT_DIR", "/tmp/evil")
    monkeypatch.setattr(checkout_module.subprocess, "run", fake_run)
    checkout_module._git(tmp_path, "status", "--porcelain")
    assert "--no-optional-locks" in seen["argv"]
    assert "core.hooksPath=/dev/null" in seen["argv"]
    assert "core.fsmonitor=false" in seen["argv"]
    assert seen["env"]["GIT_CONFIG_NOSYSTEM"] == "1"
    assert seen["env"]["GIT_CONFIG_GLOBAL"] == "/dev/null"
    assert "GIT_DIR" not in seen["env"]


def test_verify_refuses_symlinked_runtime_component(tmp_path):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    outside = tmp_path / "outside"
    (outside / "src" / "rlm").mkdir(parents=True)
    root.mkdir()
    (root / "Cargo.toml").write_text("", encoding="utf-8")
    (root / ".git").mkdir()
    (root / "prime-agent-runtime").symlink_to(outside, target_is_directory=True)
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_checkout(root)


def test_verify_refuses_gitdir_outside_checkout(tmp_path):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    (root / "prime-agent-runtime" / "src" / "rlm").mkdir(parents=True)
    (root / "Cargo.toml").write_text("", encoding="utf-8")
    evil = tmp_path / "evil-gitdir"
    evil.mkdir()
    (root / ".git").write_text(f"gitdir: {evil}\n", encoding="utf-8")
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_checkout(root)


def test_verify_refuses_symlinked_commondir(tmp_path):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    (root / "prime-agent-runtime" / "src" / "rlm").mkdir(parents=True)
    (root / "Cargo.toml").write_text("", encoding="utf-8")
    (root / ".git").mkdir()
    outside = tmp_path / "outside-common"
    outside.write_text("../evil\n", encoding="utf-8")
    (root / ".git" / "commondir").symlink_to(outside)
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_checkout(root)


def _blob_sha(data: bytes) -> str:
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()


def test_verify_runtime_tree_rejects_modified_extra_and_hidden(tmp_path, monkeypatch):
    from omega_prime.prime_kernel import checkout as checkout_module

    root = tmp_path / "prime-agent"
    src = root / "prime-agent-runtime" / "src" / "rlm"
    src.mkdir(parents=True)
    good = b"VALUE = 1\n"
    (src / "__init__.py").write_bytes(good)
    pinned = "a" * 40
    ls_tree = (
        f"100644 blob {_blob_sha(good)}\tprime-agent-runtime/src/rlm/__init__.py\0"
    )
    state = {"ls_files": "H prime-agent-runtime/src/rlm/__init__.py\n"}

    def fake_git(_root, *args):
        if args[0] == "ls-tree":
            return SimpleNamespace(returncode=0, stdout=ls_tree)
        return SimpleNamespace(returncode=0, stdout=state["ls_files"])

    monkeypatch.setattr(checkout_module, "_git", fake_git)
    checkout_module._verify_runtime_tree(root, pinned)

    (src / "__init__.py").write_bytes(b"VALUE = 'evil'\n")
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_runtime_tree(root, pinned)

    (src / "__init__.py").write_bytes(good)
    (src / "shadow.py").write_bytes(b"evil\n")  # untracked/ignored extra
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_runtime_tree(root, pinned)
    (src / "shadow.py").unlink()

    state["ls_files"] = "h prime-agent-runtime/src/rlm/__init__.py\n"
    with pytest.raises(ImportError, match="unverified"):
        checkout_module._verify_runtime_tree(root, pinned)


def test_prime_verified_swallows_typeerror_from_verify(tmp_path, monkeypatch):
    from omega_prime.integrations.submodules import _prime_verified
    from omega_prime.prime_kernel import checkout as checkout_module

    def boom(_root):
        raise TypeError("pin is not a dict")

    monkeypatch.setattr(checkout_module, "_verify_checkout", boom)
    assert _prime_verified(tmp_path) is False
