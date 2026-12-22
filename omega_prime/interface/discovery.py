"""Capability discovery (contract §9) and the O-1 resolution.

O-1: the connector helper's `list-tools` serialisation drops
`inputSchema`, so §9 schema hashes cannot be produced through the
helper. Resolution recorded for Wave 3: the service does NOT use the
helper for discovery. It speaks MCP `tools/list` to the Omega Prime
MCP server directly over stdio (its own discovery path); the server's
`tools/list` does carry `inputSchema` (see
`omega_prime/mcp_server.py::_mcp_tools`, which builds each Tool with
`input_schema=` from the registry schema). If a server build ever
returns a tool without a schema, the capability document says so
explicitly (`schema_hash: null`, `schemas_complete: false`) instead of
fingerprinting names silently — the contract §13 caveat, mechanised.
"""

import hashlib
import json
import subprocess
import sys
import time

from .canon import canonical_json, fingerprint
from .categories import classify

CAPABILITY_TTL_S = 900


class McpStdioDiscovery:
    """Direct stdio MCP client for tools/list (no helper in the path)."""

    def __init__(self, command=None, cwd=None, timeout=120):
        self.command = command or [sys.executable, "-m", "omega_prime.mcp_server"]
        self.cwd = cwd
        self.timeout = timeout

    def list_tools(self) -> list:
        proc = subprocess.Popen(
            self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, cwd=self.cwd)
        try:
            def rpc(mid, method, params):
                proc.stdin.write(json.dumps(
                    {"jsonrpc": "2.0", "id": mid, "method": method, "params": params}) + "\n")
                proc.stdin.flush()
                while True:
                    line = proc.stdout.readline()
                    if not line:
                        raise RuntimeError("MCP server closed during discovery")
                    msg = json.loads(line)
                    if msg.get("id") == mid:
                        if "error" in msg:
                            raise RuntimeError(f"MCP error: {msg['error']}")
                        return msg.get("result") or {}

            rpc(1, "initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                                  "clientInfo": {"name": "omega-prime-interface", "version": "1.0.0"}})
            proc.stdin.write(json.dumps(
                {"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
            proc.stdin.flush()
            result = rpc(2, "tools/list", {})
            return result.get("tools", [])
        finally:
            try:
                proc.stdin.close()
                proc.wait(timeout=10)
            except Exception:
                proc.kill()


def build_capability_document(tools: list, skills: list, bounds: dict,
                              contract_version="1.0.0", now=None) -> dict:
    now = time.time() if now is None else now
    entries = []
    schemas_complete = True
    for t in sorted(tools, key=lambda x: x["name"]):
        schema = t.get("inputSchema")
        if schema is None:
            schemas_complete = False
            schema_hash = None
        else:
            schema_hash = hashlib.sha256(
                canonical_json(schema).encode("utf-8")).hexdigest()
        entries.append({"name": t["name"], "schema_hash": schema_hash,
                        "category": classify(t["name"])})
    doc = {
        "contract_version": contract_version,
        "tools": entries,
        "tool_count": len(entries),
        "schemas_complete": schemas_complete,
        "skills": sorted(skills),
        "bounds": bounds,
        "fingerprint_method": "sha256-canon-v1",
        "ttl_s": CAPABILITY_TTL_S,
        "issued_at": now,
        "expires_at": now + CAPABILITY_TTL_S,
    }
    doc["fingerprint"] = fingerprint(
        {k: v for k, v in doc.items() if k not in ("issued_at", "expires_at")})
    return doc
