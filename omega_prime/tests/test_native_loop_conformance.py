"""Conformance: the R1 loop state machine, two engines, one protocol.

The scenarios mirror ``test_run_handle.py`` (the landed Python
contract's own suite) and run unchanged against the pure-Python
fallback (the landed ``RunHandle``) and, when the compiled module is
present, the Rust core through the PyO3 shim. Both engines are driven
by the *same scripted model* data and must produce identical item
outcomes and identical event streams (pyo3-contract.md §7) — that
equality is what makes the Rust introduction incremental and
reversible per subsystem.
"""

from __future__ import annotations

from typing import Any

import pytest

from omega_prime.native.fallback import (
    FallbackEventLog,
    FallbackLoopEngine,
    FallbackScriptedModel,
)

STEER_TOKEN = "test-steer-token-00000001"
RUN_ID = "run-conformance"

IMPLS: list[tuple[Any, Any, Any]] = [
    (FallbackLoopEngine, FallbackScriptedModel, FallbackEventLog),
]
try:
    from omega_prime import _native as _native_module
except Exception:  # module not built here: fallback-only run
    _native_module = None
if _native_module is not None:
    from omega_prime.native.native_impl import (
        NativeEventLog,
        NativeLoopEngine,
        NativeScriptedModel,
    )

    IMPLS.append((NativeLoopEngine, NativeScriptedModel, NativeEventLog))

IDS = ["python-fallback"] + (["rust-native"] if _native_module is not None else [])


def make_engine(engine_cls: Any, runner: Any = None, **kw: Any) -> Any:
    kw.setdefault("run_id", RUN_ID)
    kw.setdefault("steer_token", STEER_TOKEN)
    return engine_cls(runner=runner, **kw)


def stream(engine: Any) -> list[tuple]:
    """The comparable event stream: (seq, kind, detail)."""
    return [
        (event["seq"], event["kind"], event["detail"])
        for event in engine.poll_events()
    ]


def outcome(item: dict) -> tuple:
    return (
        item["text"],
        item["kind"],
        item["item_id"],
        item["status"],
        item["result"],
        item["error"],
        item["origin"],
    )


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_drain_through_scripted_model_and_events(impl):
    # Mirrors test_handle_drains_queue_through_runner_and_emits_events.
    engine_cls, scripted_cls, _ = impl
    model = scripted_cls([{"do": "upper"}, {"do": "upper"}])
    engine = make_engine(engine_cls, runner=model)
    engine.submit("alpha", item_id="a1")
    engine.submit("beta", item_id="b1")
    done = engine.resume()
    assert [d["result"] for d in done] == ["ALPHA", "BETA"]
    assert model.seen() == ["alpha", "beta"]
    kinds = [kind for _, kind, _ in stream(engine)]
    assert kinds.count("prompt_done") == 2
    assert engine.state == "idle"
    assert stream(engine) == [
        (1, "prompt_queued", {"item_id": "a1", "prompt_kind": "prompt"}),
        (2, "prompt_queued", {"item_id": "b1", "prompt_kind": "prompt"}),
        (3, "run_resumed", {}),
        (4, "prompt_started", {"item_id": "a1", "prompt_kind": "prompt"}),
        (5, "prompt_done", {"item_id": "a1"}),
        (6, "prompt_started", {"item_id": "b1", "prompt_kind": "prompt"}),
        (7, "prompt_done", {"item_id": "b1"}),
    ]


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_steer_jumps_ahead_of_queued_prompts_but_not_earlier_steer(impl):
    engine_cls, scripted_cls, _ = impl
    model = scripted_cls([{"do": "identity"}] * 4)
    engine = make_engine(engine_cls, runner=model)
    engine.submit("work one", item_id="w1")
    engine.submit("work two", item_id="w2")
    engine.submit(
        "correct course", kind="steer", steer_token=STEER_TOKEN, item_id="s1"
    )
    engine.submit("also this", kind="steer", steer_token=STEER_TOKEN, item_id="s2")
    done = engine.drain()
    assert [d["text"] for d in done] == [
        "correct course",
        "also this",
        "work one",
        "work two",
    ]


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_finish_cancels_queued_work_and_is_terminal_and_idempotent(impl):
    engine_cls, scripted_cls, _ = impl
    model = scripted_cls([{"do": "identity"}])
    engine = make_engine(engine_cls, runner=model)
    engine.submit("never runs", item_id="n1")
    result = engine.finish("operator done")
    assert result["finished"] is True
    assert [outcome(i) for i in result["cancelled"]] == [
        ("never runs", "prompt", "n1", "cancelled", None,
         "run finished: operator done", "untrusted")
    ]
    assert engine.finish()["finished"] is False
    with pytest.raises(RuntimeError):
        engine.submit("too late")
    with pytest.raises(RuntimeError):
        engine.resume()
    assert stream(engine)[-1] == (
        2,
        "run_finished",
        {"reason": "operator done", "cancelled": 1},
    )


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_pause_blocks_delivery_until_resume(impl):
    # Mirrors test_pause_blocks_delivery_until_resume.
    engine_cls, scripted_cls, _ = impl
    model = scripted_cls([{"do": "identity"}])
    engine = make_engine(engine_cls, runner=model)
    engine.submit("held", item_id="h1")
    engine.pause()
    assert engine.run_next() is None
    done = engine.resume()
    assert [d["text"] for d in done] == ["held"]
    assert engine.state == "idle"


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_runner_failure_fails_item_and_run_with_error_recorded(impl):
    # Mirrors test_runner_failure_fails_item_and_run_with_error_recorded.
    engine_cls, scripted_cls, _ = impl
    model = scripted_cls(
        [{"do": "fail", "type": "RuntimeError", "message": "engine gone"}]
    )
    engine = make_engine(engine_cls, runner=model)
    engine.submit("do it", item_id="d1")
    item = engine.run_next()
    assert item is not None
    assert item["status"] == "failed"
    assert item["error"] == "RuntimeError: engine gone"
    assert engine.state == "failed"


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_steer_requires_credential_not_just_origin_label(impl):
    engine_cls, _, _ = impl
    engine = make_engine(engine_cls, runner=lambda item: item["text"])
    with pytest.raises(PermissionError):
        engine.submit("evil", kind="steer", origin="operator")
    with pytest.raises(PermissionError):
        engine.submit("evil", kind="steer", origin="operator", steer_token="wrong-token-123456")
    with pytest.raises(PermissionError):
        engine.submit("evil", kind="steer", origin="remote", steer_token=STEER_TOKEN)
    steer = engine.submit("correct", kind="steer", steer_token=STEER_TOKEN, item_id="s1")
    assert steer["origin"] == "operator"


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_validation_precedes_steer_authorization(impl):
    # Mirrors test_handle_validation_precedes_steer_authorization.
    engine_cls, _, _ = impl
    engine = make_engine(engine_cls, runner=lambda item: item["text"])
    with pytest.raises(ValueError):
        engine.submit("", kind="steer", steer_token="wrong-token-123456")
    with pytest.raises(ValueError):
        engine.submit("x", kind="bogus", steer_token="wrong-token-123456")
    with pytest.raises(PermissionError):
        engine.submit("valid text", kind="steer", steer_token="wrong-token-123456")


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_steer_submitted_by_runner_jumps_queued_prompts(impl):
    # Mirrors test_steer_submitted_by_runner_jumps_queued_prompts: the
    # runner calls back into the engine mid-run on both paths.
    engine_cls, _, _ = impl
    holder: dict[str, Any] = {}

    def runner(item: dict) -> Any:
        if item["text"] == "work":
            holder["engine"].submit(
                "correct course", kind="steer", steer_token=STEER_TOKEN, item_id="s1"
            )
        return item["text"]

    engine = make_engine(engine_cls, runner=runner)
    holder["engine"] = engine
    engine.submit("work", item_id="w1")
    engine.submit("later prompt", item_id="w2")
    done = engine.drain()
    assert [d["text"] for d in done] == ["work", "correct course", "later prompt"]


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_consecutive_steers_bounded_so_prompts_are_not_starved(impl):
    # Mirrors the bounded-steer half of
    # test_steer_origin_rejected_and_consecutive_steers_bounded.
    engine_cls, _, _ = impl
    holder: dict[str, Any] = {}
    seen: list[str] = []
    steer_count = [0]

    def looping(item: dict) -> Any:
        seen.append(item["text"])
        if item["kind"] == "steer":
            steer_count[0] += 1
            if steer_count[0] <= 2:
                holder["engine"].submit(
                    "again", kind="steer", steer_token=STEER_TOKEN
                )
        return item["text"]

    engine = make_engine(
        engine_cls, runner=looping, max_consecutive_steers=2
    )
    holder["engine"] = engine
    engine.submit("operator work", item_id="w1")
    engine.submit("correct", kind="steer", steer_token=STEER_TOKEN, item_id="s1")
    done = engine.drain()
    assert done[2]["text"] == "operator work"
    assert seen[:3] == ["correct", "again", "operator work"]


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_finish_during_runner_cancels_before_run_finished(impl):
    # Mirrors test_finish_during_runner_cancels_before_run_finished_no_prompt_done.
    engine_cls, _, _ = impl
    holder: dict[str, Any] = {}

    def runner(item: dict) -> Any:
        holder["engine"].finish("stop now")
        return "late"

    engine = make_engine(engine_cls, runner=runner)
    holder["engine"] = engine
    engine.submit("work", item_id="w1")
    engine.submit("queued", item_id="w2")
    ran = engine.run_next()
    assert ran is not None
    assert ran["status"] == "cancelled"
    assert ran["result"] is None
    kinds = [kind for _, kind, _ in stream(engine)]
    assert "prompt_done" not in kinds
    assert kinds.index("prompt_cancelled") < kinds.index("run_finished")
    finished = [d for _, k, d in stream(engine) if k == "run_finished"][-1]
    assert finished["cancelled"] == 2
    item2 = engine.item("w2")
    assert item2 is not None and item2["status"] == "cancelled"


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_engine_without_runner_refuses_to_run(impl):
    # Mirrors test_handle_without_runner_refuses_to_run.
    engine_cls, _, _ = impl
    engine = make_engine(engine_cls)
    engine.submit("queued only", item_id="q1")
    assert engine.pending_len() == 1
    with pytest.raises(RuntimeError):
        engine.run_next()
    assert engine.resume() == []


@pytest.mark.parametrize("impl", IMPLS, ids=IDS)
def test_event_log_semantics(impl):
    _, _, log_cls = impl
    log = log_cls()
    assert log.cursor() == 0
    event = {"kind": "k", "run_id": RUN_ID, "detail": {}, "at": 1.5}
    assert log.append(event) == 1
    assert log.append({**event, "kind": "k2"}) == 2
    assert log.cursor() == 2
    drained = log.drain()
    assert [e["kind"] for e in drained] == ["k", "k2"]
    assert [e["seq"] for e in log.drain(after_seq=1, max=1)] == [2]
    bounded = log_cls(capacity=2)
    for kind in ("a", "b", "c"):
        bounded.append({**event, "kind": kind})
    assert bounded.dropped_count() == 1
    assert [e["kind"] for e in bounded.drain()] == ["b", "c"]


def test_wrapper_selection_and_capability_fragment():
    import omega_prime.native as native

    assert native.IMPLEMENTATION in ("rust", "python")
    caps = native.capabilities()
    assert caps["contract_version"] == native.CONTRACT_VERSION
    assert caps["native_core"] == native.IMPLEMENTATION
    assert caps["subsystems"]["loop_engine"] is True
    fragment = native.capability_fragment()
    assert fragment["native_core"] == native.IMPLEMENTATION
    assert fragment["contract_version"] == native.CONTRACT_VERSION


@pytest.mark.native
def test_native_engine_is_the_selected_implementation():
    pytest.importorskip(
        "omega_prime._native", reason="native core not built in this environment"
    )
    import omega_prime.native as native

    assert native.IMPLEMENTATION == "rust"
    assert native.core_version() is not None
