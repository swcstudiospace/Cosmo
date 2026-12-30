"""Loopback-only HTTP server for Grok Bot Session Provider."""

from __future__ import annotations

import json
import re
import signal
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import parse_qs, urlparse

from .config import Config, is_loopback_host
from .service import GrokBotProviderService
from .store import DispatchStore

MAX_BODY_BYTES = 262_144

_RE_DISPATCH = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)$")
_RE_EVENTS = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/events$")
_RE_PROGRESS = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/progress$")
_RE_COMPLETE = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/complete$")
_RE_FAIL = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/fail$")
_RE_QUESTION = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/question$")
_RE_HITL_ANSWER = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/hitl/([A-Za-z0-9_-]+)/answer$")
_RE_CANCEL = re.compile(r"^/dispatch/([A-Za-z0-9_-]+)/cancel$")


class GrokBotHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address: tuple[str, int], service: GrokBotProviderService):
        host, _port = server_address
        if not is_loopback_host(host):
            raise ValueError(f"GrokBotHTTPServer refuses non-loopback bind: {host!r}")
        self.service = service
        super().__init__(server_address, GrokBotRequestHandler)


class GrokBotRequestHandler(BaseHTTPRequestHandler):
    server: GrokBotHTTPServer

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        # Never emit request headers or bodies; keep stderr minimal.
        pass

    def _send_json(self, status: int, obj: dict[str, Any]) -> None:
        raw = json.dumps(obj, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _read_json_body(self) -> tuple[dict[str, Any] | None, tuple[int, dict[str, Any]] | None]:
        raw_len = self.headers.get("Content-Length")
        try:
            length = int(raw_len) if raw_len is not None else 0
        except ValueError:
            return None, (400, {"ok": False, "error_code": "INVALID_CONTENT_LENGTH"})
        if length < 0 or length > MAX_BODY_BYTES:
            return None, (413, {"ok": False, "error_code": "BODY_TOO_LARGE"})
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return None, (400, {"ok": False, "error_code": "INVALID_JSON"})
        if not isinstance(parsed, dict):
            return None, (400, {"ok": False, "error_code": "INVALID_BODY"})
        return parsed, None

    def _auth(self) -> str | None:
        principal = self.server.service.authenticate(self.headers.get("Authorization", ""))
        if principal is None:
            self._send_json(401, {"ok": False, "error_code": "UNAUTHORIZED"})
        return principal

    def do_GET(self) -> None:  # noqa: N802
        principal = self._auth()
        if principal is None:
            return

        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)
        svc = self.server.service

        if path == "/health":
            status, obj = svc.handle_health(principal)
            self._send_json(status, obj)
            return

        if path == "/provider":
            status, obj = svc.handle_provider(principal)
            self._send_json(status, obj)
            return

        m = _RE_DISPATCH.match(path)
        if m:
            status, obj = svc.handle_get_dispatch(principal, m.group(1))
            self._send_json(status, obj)
            return

        m = _RE_EVENTS.match(path)
        if m:
            try:
                after = int(qs.get("after", ["0"])[0])
                limit = int(qs.get("limit", ["500"])[0])
            except ValueError:
                self._send_json(400, {"ok": False, "error_code": "INVALID_QUERY"})
                return
            status, obj = svc.handle_get_events(principal, m.group(1), after=after, limit=limit)
            self._send_json(status, obj)
            return

        self._send_json(404, {"ok": False, "error_code": "NOT_FOUND"})

    def do_POST(self) -> None:  # noqa: N802
        principal = self._auth()
        if principal is None:
            return

        parsed = urlparse(self.path)
        path = parsed.path
        body, err = self._read_json_body()
        if err is not None:
            self._send_json(err[0], err[1])
            return
        assert body is not None
        svc = self.server.service

        if path == "/dispatch":
            status, obj = svc.handle_create_dispatch(principal, body)
            self._send_json(status, obj)
            return

        m = _RE_PROGRESS.match(path)
        if m:
            status, obj = svc.handle_return_progress(principal, m.group(1), body)
            self._send_json(status, obj)
            return

        m = _RE_COMPLETE.match(path)
        if m:
            status, obj = svc.handle_return_complete(principal, m.group(1), body)
            self._send_json(status, obj)
            return

        m = _RE_FAIL.match(path)
        if m:
            status, obj = svc.handle_return_fail(principal, m.group(1), body)
            self._send_json(status, obj)
            return

        m = _RE_QUESTION.match(path)
        if m:
            status, obj = svc.handle_return_question(principal, m.group(1), body)
            self._send_json(status, obj)
            return

        m = _RE_HITL_ANSWER.match(path)
        if m:
            status, obj = svc.handle_answer_hitl(principal, m.group(1), m.group(2), body)
            self._send_json(status, obj)
            return

        m = _RE_CANCEL.match(path)
        if m:
            status, obj = svc.handle_cancel_dispatch(principal, m.group(1), body)
            self._send_json(status, obj)
            return

        self._send_json(404, {"ok": False, "error_code": "NOT_FOUND"})


def create_server(
    config: Config | None = None,
    service: GrokBotProviderService | None = None,
) -> tuple[GrokBotHTTPServer, DispatchStore, GrokBotProviderService]:
    cfg = config or Config.from_env()
    store = service.store if service is not None else DispatchStore(cfg.db_path)
    svc = service or GrokBotProviderService(cfg, store)
    svc.start_background()
    httpd = GrokBotHTTPServer((cfg.bind_host, cfg.port), svc)
    return httpd, store, svc


def main() -> int:
    cfg = Config.from_env()
    httpd, store, _svc = create_server(cfg)

    def _shutdown(_signum: int, _frame: Any) -> None:
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)

    print(
        f"grokbot-session-provider listening on http://{cfg.bind_host}:{httpd.server_port}",
        file=sys.stderr,
        flush=True,
    )
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()
        _svc.stop_background()
        store.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
