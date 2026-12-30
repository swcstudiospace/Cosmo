"""HTTP route logic for Grok Bot Session Provider (transport-free)."""

from __future__ import annotations

import threading
import time
import uuid
from typing import Any

from . import CONTRACT_VERSION, PROVIDER_ID, PROVIDER_NAME, SIGNATURE_HEADER, VERSION
from .config import Config
from .delivery import HttpPostFn, SleepFn, default_http_post, deliver_dispatch
from .store import TERMINAL_STATES, DispatchStore, utc_now_iso

ACCEPTED_PROVIDERS = {None, "", "grokbot", "grok-bot", PROVIDER_ID}


class GrokBotProviderService:
    """Implements the Cosmo Session Provider contract + loopback return path."""

    def __init__(
        self,
        config: Config,
        store: DispatchStore,
        *,
        http_post: HttpPostFn = default_http_post,
        sleep_fn: SleepFn = time.sleep,
        sync_delivery: bool = False,
    ):
        self.config = config
        self.store = store
        self._http_post = http_post
        self._sleep_fn = sleep_fn
        self._sync_delivery = sync_delivery
        self._workers: list[threading.Thread] = []
        self._workers_lock = threading.Lock()
        self._delivering: set[str] = set()
        self._stop = threading.Event()
        self._sweeper: threading.Thread | None = None

    def authenticate(self, auth_header: str) -> str | None:
        if not auth_header or not auth_header.startswith("Bearer "):
            return None
        tok = auth_header[7:].strip()
        if not tok:
            return None
        tokens = self.config.load_tokens()
        return tokens.get(tok)

    def wait_for_deliveries(self, timeout_s: float = 10.0) -> None:
        with self._workers_lock:
            threads = list(self._workers)
        for t in threads:
            t.join(timeout=timeout_s)

    def start_background(self) -> None:
        """Resume undelivered work orders and start the expiry sweeper."""
        self.resume_pending_deliveries()
        if self._sweeper is None or not self._sweeper.is_alive():
            self._stop.clear()
            self._sweeper = threading.Thread(
                target=self._expiry_loop,
                name="gb-expiry",
                daemon=True,
            )
            self._sweeper.start()

    def stop_background(self) -> None:
        self._stop.set()
        sweeper = self._sweeper
        if sweeper is not None:
            sweeper.join(timeout=2.0)
        self.wait_for_deliveries(timeout_s=2.0)

    def resume_pending_deliveries(self) -> int:
        """Restart webhook delivery for accepted work orders that never landed."""
        resumed = 0
        for dispatch in self.store.list_undelivered():
            arguments = dispatch.get("arguments") or self.store.arguments_for(dispatch["dispatch_id"]) or {}
            if self._start_delivery(dispatch, arguments):
                resumed += 1
        return resumed

    def expire_stale_dispatches(self, now_ts: float | None = None) -> int:
        expired = 0
        for dispatch in self.store.list_expired(self.config.dispatch_ttl_s, now_ts=now_ts):
            updated = self.store.update_dispatch(
                dispatch["dispatch_id"],
                status="cancelled",
                stage="expired",
                error_code="DISPATCH_EXPIRED",
                error_detail="Grok Bot dispatch expired before completion",
                transient=True,
                event_class="dispatch.expired",
                event_payload={"error_code": "DISPATCH_EXPIRED", "ttl_s": self.config.dispatch_ttl_s},
                only_if_non_terminal=True,
            )
            if updated is not None and updated["status"] == "cancelled":
                expired += 1
        return expired

    def _expiry_loop(self) -> None:
        while not self._stop.wait(self.config.expiry_tick_s):
            try:
                self.expire_stale_dispatches()
            except Exception:
                pass

    def _start_delivery(self, dispatch: dict[str, Any], arguments: dict[str, Any]) -> bool:
        dispatch_id = dispatch["dispatch_id"]
        with self._workers_lock:
            if dispatch_id in self._delivering:
                return False
            self._delivering.add(dispatch_id)

        def _run() -> None:
            try:
                deliver_dispatch(
                    self.config,
                    self.store,
                    dispatch,
                    arguments,
                    http_post=self._http_post,
                    sleep_fn=self._sleep_fn,
                )
            finally:
                with self._workers_lock:
                    self._delivering.discard(dispatch_id)

        if self._sync_delivery:
            _run()
            return True

        t = threading.Thread(
            target=_run,
            daemon=True,
            name=f"gb-deliver-{dispatch_id}",
        )
        with self._workers_lock:
            self._workers = [w for w in self._workers if w.is_alive()]
            self._workers.append(t)
        t.start()
        return True

    # ------------------------------------------------------------------
    # Bridge surface (principal: "bridge")

    def handle_health(self, principal: str) -> tuple[int, dict[str, Any]]:
        if principal not in ("bridge", "return"):
            return 403, {"ok": False, "error_code": "FORBIDDEN"}
        _, _, webhook_err = self.config.resolve_webhook()
        return 200, {
            "ok": webhook_err is None,
            "provider": PROVIDER_NAME,
            "plugin_id": PROVIDER_ID,
            "version": VERSION,
            "contract_version": CONTRACT_VERSION,
            "webhook_configured": webhook_err is None,
            "webhook_status": "configured" if webhook_err is None else webhook_err,
            "in_flight": self.store.in_flight_count(),
            "max_in_flight": self.config.max_in_flight,
            "ts": utc_now_iso(),
        }

    def handle_provider(self, principal: str) -> tuple[int, dict[str, Any]]:
        if principal not in ("bridge", "return"):
            return 403, {"ok": False, "error_code": "FORBIDDEN"}
        _, _, webhook_err = self.config.resolve_webhook()
        return 200, {
            "id": PROVIDER_ID,
            "provider": PROVIDER_NAME,
            "version": VERSION,
            "contract_version": CONTRACT_VERSION,
            "signature_header": SIGNATURE_HEADER,
            "webhook_configured": webhook_err is None,
            "routes": {
                "bridge": [
                    "POST /dispatch",
                    "GET /dispatch/<id>",
                    "GET /dispatch/<id>/events",
                    "POST /dispatch/<id>/hitl/<hid>/answer",
                    "POST /dispatch/<id>/cancel",
                    "GET /health",
                    "GET /provider",
                ],
                "return": [
                    "POST /dispatch/<id>/progress",
                    "POST /dispatch/<id>/complete",
                    "POST /dispatch/<id>/fail",
                    "POST /dispatch/<id>/question",
                    "POST /dispatch/<id>/cancel",
                    "GET /dispatch/<id>",
                    "GET /dispatch/<id>/events",
                ],
            },
        }

    def handle_create_dispatch(
        self, principal: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "bridge":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "bridge principal required"}

        if not isinstance(body, dict):
            return 400, {"ok": False, "error_code": "INVALID_BODY", "detail": "JSON object required"}

        requested_provider = body.get("provider")
        requested_plugin = body.get("plugin_id")
        if requested_provider not in ACCEPTED_PROVIDERS or requested_plugin not in ACCEPTED_PROVIDERS:
            return 400, {
                "ok": False,
                "error_code": "WRONG_PROVIDER",
                "detail": "dispatch targets a different provider",
            }

        arguments = body.get("arguments")
        if not isinstance(arguments, dict):
            return 400, {"ok": False, "error_code": "INVALID_ARGUMENTS", "detail": "arguments object required"}

        prompt = arguments.get("prompt")
        if not isinstance(prompt, str) or not prompt.strip():
            return 400, {"ok": False, "error_code": "INVALID_PROMPT", "detail": "non-empty prompt required"}

        if len(prompt.encode("utf-8")) > self.config.max_prompt_bytes:
            return 400, {
                "ok": False,
                "error_code": "PROMPT_TOO_LARGE",
                "detail": f"prompt exceeds {self.config.max_prompt_bytes} bytes",
            }

        correlation_id = str(body.get("correlation_id") or f"corr-gb-{uuid.uuid4().hex[:12]}")
        idempotency_key = str(body.get("idempotency_key") or f"idem-gb-{uuid.uuid4().hex[:12]}")
        caller = body.get("caller") if isinstance(body.get("caller"), dict) else {"harness": "unknown"}
        title = str(arguments.get("title") or "cosmo grokbot dispatch")
        reason = str(arguments.get("reason") or "Cosmo work order")
        tier = str(arguments.get("tier") or "default")

        # 1. Idempotency check BEFORE capacity / delivery so retries never re-fire webhooks.
        existing = self.store.get_by_idempotency_key(idempotency_key)
        if existing is not None:
            return 200, {
                "ok": True,
                "duplicate": True,
                "dispatch_id": existing["dispatch_id"],
                "correlation_id": existing["correlation_id"],
                "idempotency_key": existing["idempotency_key"],
                "provider": PROVIDER_NAME,
                "status": existing["status"],
                "stage": existing["stage"],
                "dispatch": existing,
            }

        # 2. Unconfigured webhook = clear, non-transient failure state.
        _, _, webhook_err = self.config.resolve_webhook()
        if webhook_err is not None:
            failed, _ = self.store.create_dispatch(
                correlation_id=correlation_id,
                idempotency_key=idempotency_key,
                caller=caller,
                title=title,
                reason=reason,
                tier=tier,
                prompt=prompt,
                arguments=arguments,
                status="failed",
                stage="webhook_unconfigured",
                error_code="WEBHOOK_UNCONFIGURED",
                error_detail=f"Grok Bot webhook is not configured ({webhook_err})",
                transient=False,
            )
            return 422, {
                "ok": False,
                "dispatch_id": failed["dispatch_id"],
                "correlation_id": correlation_id,
                "idempotency_key": idempotency_key,
                "provider": PROVIDER_NAME,
                "status": "failed",
                "stage": "webhook_unconfigured",
                "error_code": "WEBHOOK_UNCONFIGURED",
                "transient": False,
                "detail": failed["error"],
            }

        # 3. Capacity bounds (matching Muse's 429 semantics). Expire stale
        # in-flight work first so abandoned slots do not stick forever.
        self.expire_stale_dispatches()
        if self.store.in_flight_count() >= self.config.max_in_flight:
            return 429, {
                "ok": False,
                "error_code": "CAPACITY_BOUND",
                "detail": f"in-flight dispatch bound reached ({self.config.max_in_flight})",
            }
        if self.store.hourly_count() >= self.config.max_per_hour:
            return 429, {
                "ok": False,
                "error_code": "CAPACITY_BOUND",
                "detail": f"hourly dispatch bound reached ({self.config.max_per_hour})",
            }

        dispatch, created = self.store.create_dispatch(
            correlation_id=correlation_id,
            idempotency_key=idempotency_key,
            caller=caller,
            title=title,
            reason=reason,
            tier=tier,
            prompt=prompt,
            arguments=arguments,
        )
        if not created:
            return 200, {
                "ok": True,
                "duplicate": True,
                "dispatch_id": dispatch["dispatch_id"],
                "correlation_id": dispatch["correlation_id"],
                "idempotency_key": dispatch["idempotency_key"],
                "provider": PROVIDER_NAME,
                "status": dispatch["status"],
                "stage": dispatch["stage"],
                "dispatch": dispatch,
            }

        self._start_delivery(dispatch, arguments)

        return 202, {
            "ok": True,
            "duplicate": False,
            "dispatch_id": dispatch["dispatch_id"],
            "correlation_id": dispatch["correlation_id"],
            "idempotency_key": dispatch["idempotency_key"],
            "provider": PROVIDER_NAME,
            "plugin_id": PROVIDER_ID,
            "status": dispatch["status"],
            "stage": dispatch["stage"],
        }

    def handle_get_dispatch(self, principal: str, dispatch_id: str) -> tuple[int, dict[str, Any]]:
        if principal not in ("bridge", "return"):
            return 403, {"ok": False, "error_code": "FORBIDDEN"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND", "detail": "unknown dispatch_id"}
        return 200, dispatch

    def handle_get_events(
        self, principal: str, dispatch_id: str, after: int = 0, limit: int = 500
    ) -> tuple[int, dict[str, Any]]:
        if principal not in ("bridge", "return"):
            return 403, {"ok": False, "error_code": "FORBIDDEN"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND", "detail": "unknown dispatch_id"}
        events = self.store.list_events(dispatch_id, after=after, limit=limit)
        return 200, {
            "dispatch_id": dispatch_id,
            "events": events,
            "total": len(events),
        }

    def handle_cancel_dispatch(
        self, principal: str, dispatch_id: str, body: dict[str, Any] | None = None
    ) -> tuple[int, dict[str, Any]]:
        if principal not in ("bridge", "return"):
            return 403, {"ok": False, "error_code": "FORBIDDEN"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        if dispatch["status"] in TERMINAL_STATES:
            return 409, {"ok": False, "error_code": "ALREADY_TERMINAL", "status": dispatch["status"]}
        detail = "cancelled"
        if isinstance(body, dict):
            raw = body.get("detail") or body.get("reason")
            if isinstance(raw, str) and raw.strip():
                detail = raw.strip()
        updated = self.store.update_dispatch(
            dispatch_id,
            status="cancelled",
            stage="cancelled",
            error_code="DISPATCH_CANCELLED",
            error_detail=detail,
            transient=False,
            event_class="dispatch.cancelled",
            event_payload={"error_code": "DISPATCH_CANCELLED", "detail": detail, "principal": principal},
            only_if_non_terminal=True,
        )
        return 200, {"ok": True, "dispatch": updated}

    def handle_answer_hitl(
        self, principal: str, dispatch_id: str, hitl_id: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "bridge":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "bridge principal required"}
        answer = body.get("answer") if isinstance(body, dict) else None
        if not isinstance(answer, str) or not answer.strip():
            return 400, {"ok": False, "error_code": "INVALID_ANSWER", "detail": "non-empty answer required"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        q = self.store.answer_question(
            dispatch_id, hitl_id, answer.strip(), answered_by=str(body.get("answered_by") or "operator")
        )
        if q is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND", "detail": "unknown hitl_id"}
        updated = self.store.update_dispatch(
            dispatch_id,
            status="running",
            stage="hitl_answered",
            event_class="hitl.answered",
            event_text=answer.strip(),
            event_payload={"hitl_id": hitl_id, "answer": answer.strip()},
            only_if_non_terminal=True,
        )
        return 200, {"ok": True, "hitl": q, "dispatch": updated}

    # ------------------------------------------------------------------
    # Loopback return path (principal: "return")

    def handle_return_progress(
        self, principal: str, dispatch_id: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "return":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "return principal required"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        if dispatch["status"] in TERMINAL_STATES:
            return 409, {"ok": False, "error_code": "ALREADY_TERMINAL", "status": dispatch["status"]}

        text = body.get("text") if isinstance(body, dict) else None
        stage = str((body.get("stage") if isinstance(body, dict) else None) or "running")
        payload = body.get("payload") if isinstance(body, dict) and isinstance(body.get("payload"), dict) else {}
        updated = self.store.update_dispatch(
            dispatch_id,
            status="running",
            stage=stage,
            claimed_by=PROVIDER_NAME,
            event_class="session.progress",
            event_text=str(text) if text is not None else None,
            event_payload={"stage": stage, **payload},
        )
        return 200, {"ok": True, "dispatch": updated}

    def handle_return_complete(
        self, principal: str, dispatch_id: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "return":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "return principal required"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        if dispatch["status"] in TERMINAL_STATES:
            return 409, {"ok": False, "error_code": "ALREADY_TERMINAL", "status": dispatch["status"]}
        if not isinstance(body, dict):
            return 400, {"ok": False, "error_code": "INVALID_BODY"}

        text = body.get("text")
        extra_result = body.get("result") if isinstance(body.get("result"), dict) else {}
        if text is None and isinstance(extra_result.get("text"), str):
            text = extra_result["text"]
        if not isinstance(text, str) or not text.strip():
            return 400, {"ok": False, "error_code": "INVALID_RESULT", "detail": "non-empty text required"}

        result = {**extra_result, "text": text}
        updated = self.store.update_dispatch(
            dispatch_id,
            status="completed",
            stage="completed",
            claimed_by=PROVIDER_NAME,
            result=result,
            event_class="session.completed",
            event_text=text,
            event_payload={"status": "completed", "text": text},
        )
        return 200, {"ok": True, "dispatch": updated}

    def handle_return_fail(
        self, principal: str, dispatch_id: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "return":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "return principal required"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        if dispatch["status"] in TERMINAL_STATES:
            return 409, {"ok": False, "error_code": "ALREADY_TERMINAL", "status": dispatch["status"]}
        if not isinstance(body, dict):
            return 400, {"ok": False, "error_code": "INVALID_BODY"}

        error_code = str(body.get("error_code") or "EXECUTION_FAILED")
        detail = str(body.get("detail") or body.get("error") or "Grok Bot reported failure")
        transient = bool(body.get("transient", False))
        updated = self.store.update_dispatch(
            dispatch_id,
            status="failed",
            stage="failed",
            claimed_by=PROVIDER_NAME,
            error_code=error_code,
            error_detail=detail,
            transient=transient,
            event_class="session.failed",
            event_text=detail,
            event_payload={"error_code": error_code, "detail": detail, "transient": transient},
        )
        return 200, {"ok": True, "dispatch": updated}

    def handle_return_question(
        self, principal: str, dispatch_id: str, body: dict[str, Any]
    ) -> tuple[int, dict[str, Any]]:
        if principal != "return":
            return 403, {"ok": False, "error_code": "FORBIDDEN", "detail": "return principal required"}
        dispatch = self.store.get_by_id(dispatch_id)
        if dispatch is None:
            return 404, {"ok": False, "error_code": "NOT_FOUND"}
        if dispatch["status"] in TERMINAL_STATES:
            return 409, {"ok": False, "error_code": "ALREADY_TERMINAL", "status": dispatch["status"]}
        if not isinstance(body, dict):
            return 400, {"ok": False, "error_code": "INVALID_BODY"}

        question = body.get("question")
        if not isinstance(question, str) or not question.strip():
            return 400, {"ok": False, "error_code": "INVALID_QUESTION", "detail": "non-empty question required"}
        choices = body.get("choices") if isinstance(body.get("choices"), list) else []
        q = self.store.create_question(dispatch_id, question.strip(), [str(c) for c in choices])
        updated = self.store.update_dispatch(
            dispatch_id,
            status="waiting_hitl",
            stage="waiting_hitl",
            claimed_by=PROVIDER_NAME,
            event_class="session.question",
            event_text=question.strip(),
            event_payload={"hitl_id": q["hitl_id"], "question": q["question"], "choices": q["choices"]},
        )
        return 200, {"ok": True, "hitl": q, "dispatch": updated}
