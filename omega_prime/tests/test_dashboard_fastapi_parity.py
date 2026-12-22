"""Wave 6 framework adoption: dashboard parity on FastAPI.

The dashboard moved from bare Starlette to FastAPI (the programme's
framework decision). FastAPI is Starlette underneath, so the claim is
*behavioural identity* — these tests pin the surface as it was:
status codes, bodies, guard behaviour — plus the one deliberate
addition, the OpenAPI schema, and the pydantic models on the JSON
API routes.
"""

from __future__ import annotations

from fastapi import FastAPI
from starlette.testclient import TestClient

from omega_prime.dashboard import __version__
from omega_prime.dashboard.app import HealthResponse, SessionResponse, create_app
from omega_prime.dashboard.poller import DashboardPoller

HOST = {"host": "127.0.0.1:0"}


def _client() -> TestClient:
    app = create_app(DashboardPoller([]), port=0)
    assert isinstance(app, FastAPI)
    return TestClient(app)


def test_healthz_body_and_model() -> None:
    with _client() as client:
        response = client.get("/healthz", headers=HOST)
    assert response.status_code == 200
    assert response.json() == {"ok": True, "version": __version__}
    assert HealthResponse.model_validate(response.json()).ok is True


def test_session_body_headers_and_fetch_guard() -> None:
    with _client() as client:
        response = client.get("/api/session", headers=HOST)
        assert response.status_code == 200
        body = SessionResponse.model_validate(response.json())
        assert body.token  # minted per app, never empty
        assert body.readonly is False
        assert response.headers["cache-control"] == "no-store"
        cross = client.get(
            "/api/session", headers={**HOST, "sec-fetch-site": "cross-site"}
        )
        assert cross.status_code == 403


def test_snapshot_shape_unchanged() -> None:
    with _client() as client:
        response = client.get("/api/snapshot", headers=HOST)
    assert response.status_code == 200
    payload = response.json()
    assert payload["generated_at"] is None
    assert payload["active"] == []
    assert payload["idle_sessions"] == []


def test_guards_unchanged() -> None:
    with _client() as client:
        posted = client.post("/api/snapshot", headers=HOST)
        assert posted.status_code == 405
        bad_host = client.get("/healthz", headers={"host": "evil.example:0"})
        assert bad_host.status_code == 403
        # The security headers ride every guarded response.
        ok = client.get("/healthz", headers=HOST)
        assert ok.headers["x-content-type-options"] == "nosniff"


def test_openapi_schema_published_docs_ui_off() -> None:
    with _client() as client:
        schema = client.get("/openapi.json", headers=HOST)
        assert schema.status_code == 200
        paths = schema.json()["paths"]
        assert "/healthz" in paths
        assert "/api/session" in paths
        assert "/api/snapshot" in paths
        assert client.get("/docs", headers=HOST).status_code in (404, 405)
