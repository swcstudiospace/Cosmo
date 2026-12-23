"""Wave 6 framework adoption: approvals API parity on FastAPI.

The approvals routes moved from plain Starlette routes to a FastAPI
application mounted at ``/admin`` (the programme's framework
decision), with request validation owned by the pydantic
``GrantRequest`` model. The contract is the old surface exactly:
same paths through the mount, same statuses, same error strings —
including the corners pydantic's defaults would have changed
(string/bool/null TTLs are the caller's error, never coerced).
"""

from __future__ import annotations

import json

from fastapi import FastAPI
from starlette.applications import Starlette
from starlette.routing import Mount
from starlette.testclient import TestClient

from omega_prime.grokbot import approvals_api
from omega_prime.grokbot.approvals_api import GrantRequest, approval_routes
from omega_prime.grokbot.security import Principal


class _Log:
    def __init__(self) -> None:
        self.grants: dict[str, dict] = {}

    def entries(self) -> list[dict]:
        return list(self.grants.values())

    def approve(self, tool: str, approver: str, ttl_seconds: float) -> dict:
        self.grants[tool] = {"tool": tool, "approved_by": approver}
        return {"approved": True, "expires_at": 123.0}

    def revoke(self, tool: str) -> bool:
        return self.grants.pop(tool, None) is not None


def _client() -> tuple[TestClient, _Log]:
    log = _Log()
    routes = approval_routes(approval_log=log, gated_tools=lambda: ["deploy"])
    assert len(routes) == 1 and isinstance(routes[0], Mount)
    app = Starlette(routes=routes)

    from starlette.middleware.base import BaseHTTPMiddleware

    async def set_principal(request, call_next):  # type: ignore[no-untyped-def]
        request.state.principal = Principal(
            id="admin-1", label="Admin", scopes=frozenset({"admin"})
        )
        return await call_next(request)

    app.add_middleware(BaseHTTPMiddleware, dispatch=set_principal)
    return TestClient(app), log


def _post(client: TestClient, payload: object) -> tuple[int, dict]:
    response = client.post(
        "/admin/approvals",
        content=json.dumps(payload),
        headers={"content-type": "application/json"},
    )
    return response.status_code, response.json()


def test_mount_shape_and_happy_path() -> None:
    client, log = _client()
    status, body = _post(client, {"tool": "deploy", "ttl_seconds": 60})
    assert status == 201
    assert body["approved"] is True and body["tool"] == "deploy"
    listing = client.get("/admin/approvals")
    assert listing.status_code == 200
    assert listing.json()["gated_tools"] == ["deploy"]
    revoked = client.request("DELETE", "/admin/approvals/deploy")
    assert revoked.status_code == 200 and revoked.json() == {"revoked": True}
    assert log.grants == {}


def test_fastapi_app_type() -> None:
    routes = approval_routes(approval_log=_Log(), gated_tools=list)
    assert isinstance(routes[0].app, FastAPI)  # type: ignore[attr-defined]


def test_grant_request_model_directly() -> None:
    grant = GrantRequest.model_validate({"tool": "deploy"})
    assert grant.ttl_seconds is None
    grant = GrantRequest.model_validate({"tool": "deploy", "ttl_seconds": 5})
    assert grant.ttl_seconds == 5.0


def test_legacy_error_vocabulary_preserved() -> None:
    client, _ = _client()
    cases = [
        ({"tool": "deploy", "bogus": 1}, 400, "unknown keys: bogus"),
        ({"tool": ""}, 400, "tool must be a non-empty string"),
        ({"ttl_seconds": 5}, 400, "tool must be a non-empty string"),
        ({"tool": "deploy", "ttl_seconds": "3600"}, 400, "ttl_seconds must be a finite number"),
        ({"tool": "deploy", "ttl_seconds": True}, 400, "ttl_seconds must be a finite number"),
        ({"tool": "deploy", "ttl_seconds": None}, 400, "ttl_seconds must be a finite number"),
        ({"tool": "nope"}, 404, "unknown or non-gated tool"),
        ({"tool": "deploy", "ttl_seconds": 0}, 422, "ttl_seconds must be greater than 0"),
        ({"tool": "deploy", "ttl_seconds": 999999}, 422, "ttl_seconds must not exceed 86400"),
    ]
    for payload, status, error in cases:
        got_status, body = _post(client, payload)
        assert (got_status, body.get("error")) == (status, error), payload


def test_approvals_module_exports_model() -> None:
    assert approvals_api.GrantRequest is GrantRequest
