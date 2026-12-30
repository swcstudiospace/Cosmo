#!/usr/bin/env python3
"""Unit and conformance-style tests for grokbot_session_provider."""

from __future__ import annotations

import json
import os
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "src"
if str(SRC) not in sys.path:
    sys.path.insert(0, str(SRC))

from grokbot_session_provider import (  # noqa: E402
    DELIVERY_ID_HEADER,
    PROVIDER_ID,
    PROVIDER_NAME,
    SIGNATURE_HEADER,
    TIMESTAMP_HEADER,
    WEBHOOK_SIGNATURE_HEADER,
)
from grokbot_session_provider.config import Config, read_secret_file  # noqa: E402
from grokbot_session_provider.server import create_server  # noqa: E402
from grokbot_session_provider.service import GrokBotProviderService  # noqa: E402
from grokbot_session_provider.signing import (
    sign_payload,
    sign_webhook_payload,
    verify_signature,
    verify_webhook_signature,
)  # noqa: E402
from grokbot_session_provider.store import DispatchStore  # noqa: E402


def _write_secret(path: Path, value: str, mode: int = 0o600) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(value, encoding="utf-8")
    os.chmod(path, mode)
    return path


def _make_config(
    tmp: Path,
    *,
    webhook_url: str | None = "https://grokbot.example.test/webhook",
    webhook_secret: str | None = "super-secret-hmac-key-test-only",
    bridge_token: str = "bridge-tok-test-only",
    return_token: str = "return-tok-test-only",
    allow_loopback_http: bool = False,
    retry_max_attempts: int = 3,
    max_in_flight: int = 3,
) -> Config:
    _write_secret(tmp / "bridge-token", bridge_token)
    _write_secret(tmp / "return-token", return_token)
    if webhook_url is not None:
        _write_secret(tmp / "webhook-url", webhook_url)
    if webhook_secret is not None:
        _write_secret(tmp / "webhook-secret", webhook_secret)
    env = {
        "GROKBOT_PROVIDER_RUN_DIR": str(tmp),
        "GROKBOT_PROVIDER_HOST": "127.0.0.1",
        "GROKBOT_PROVIDER_PORT": "0",
        "GROKBOT_ALLOW_LOOPBACK_HTTP": "1" if allow_loopback_http else "0",
        "GROKBOT_RETRY_MAX_ATTEMPTS": str(retry_max_attempts),
        "GROKBOT_RETRY_BASE_DELAY_S": "0.01",
        "GROKBOT_RETRY_MAX_DELAY_S": "0.05",
        "GROKBOT_MAX_IN_FLIGHT": str(max_in_flight),
    }
    return Config.from_env(env)


def _sample_dispatch(
    *,
    prompt: str = "Summarise kernel/",
    idem: str = "idem-test-001",
    corr: str = "corr-test-001",
    provider: str = "grokbot",
    plugin_id: str = PROVIDER_ID,
) -> dict:
    return {
        "contract_version": "1.0.0",
        "provider": provider,
        "plugin_id": plugin_id,
        "correlation_id": corr,
        "idempotency_key": idem,
        "caller": {"harness": "omega-host-phoenix"},
        "tool": "session.dispatch",
        "arguments": {
            "prompt": prompt,
            "tier": "ember",
            "reason": "unit test",
            "title": "test work order",
        },
    }


class SigningTests(unittest.TestCase):
    def test_hmac_sign_and_verify(self):
        raw = b'{"dispatch_id":"gb-dsp-123","prompt":"hello"}'
        sig = sign_payload("my-secret", raw)
        self.assertTrue(sig.startswith("sha256="))
        self.assertTrue(verify_signature("my-secret", raw, sig))
        self.assertFalse(verify_signature("wrong-secret", raw, sig))
        self.assertFalse(verify_signature("my-secret", raw + b" ", sig))
        self.assertFalse(verify_signature("my-secret", raw, "invalid"))

    def test_stripe_style_webhook_sign_and_verify(self):
        raw = b'{"dispatch_id":"gb-dsp-123","prompt":"hello"}'
        header = sign_webhook_payload("my-secret", raw, 1735450000)
        self.assertTrue(header.startswith("t=1735450000,v1="))
        self.assertTrue(verify_webhook_signature("my-secret", raw, header))
        self.assertFalse(verify_webhook_signature("wrong-secret", raw, header))
        self.assertFalse(verify_webhook_signature("my-secret", raw + b" ", header))
        self.assertFalse(verify_webhook_signature("my-secret", raw, "t=1735450001,v1=" + header.split("v1=")[1]))
        self.assertFalse(verify_webhook_signature("my-secret", raw, "invalid"))


class ConfigSecurityTests(unittest.TestCase):
    def test_refuses_non_loopback_bind(self):
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(ValueError):
                Config.from_env({"GROKBOT_PROVIDER_RUN_DIR": td, "GROKBOT_PROVIDER_HOST": "0.0.0.0"})

    def test_refuses_insecure_file_permissions(self):
        with tempfile.TemporaryDirectory() as td:
            p = _write_secret(Path(td) / "webhook-secret", "val", mode=0o644)
            val, err = read_secret_file(p)
            self.assertIsNone(val)
            self.assertEqual(err, "insecure_permissions")

    def test_refuses_http_webhook_url_by_default(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), webhook_url="http://127.0.0.1:9999/hook", allow_loopback_http=False)
            url, secret, err = cfg.resolve_webhook()
            self.assertIsNone(url)
            self.assertIsNone(secret)
            self.assertEqual(err, "webhook_url_must_be_https")

    def test_allows_loopback_http_when_explicitly_enabled(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), webhook_url="http://127.0.0.1:9999/hook", allow_loopback_http=True)
            url, secret, err = cfg.resolve_webhook()
            self.assertEqual(url, "http://127.0.0.1:9999/hook")
            self.assertEqual(secret, "super-secret-hmac-key-test-only")
            self.assertIsNone(err)

    def test_refuses_symlink_secret_file(self):
        with tempfile.TemporaryDirectory() as td:
            target = _write_secret(Path(td) / "real-token", "secret-value")
            link = Path(td) / "bridge-token"
            link.symlink_to(target)
            val, err = read_secret_file(link)
            self.assertIsNone(val)
            self.assertEqual(err, "symlink")

    def test_identical_bridge_and_return_tokens_mint_no_principal(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), bridge_token="same-token", return_token="same-token")
            self.assertEqual(cfg.load_tokens(), {})


class ServiceContractTests(unittest.TestCase):
    def test_unconfigured_webhook_is_clear_non_transient_failure(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), webhook_url=None, webhook_secret=None)
            store = DispatchStore(cfg.db_path)
            try:
                svc = GrokBotProviderService(cfg, store, sync_delivery=True)
                status, resp = svc.handle_create_dispatch("bridge", _sample_dispatch())
                self.assertEqual(status, 422)
                self.assertFalse(resp["ok"])
                self.assertEqual(resp["status"], "failed")
                self.assertEqual(resp["stage"], "webhook_unconfigured")
                self.assertEqual(resp["error_code"], "WEBHOOK_UNCONFIGURED")
                self.assertFalse(resp["transient"])

                st2, meta = svc.handle_get_dispatch("bridge", resp["dispatch_id"])
                self.assertEqual(st2, 200)
                self.assertEqual(meta["status"], "failed")
                self.assertEqual(meta["error_code"], "WEBHOOK_UNCONFIGURED")
                self.assertFalse(meta["transient"])
            finally:
                store.close()

    def test_idempotency_and_correlation_and_signature(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td))
            store = DispatchStore(cfg.db_path)
            deliveries = []

            def fake_post(url, raw_body, headers, timeout_s):
                deliveries.append((url, raw_body, headers))
                return 200, ""

            try:
                svc = GrokBotProviderService(cfg, store, http_post=fake_post, sync_delivery=True)
                st1, r1 = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-dup-1", corr="corr-99"))
                self.assertEqual(st1, 202)
                self.assertFalse(r1["duplicate"])
                self.assertEqual(len(deliveries), 1)

                # Verify HMAC signature over exact raw body
                _url, raw_body, headers = deliveries[0]
                self.assertTrue(
                    verify_signature("super-secret-hmac-key-test-only", raw_body, headers[SIGNATURE_HEADER])
                )
                self.assertTrue(
                    verify_webhook_signature(
                        "super-secret-hmac-key-test-only", raw_body, headers[WEBHOOK_SIGNATURE_HEADER]
                    )
                )
                self.assertEqual(headers[DELIVERY_ID_HEADER], r1["dispatch_id"])
                self.assertIn(TIMESTAMP_HEADER, headers)
                self.assertTrue(headers[WEBHOOK_SIGNATURE_HEADER].startswith(f"t={headers[TIMESTAMP_HEADER]},v1="))
                self.assertTrue(raw_body.startswith(b'{"dispatch_id":'))
                sent = json.loads(raw_body.decode("utf-8"))
                self.assertEqual(list(sent.keys())[0], "dispatch_id")
                self.assertEqual(sent["correlation_id"], "corr-99")
                self.assertEqual(sent["idempotency_key"], "idem-dup-1")
                self.assertEqual(sent["provider"], PROVIDER_NAME)
                self.assertFalse(sent["arguments"]["prompt_truncated"])

                # Duplicate submission with same idempotency_key must NOT re-deliver
                st2, r2 = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-dup-1", corr="corr-99"))
                self.assertEqual(st2, 200)
                self.assertTrue(r2["duplicate"])
                self.assertEqual(r2["dispatch_id"], r1["dispatch_id"])
                self.assertEqual(len(deliveries), 1)
            finally:
                store.close()

    def test_retry_transient_with_backoff_then_succeed(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), retry_max_attempts=4)
            store = DispatchStore(cfg.db_path)
            attempts = []
            sleeps = []

            def flaky_post(_url, _raw_body, _headers, _timeout_s):
                attempts.append(1)
                if len(attempts) == 1:
                    raise TimeoutError("timed out")
                if len(attempts) == 2:
                    return 503, "HTTP 503"
                return 202, ""

            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=flaky_post, sleep_fn=sleeps.append, sync_delivery=True
                )
                st, r = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-retry-ok"))
                self.assertEqual(st, 202)
                self.assertEqual(len(attempts), 3)
                self.assertEqual(len(sleeps), 2)
                self.assertGreater(sleeps[1], sleeps[0])  # exponential backoff

                _, meta = svc.handle_get_dispatch("bridge", r["dispatch_id"])
                self.assertEqual(meta["status"], "queued")
                self.assertEqual(meta["stage"], "webhook_delivered")
                self.assertEqual(meta["webhook_attempts"], 3)
                self.assertIsNotNone(meta["webhook_delivered_at"])
            finally:
                store.close()

    def test_retry_exhausted_marks_transient_failed(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), retry_max_attempts=3)
            store = DispatchStore(cfg.db_path)
            sleeps = []

            def always_503(_url, _raw_body, _headers, _timeout_s):
                return 503, "HTTP 503"

            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=always_503, sleep_fn=sleeps.append, sync_delivery=True
                )
                st, r = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-retry-fail"))
                self.assertEqual(st, 202)
                self.assertEqual(len(sleeps), 2)
                _, meta = svc.handle_get_dispatch("bridge", r["dispatch_id"])
                self.assertEqual(meta["status"], "failed")
                self.assertEqual(meta["error_code"], "WEBHOOK_DELIVERY_FAILED")
                self.assertTrue(meta["transient"])
                self.assertEqual(meta["webhook_attempts"], 3)
            finally:
                store.close()

    def test_non_transient_4xx_does_not_retry(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td), retry_max_attempts=4)
            store = DispatchStore(cfg.db_path)
            calls = []

            def reject_400(_url, _raw_body, _headers, _timeout_s):
                calls.append(1)
                return 400, "HTTP 400"

            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=reject_400, sleep_fn=lambda _: None, sync_delivery=True
                )
                svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-400"))
                self.assertEqual(len(calls), 1)
                meta = store.get_by_idempotency_key("idem-400")
                assert meta is not None
                self.assertEqual(meta["status"], "failed")
                self.assertEqual(meta["error_code"], "WEBHOOK_REJECTED")
                self.assertFalse(meta["transient"])
            finally:
                store.close()

    def test_principal_isolation_and_wrong_provider(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td))
            store = DispatchStore(cfg.db_path)
            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=lambda *_: (200, ""), sync_delivery=True
                )
                # Return principal cannot create dispatches
                st, _ = svc.handle_create_dispatch("return", _sample_dispatch(idem="idem-forb"))
                self.assertEqual(st, 403)

                # Muse plugin_id rejected on Grok Bot provider
                st, r = svc.handle_create_dispatch(
                    "bridge",
                    _sample_dispatch(idem="idem-muse", provider="muse", plugin_id="muse-session-provider"),
                )
                self.assertEqual(st, 400)
                self.assertEqual(r["error_code"], "WRONG_PROVIDER")

                # Bridge principal cannot call return endpoints
                st, created = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-iso"))
                self.assertEqual(st, 202)
                did = created["dispatch_id"]
                self.assertEqual(svc.handle_return_progress("bridge", did, {"text": "hi"})[0], 403)
                self.assertEqual(svc.handle_return_complete("bridge", did, {"text": "hi"})[0], 403)
                self.assertEqual(svc.handle_return_fail("bridge", did, {"detail": "no"})[0], 403)
                self.assertEqual(svc.handle_return_question("bridge", did, {"question": "?"})[0], 403)
            finally:
                store.close()

    def test_return_path_lifecycle_and_no_secrets_in_artefacts(self):
        with tempfile.TemporaryDirectory() as td:
            secrets = {
                "bridge": "bridge-secret-xyz-999",
                "return": "return-secret-abc-888",
                "webhook_url": "https://secret-host.example.test/hook/token-777",
                "webhook_secret": "hmac-secret-def-666",
            }
            cfg = _make_config(
                Path(td),
                bridge_token=secrets["bridge"],
                return_token=secrets["return"],
                webhook_url=secrets["webhook_url"],
                webhook_secret=secrets["webhook_secret"],
            )
            store = DispatchStore(cfg.db_path)
            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=lambda *_: (200, ""), sync_delivery=True
                )
                st, created = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-life"))
                self.assertEqual(st, 202)
                did = created["dispatch_id"]

                # Progress -> running
                st, r = svc.handle_return_progress("return", did, {"text": "reading kernel/"})
                self.assertEqual(st, 200)
                self.assertEqual(r["dispatch"]["status"], "running")

                # Question -> waiting_hitl, then bridge answers -> running
                st, rq = svc.handle_return_question(
                    "return", did, {"question": "Include tests?", "choices": ["yes", "no"]}
                )
                self.assertEqual(st, 200)
                self.assertEqual(rq["dispatch"]["status"], "waiting_hitl")
                hid = rq["hitl"]["hitl_id"]

                st, ra = svc.handle_answer_hitl("bridge", did, hid, {"answer": "yes"})
                self.assertEqual(st, 200)
                self.assertEqual(ra["dispatch"]["status"], "running")

                # Complete -> completed
                st, rc = svc.handle_return_complete("return", did, {"text": "kernel/ holds Rattle specs."})
                self.assertEqual(st, 200)
                self.assertEqual(rc["dispatch"]["status"], "completed")
                self.assertEqual(rc["dispatch"]["result"]["text"], "kernel/ holds Rattle specs.")

                # Already terminal rejects further updates
                self.assertEqual(svc.handle_return_fail("return", did, {"detail": "late"})[0], 409)

                # Conformance C-16 style check: no secret values anywhere in DB or API responses
                _, meta = svc.handle_get_dispatch("bridge", did)
                _, evs = svc.handle_get_events("bridge", did)
                _, health = svc.handle_health("bridge")
                blob = json.dumps({"meta": meta, "events": evs, "health": health})
                conn = sqlite3.connect(str(cfg.db_path))
                db_dump = "\n".join(conn.iterdump())
                conn.close()
                for name, val in secrets.items():
                    self.assertNotIn(val, blob, f"secret {name} leaked in API output")
                    self.assertNotIn(val, db_dump, f"secret {name} leaked in SQLite store")
            finally:
                store.close()


class EndToEndLocalHTTPTest(unittest.TestCase):
    def test_full_http_and_cli_round_trip(self):
        received = []
        received_event = threading.Event()
        webhook_secret = "e2e-hmac-secret-test-only"

        class MockWebhookHandler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                sig = self.headers.get(SIGNATURE_HEADER, "")
                webhook_sig = self.headers.get(WEBHOOK_SIGNATURE_HEADER, "")
                valid = verify_signature(webhook_secret, raw, sig) and verify_webhook_signature(
                    webhook_secret, raw, webhook_sig
                )
                received.append(
                    {
                        "raw": raw,
                        "sig": sig,
                        "valid": valid,
                        "delivery_id": self.headers.get(DELIVERY_ID_HEADER, ""),
                        "payload": json.loads(raw.decode("utf-8")),
                    }
                )
                received_event.set()
                self.send_response(200 if valid else 401)
                self.end_headers()

        hook_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockWebhookHandler)
        hook_thread = threading.Thread(target=hook_srv.serve_forever, daemon=True)
        hook_thread.start()

        try:
            with tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                cfg = _make_config(
                    tmp,
                    webhook_url=f"http://127.0.0.1:{hook_srv.server_port}/hook",
                    webhook_secret=webhook_secret,
                    allow_loopback_http=True,
                )
                httpd, store, svc = create_server(cfg)
                srv_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
                srv_thread.start()
                base_url = f"http://127.0.0.1:{httpd.server_port}"

                try:
                    # 1. Cosmo submits work order via POST /dispatch
                    body = json.dumps(_sample_dispatch(idem="idem-e2e-1", corr="corr-e2e-1")).encode("utf-8")
                    req = urllib.request.Request(
                        f"{base_url}/dispatch",
                        data=body,
                        headers={
                            "Content-Type": "application/json",
                            "Authorization": "Bearer bridge-tok-test-only",
                        },
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5) as resp:
                        self.assertEqual(resp.status, 202)
                        created = json.loads(resp.read().decode("utf-8"))
                    did = created["dispatch_id"]

                    # 2. Mock webhook receiver gets signed payload
                    self.assertTrue(received_event.wait(timeout=5.0), "webhook not received")
                    self.assertEqual(len(received), 1)
                    self.assertTrue(received[0]["valid"], "HMAC signature verification failed")
                    self.assertEqual(received[0]["payload"]["dispatch_id"], did)
                    self.assertEqual(received[0]["payload"]["correlation_id"], "corr-e2e-1")

                    # 3. Grok Bot posts progress and final result via loopback return CLI
                    cli = str(ROOT / "tools" / "grokbot_return.py")
                    r_prog = subprocess.run(
                        [
                            sys.executable,
                            cli,
                            "--url",
                            base_url,
                            "--token-file",
                            str(tmp / "return-token"),
                            "progress",
                            did,
                            "--text",
                            "Inspecting kernel/",
                        ],
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(r_prog.returncode, 0, r_prog.stderr)

                    r_comp = subprocess.run(
                        [
                            sys.executable,
                            cli,
                            "--url",
                            base_url,
                            "--token-file",
                            str(tmp / "return-token"),
                            "complete",
                            did,
                            "--stdin",
                        ],
                        input="Done: kernel/ contains the Rattle specs.",
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(r_comp.returncode, 0, r_comp.stderr)

                    # 4. Cosmo polls GET /dispatch/<id> and GET /dispatch/<id>/events
                    poll_req = urllib.request.Request(
                        f"{base_url}/dispatch/{did}",
                        headers={"Authorization": "Bearer bridge-tok-test-only"},
                    )
                    with urllib.request.urlopen(poll_req, timeout=5) as resp:
                        self.assertEqual(resp.status, 200)
                        meta = json.loads(resp.read().decode("utf-8"))
                    self.assertEqual(meta["status"], "completed")
                    self.assertEqual(meta["result"]["text"], "Done: kernel/ contains the Rattle specs.")

                    ev_req = urllib.request.Request(
                        f"{base_url}/dispatch/{did}/events?after=0&limit=500",
                        headers={"Authorization": "Bearer bridge-tok-test-only"},
                    )
                    with urllib.request.urlopen(ev_req, timeout=5) as resp:
                        self.assertEqual(resp.status, 200)
                        ev_data = json.loads(resp.read().decode("utf-8"))
                    classes = [e["event_class"] for e in ev_data["events"]]
                    self.assertIn("webhook.delivered", classes)
                    self.assertIn("session.progress", classes)
                    self.assertIn("session.completed", classes)
                    # 5. Return CLI can fetch the full work order, including the prompt
                    r_get = subprocess.run(
                        [
                            sys.executable,
                            cli,
                            "--url",
                            base_url,
                            "--token-file",
                            str(tmp / "return-token"),
                            "get",
                            did,
                        ],
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(r_get.returncode, 0, r_get.stderr)
                    got = json.loads(r_get.stdout)
                    self.assertEqual(got["dispatch_id"], did)
                    self.assertEqual(got["prompt"], "Summarise kernel/")
                finally:
                    svc.stop_background()
                    httpd.shutdown()
                    httpd.server_close()
                    store.close()
        finally:
            hook_srv.shutdown()
            hook_srv.server_close()


class ReviewFixTests(unittest.TestCase):
    def test_sqlite_store_is_mode_0600(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td))
            store = DispatchStore(cfg.db_path)
            try:
                store.create_dispatch(
                    correlation_id="corr-perm",
                    idempotency_key="idem-perm",
                    caller={"harness": "test"},
                    title="t",
                    reason="r",
                    tier="ember",
                    prompt="hello",
                    arguments={"prompt": "hello"},
                )
                mode = cfg.db_path.stat().st_mode & 0o777
                self.assertEqual(mode, 0o600)
                parent_mode = cfg.db_path.parent.stat().st_mode & 0o777
                self.assertEqual(parent_mode, 0o700)
            finally:
                store.close()

    def test_long_prompt_is_excerpted_and_full_prompt_is_fetchable(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td))
            store = DispatchStore(cfg.db_path)
            deliveries = []

            def fake_post(url, raw_body, headers, timeout_s):
                deliveries.append(raw_body)
                return 200, ""

            long_prompt = "P" * 8000
            try:
                svc = GrokBotProviderService(cfg, store, http_post=fake_post, sync_delivery=True)
                st, created = svc.handle_create_dispatch(
                    "bridge", _sample_dispatch(prompt=long_prompt, idem="idem-long")
                )
                self.assertEqual(st, 202)
                self.assertEqual(len(deliveries), 1)
                raw = deliveries[0]
                self.assertTrue(raw.startswith(b'{"dispatch_id":'))
                sent = json.loads(raw.decode("utf-8"))
                self.assertEqual(sent["dispatch_id"], created["dispatch_id"])
                self.assertTrue(sent["arguments"]["prompt_truncated"])
                self.assertLess(len(sent["arguments"]["prompt"].encode("utf-8")), 8000)
                self.assertEqual(sent["arguments"]["prompt_bytes"], 8000)

                st2, meta = svc.handle_get_dispatch("return", created["dispatch_id"])
                self.assertEqual(st2, 200)
                self.assertEqual(meta["prompt"], long_prompt)
                self.assertEqual(meta["arguments"]["prompt"], long_prompt)
            finally:
                store.close()

    def test_resume_redelivers_undelivered_dispatch_after_restart(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = _make_config(Path(td))
            store = DispatchStore(cfg.db_path)
            deliveries = []

            def fake_post(url, raw_body, headers, timeout_s):
                deliveries.append(json.loads(raw_body.decode("utf-8"))["dispatch_id"])
                return 200, ""

            try:
                dispatch, created = store.create_dispatch(
                    correlation_id="corr-resume",
                    idempotency_key="idem-resume",
                    caller={"harness": "test"},
                    title="t",
                    reason="r",
                    tier="ember",
                    prompt="resume me",
                    arguments={"prompt": "resume me", "title": "t", "reason": "r", "tier": "ember"},
                )
                self.assertTrue(created)
                self.assertIsNone(dispatch["webhook_delivered_at"])

                svc = GrokBotProviderService(cfg, store, http_post=fake_post, sync_delivery=True)
                resumed = svc.resume_pending_deliveries()
                self.assertEqual(resumed, 1)
                self.assertEqual(deliveries, [dispatch["dispatch_id"]])
                meta = store.get_by_id(dispatch["dispatch_id"])
                assert meta is not None
                self.assertEqual(meta["stage"], "webhook_delivered")
                self.assertIsNotNone(meta["webhook_delivered_at"])

                # A second resume must not re-fire a delivered webhook.
                self.assertEqual(svc.resume_pending_deliveries(), 0)
                self.assertEqual(len(deliveries), 1)
            finally:
                store.close()

    def test_expiry_and_cancel_free_in_flight_slots(self):
        with tempfile.TemporaryDirectory() as td:
            env_cfg = _make_config(Path(td), max_in_flight=1)
            # Force a tiny TTL through Config.from_env after files exist.
            env = {
                "GROKBOT_PROVIDER_RUN_DIR": td,
                "GROKBOT_PROVIDER_HOST": "127.0.0.1",
                "GROKBOT_PROVIDER_PORT": "0",
                "GROKBOT_MAX_IN_FLIGHT": "1",
                "GROKBOT_DISPATCH_TTL_S": "1",
                "GROKBOT_RETRY_BASE_DELAY_S": "0.01",
            }
            cfg = Config.from_env(env)
            store = DispatchStore(cfg.db_path)
            try:
                svc = GrokBotProviderService(
                    cfg, store, http_post=lambda *_: (200, ""), sync_delivery=True
                )
                st, created = svc.handle_create_dispatch("bridge", _sample_dispatch(idem="idem-slot-1"))
                self.assertEqual(st, 202)
                self.assertEqual(store.in_flight_count(), 1)

                st_full, refused = svc.handle_create_dispatch(
                    "bridge", _sample_dispatch(idem="idem-slot-2", corr="corr-slot-2")
                )
                self.assertEqual(st_full, 429)
                self.assertEqual(refused["error_code"], "CAPACITY_BOUND")

                expired = svc.expire_stale_dispatches(now_ts=time_now() + 5)
                self.assertEqual(expired, 1)
                self.assertEqual(store.in_flight_count(), 0)
                meta = store.get_by_id(created["dispatch_id"])
                assert meta is not None
                self.assertEqual(meta["status"], "cancelled")
                self.assertEqual(meta["error_code"], "DISPATCH_EXPIRED")

                st3, created2 = svc.handle_create_dispatch(
                    "bridge", _sample_dispatch(idem="idem-slot-3", corr="corr-slot-3")
                )
                self.assertEqual(st3, 202)
                st_cancel, cancelled = svc.handle_cancel_dispatch(
                    "return", created2["dispatch_id"], {"detail": "abandoned"}
                )
                self.assertEqual(st_cancel, 200)
                self.assertEqual(cancelled["dispatch"]["status"], "cancelled")
                self.assertEqual(store.in_flight_count(), 0)
            finally:
                store.close()


def time_now() -> float:
    import time

    return time.time()


if __name__ == "__main__":
    unittest.main()

