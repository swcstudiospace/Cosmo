"""Every ignored ``pip-audit`` advisory is documented, and temporary ones lapse.

The test runs the workflow's own ``pip-audit`` script with stub ``date`` and
``python3`` commands, so the expiry logic is exercised as CI executes it.
"""

from __future__ import annotations

import datetime
import re
import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github" / "workflows" / "supply-chain.yml"
PERMANENT = "PYSEC-2026-4114"
TEMPORARY = "CVE-2026-137940"


def _pip_audit_step() -> dict:
    doc = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
    [step] = [
        s for s in doc["jobs"]["pip-audit"]["steps"] if s.get("name") == "pip-audit"
    ]
    return step


def _ignored_on(day: datetime.date, stubs: Path) -> list[str]:
    step = _pip_audit_step()
    for name, body in (
        ("date", f'[ "$*" = "-u +%F" ] || exit 1\necho {day.isoformat()}'),
        ("python3", 'printf "%s\\n" "$@"'),
    ):
        stub = stubs / name
        stub.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
        stub.chmod(0o755)
    done = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", step["run"]],
        env={**step["env"], "PATH": f"{stubs}:/usr/bin:/bin"},
        capture_output=True,
        text=True,
        check=True,
    )
    args = done.stdout.split()
    assert args[:2] == ["-m", "pip_audit"]
    return [args[i + 1] for i, arg in enumerate(args) if arg == "--ignore-vuln"]


def test_temporary_exception_lapses_on_its_expiry_date(tmp_path: Path) -> None:
    expires = datetime.date.fromisoformat(
        _pip_audit_step()["env"]["PILLOW_EXCEPTION_EXPIRES"]
    )
    assert _ignored_on(expires - datetime.timedelta(days=1), tmp_path) == [
        PERMANENT,
        TEMPORARY,
    ]
    assert _ignored_on(expires, tmp_path) == [PERMANENT]


def test_every_ignored_advisory_is_documented() -> None:
    step = _pip_audit_step()
    security = (ROOT / "SECURITY.md").read_text(encoding="utf-8")
    ids = re.findall(r"--ignore-vuln[ =]+([A-Za-z0-9-]+)", step["run"])
    assert len(ids) == step["run"].count("--ignore-vuln") > 0
    for advisory in ids:
        assert advisory in security, (
            f"{advisory} is ignored but not explained in SECURITY.md"
        )
    assert step["env"]["PILLOW_EXCEPTION_EXPIRES"] in security
