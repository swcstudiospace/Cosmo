"""Loopback-only return-path CLI for Grok Bot (run over SSH on the host).

Reads the return bearer token from a mode-0600 file on the host (never
accepts secrets on CLI arguments) and posts progress, final result,
failure, or questions to the local Grok Bot Session Provider server.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from .config import DEFAULT_PORT, DEFAULT_RUN_DIR, is_loopback_host, read_secret_file


def _resolve_base_url(url_arg: str | None) -> str:
    raw = (
        url_arg
        or os.environ.get("GROKBOT_BRIDGE_URL")
        or f"http://127.0.0.1:{os.environ.get('GROKBOT_PROVIDER_PORT', DEFAULT_PORT)}"
    ).rstrip("/")
    parsed = urlparse(raw)
    if parsed.scheme != "http" or not parsed.hostname or not is_loopback_host(parsed.hostname):
        raise ValueError(f"return CLI only talks to loopback http:// URLs, refused: {raw!r}")
    return raw


def _resolve_token_path(path_arg: str | None) -> Path:
    if path_arg:
        return Path(os.path.expanduser(path_arg))
    env_path = os.environ.get("GROKBOT_RETURN_TOKEN_PATH")
    if env_path:
        return Path(os.path.expanduser(env_path))
    run_dir = Path(os.path.expanduser(os.environ.get("GROKBOT_PROVIDER_RUN_DIR", str(DEFAULT_RUN_DIR))))
    return run_dir / "return-token"


def _request(
    method: str,
    url: str,
    token: str,
    payload: dict[str, Any] | None = None,
    timeout_s: float = 15.0,
) -> tuple[int, dict[str, Any]]:
    data = None
    headers = {"Authorization": f"Bearer {token}"}
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            return int(resp.status), json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(body)
        except json.JSONDecodeError:
            parsed = {"ok": False, "raw": body}
        return int(exc.code), parsed


def _read_text(text_arg: str | None, use_stdin: bool) -> str:
    if use_stdin:
        return sys.stdin.read()
    return text_arg or ""


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="grokbot-return",
        description="Read and post Grok Bot dispatch updates on the loopback Session Provider.",
    )
    parser.add_argument("--url", default=None, help="Loopback provider base URL (default http://127.0.0.1:18744)")
    parser.add_argument("--token-file", default=None, help="Mode-0600 return token file path")

    sub = parser.add_subparsers(dest="cmd", required=True)

    p_prog = sub.add_parser("progress", help="Post a progress update")
    p_prog.add_argument("dispatch_id")
    p_prog.add_argument("--text", default=None)
    p_prog.add_argument("--stdin", action="store_true")
    p_prog.add_argument("--stage", default="running")

    p_comp = sub.add_parser("complete", help="Post the final result")
    p_comp.add_argument("dispatch_id")
    p_comp.add_argument("--text", default=None)
    p_comp.add_argument("--stdin", action="store_true")

    p_fail = sub.add_parser("fail", help="Report a dispatch failure")
    p_fail.add_argument("dispatch_id")
    p_fail.add_argument("--code", default="EXECUTION_FAILED")
    p_fail.add_argument("--detail", default=None)
    p_fail.add_argument("--stdin", action="store_true")
    p_fail.add_argument("--transient", action="store_true")

    p_q = sub.add_parser("question", help="Ask the operator a question (WAITING_HITL)")
    p_q.add_argument("dispatch_id")
    p_q.add_argument("--question", required=True)
    p_q.add_argument("--choice", action="append", default=[])

    p_st = sub.add_parser("status", help="Read current dispatch status")
    p_st.add_argument("dispatch_id")

    p_get = sub.add_parser("get", help="Fetch the full work order by dispatch_id")
    p_get.add_argument("dispatch_id")

    p_cancel = sub.add_parser("cancel", help="Cancel an in-flight dispatch and free its slot")
    p_cancel.add_argument("dispatch_id")
    p_cancel.add_argument("--detail", default=None)

    args = parser.parse_args(argv)

    try:
        base_url = _resolve_base_url(args.url)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2

    token_path = _resolve_token_path(args.token_file)
    token, err = read_secret_file(token_path)
    if err or not token:
        print(f"cannot read return token at {token_path}: {err}", file=sys.stderr)
        return 2

    did = args.dispatch_id
    if args.cmd in ("status", "get"):
        status, resp = _request("GET", f"{base_url}/dispatch/{did}", token)
    elif args.cmd == "cancel":
        payload = {"detail": args.detail} if args.detail else {}
        status, resp = _request("POST", f"{base_url}/dispatch/{did}/cancel", token, payload)
    elif args.cmd == "progress":
        text = _read_text(args.text, args.stdin)
        status, resp = _request(
            "POST", f"{base_url}/dispatch/{did}/progress", token, {"text": text, "stage": args.stage}
        )
    elif args.cmd == "complete":
        text = _read_text(args.text, args.stdin)
        status, resp = _request("POST", f"{base_url}/dispatch/{did}/complete", token, {"text": text})
    elif args.cmd == "fail":
        detail = _read_text(args.detail, args.stdin)
        status, resp = _request(
            "POST",
            f"{base_url}/dispatch/{did}/fail",
            token,
            {"error_code": args.code, "detail": detail, "transient": bool(args.transient)},
        )
    elif args.cmd == "question":
        status, resp = _request(
            "POST",
            f"{base_url}/dispatch/{did}/question",
            token,
            {"question": args.question, "choices": args.choice},
        )
    else:
        return 2

    print(json.dumps(resp))
    return 0 if 200 <= status < 300 else 1


if __name__ == "__main__":
    sys.exit(main())
