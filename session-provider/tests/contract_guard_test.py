#!/usr/bin/env python3
"""Additive-change guard (feature 36): contract 1.x stays honest
mechanically. Snapshots the baseline key sets of the /provider
document, the structured prompt document, and the event envelope,
and fails if any baseline key disappears or is renamed (additions
are fine — that is what additive means). Includes a mutation
self-check: a doctored document MUST fail the guard.

Exit 0 = all pass.
"""
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).parent.parent
PORT = 18752
sys.path.insert(0, str(ROOT / "tools"))
import bridge_client  # noqa: E402
from bridge_client import call  # noqa: E402

RESULTS = []

# The contract 1.0.0 baseline (Dual-Harness W6/W7 + Wave 1/2
# surface). Removing or renaming any of these keys breaks 1.x.
PROVIDER_KEYS = {"provider_id", "kind", "async", "semantics", "note",
                 "contract_version", "streaming", "roster", "bounds",
                 "auth", "transport"}
STREAMING_KEYS = {"inbound", "outbound", "hook_version", "fail_closed"}
BOUNDS_KEYS = {"max_in_flight", "max_per_hour", "kill_switch",
               "kill_switch_engaged"}
PROMPT_ATTRS = {"kind", "version", "dispatch_id"}
ENVELOPE_ATTRS = {"class", "dispatch_id", "seq", "author", "ts"}


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name,
          ("— " + str(evidence)[:160]) if evidence else "")
    return bool(ok)


def guard(doc_keys, baseline):
    """Returns the baseline keys missing from the document."""
    return sorted(baseline - set(doc_keys))


RUN_SRC = (ROOT / "run" if (ROOT / "run").exists()
           else Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "run")


def launcher_path():
    env = os.environ.get("KBRIDGE_LAUNCHER")
    if env:
        return env
    legacy = Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "bridge.py"
    return str(legacy) if legacy.exists() else str(ROOT / "bridge.py")


def plane_env():
    env = {}
    src = RUN_SRC / "bridge.env"
    if not src.exists():
        return env
    for line in src.read_text().splitlines():
        if "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k.startswith(("KBRIDGE_DB_", "KBRIDGE_NATS_")):
            env[k] = v
    return env


def main():
    os.environ.update(plane_env())
    sys.path.insert(0, str(ROOT / "src"))
    from muse_session_provider import xml_hooks as bm  # noqa: E402
    import xml.etree.ElementTree as ET

    doc = bm.structure_prompt("dispatch", "guard me",
                              {"dispatch_id": "dsp-g"})
    attrs = set(ET.fromstring(doc).attrib)
    check("prompt document keeps its baseline attributes",
          not guard(attrs, PROMPT_ATTRS), str(sorted(attrs)))
    env = bm.xml_event_envelope("dsp-g", "session.event", "seat-g", 1,
                                "2026-12-22T20:00:00+11:00", {"a": 1})
    eattrs = set(ET.fromstring(env).attrib)
    check("event envelope keeps its baseline attributes",
          not guard(eattrs, ENVELOPE_ATTRS), str(sorted(eattrs)))

    home = Path("/tmp/kb-contract-guard")
    (home / "run").mkdir(parents=True, exist_ok=True)
    (home / "logs").mkdir(parents=True, exist_ok=True)
    for name in ("bridge-token", "seat-token", "operator-token",
                 "bridge.env"):
        if (RUN_SRC / name).exists():
            shutil.copy(RUN_SRC / name, home / "run" / name)
        elif name != "bridge.env":
            (home / "run" / name).write_text(f"test-{name}\n")
    env_proc = dict(plane_env())
    env_proc.update({
        "PATH": os.environ["PATH"], "HOME": str(Path.home()),
        "KBRIDGE_HOME": str(home), "KBRIDGE_PORT": str(PORT),
        "KBRIDGE_TAILNET_IP": "", "KBRIDGE_LINK_ENABLED": "0",
        "KBRIDGE_RUN_DIR": str(home / "run")})
    bridge_client.URL = f"http://127.0.0.1:{PORT}"
    env_proc["PYTHONPATH"] = str(ROOT / "src")
    proc = subprocess.Popen(
        [sys.executable, launcher_path()], env=env_proc,
        stdout=open(home / "logs" / "bridge-test.log", "w"),
        stderr=subprocess.STDOUT)
    try:
        deadline = time.time() + 60
        prov = {}
        while time.time() < deadline:
            try:
                _s, prov = call("GET", "/provider", role="operator")
                if prov:
                    break
            except Exception:  # noqa: BLE001
                pass
            time.sleep(1)
        check("/provider keeps its baseline keys",
              not guard(prov.keys(), PROVIDER_KEYS),
              str(guard(prov.keys(), PROVIDER_KEYS)))
        check("/provider streaming keeps its baseline keys",
              not guard(prov.get("streaming", {}).keys(), STREAMING_KEYS),
              str(guard(prov.get("streaming", {}).keys(), STREAMING_KEYS)))
        check("/provider bounds keeps its baseline keys",
              not guard(prov.get("bounds", {}).keys(), BOUNDS_KEYS),
              str(guard(prov.get("bounds", {}).keys(), BOUNDS_KEYS)))
        # Mutation self-check: the guard MUST catch a removal.
        doctored = dict(prov)
        doctored.pop("contract_version", None)
        check("guard catches a removed key (mutation self-check)",
              guard(doctored.keys(), PROVIDER_KEYS)
              == ["contract_version"])
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    failed = [n for n, ok in RESULTS if not ok]
    print(json.dumps({"passed": len(RESULTS) - len(failed),
                      "total": len(RESULTS), "all_pass": not failed}))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
