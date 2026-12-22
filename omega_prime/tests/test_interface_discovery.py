"""O-1: the service's own discovery path returns inputSchema hashes.

The connector helper's list-tools drops inputSchema; the MCP server
itself serves it. These tests run discovery against a fake MCP stdio
server that speaks tools/list WITH schemas (the real server's shape),
proving the service captures and hashes them — and that a schema-less
tool is flagged, not silently fingerprinted (contract §13)."""

import json
import sys
import textwrap

from omega_prime.interface.discovery import (McpStdioDiscovery,
                                             build_capability_document)

FAKE_SERVER = textwrap.dedent("""
    import json, sys
    for line in sys.stdin:
        msg = json.loads(line)
        if msg.get("method") == "initialize":
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"],
                              "result": {"protocolVersion": "2025-03-26"}}), flush=True)
        elif msg.get("method") == "tools/list":
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"tools": [
                {"name": "lead_brief", "description": "x",
                 "inputSchema": {"type": "object", "properties": {"q": {"type": "string"}}}},
                {"name": "schemaless_tool", "description": "y"},
            ]}}), flush=True)
""")


def test_discovery_captures_input_schema(tmp_path):
    server = tmp_path / "fake_mcp.py"
    server.write_text(FAKE_SERVER)
    tools = McpStdioDiscovery(command=[sys.executable, str(server)]).list_tools()
    by_name = {t["name"]: t for t in tools}
    assert by_name["lead_brief"]["inputSchema"]["type"] == "object"
    doc = build_capability_document(tools, [], {}, now=1000.0)
    entries = {t["name"]: t for t in doc["tools"]}
    assert entries["lead_brief"]["schema_hash"]
    assert entries["schemaless_tool"]["schema_hash"] is None
    assert doc["schemas_complete"] is False  # said out loud, per contract §13
    assert doc["ttl_s"] == 900 and doc["fingerprint"]
