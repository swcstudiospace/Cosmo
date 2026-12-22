"""CLI: `python -m omega_prime.interface health|capability` against a
local run directory (default ~/.omega-prime-interface). JetStream is
used when the plane tunnel answers; otherwise the bus is in-memory
and health reports DEGRADED — dispatch acceptance still fails closed
when OMEGA_INTERFACE_REQUIRE_PLANE=1."""

import json
import os
import sys
from pathlib import Path

from .discovery import McpStdioDiscovery
from .events import InMemoryBus, JetStreamBus
from .executor import McpStdioExecutor
from .roster import RepoSkills
from .service import InterfaceService
from .store import SqliteLedger


def build(run_dir=None):
    run_dir = Path(run_dir or os.environ.get(
        "OMEGA_INTERFACE_RUN_DIR", Path.home() / ".omega-prime-interface"))
    run_dir.mkdir(parents=True, exist_ok=True)
    token_file = os.environ.get("OMEGA_INTERFACE_NATS_TOKEN_FILE")
    token = Path(token_file).read_text().strip() if token_file else None
    bus = JetStreamBus(port=int(os.environ.get("OMEGA_INTERFACE_NATS_PORT", "14222")),
                       token=token)
    if not bus.health():
        bus = InMemoryBus()
    root = Path(__file__).resolve().parents[2]
    skills = RepoSkills()
    return InterfaceService(
        SqliteLedger(str(run_dir / "ledger.db")), bus, run_dir,
        plane_probe=lambda: (True, not isinstance(bus, InMemoryBus)),
        require_plane=os.environ.get("OMEGA_INTERFACE_REQUIRE_PLANE") == "1",
        discovery=McpStdioDiscovery(cwd=str(root)).list_tools,
        skills_provider=skills,
        tool_executor=McpStdioExecutor(cwd=str(root)),
        skill_executor=skills.load,
        assembled_prompt_path=root / "omega_prime" / "prompts-assembled" / "OMEGA_PRIME.xml")


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    svc = build()
    cmd = argv[0] if argv else "health"
    if cmd == "health":
        print(json.dumps(svc.health(), indent=2))
        return 0
    if cmd == "capability":
        print(json.dumps(svc.capability(), indent=2))
        return 0
    print(f"unknown command {cmd!r}; use health|capability", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
