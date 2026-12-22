"""Registry executor for the invocation surface (contract §7.1).

Wave 4 wiring. The executor speaks MCP `tools/call` to the Omega
Prime MCP server over stdio — the same server discovery reads
`tools/list` from — so the surface discovery lists is exactly the
surface the executor can call, and execution lands in the registry's
own `registry.dispatch` (roster-enforced server-side). One server
process per call: stateless and simple, matching discovery's pattern;
the production agent-loop caller is Wave 5, this is the surface's
executor for direct invocations.
"""

import json
import subprocess
import sys


class McpStdioExecutor:
    """Callable (tool, arguments) -> MCP tools/call result."""

    def __init__(self, command=None, cwd=None, timeout=120):
        self.command = command or [sys.executable, "-m", "omega_prime.mcp_server"]
        self.cwd = cwd
        self.timeout = timeout

    def __call__(self, tool: str, arguments: dict):
        proc = subprocess.Popen(
            self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, cwd=self.cwd)
        try:
            def rpc(mid, method, params):
                proc.stdin.write(json.dumps(
                    {"jsonrpc": "2.0", "id": mid, "method": method,
                     "params": params}) + "\n")
                proc.stdin.flush()
                while True:
                    line = proc.stdout.readline()
                    if not line:
                        raise RuntimeError("MCP server closed during tools/call")
                    msg = json.loads(line)
                    if msg.get("id") == mid:
                        if "error" in msg:
                            raise RuntimeError(f"MCP error: {msg['error']}")
                        return msg.get("result") or {}

            rpc(1, "initialize", {"protocolVersion": "2025-03-26",
                                  "capabilities": {},
                                  "clientInfo": {"name": "omega-prime-interface",
                                                 "version": "1.0.0"}})
            proc.stdin.write(json.dumps(
                {"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
            proc.stdin.flush()
            result = rpc(2, "tools/call", {"name": tool, "arguments": arguments})
            if result.get("isError"):
                raise RuntimeError(f"tool {tool} returned an MCP error result")
            return result
        finally:
            try:
                proc.stdin.close()
                proc.wait(timeout=10)
            except Exception:
                proc.kill()
