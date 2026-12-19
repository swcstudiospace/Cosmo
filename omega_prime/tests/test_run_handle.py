"""Wave 5 clean-room core contract: RunHandle + PromptQueue semantics."""

from typing import Any

import pytest

from omega_prime.agent.conversation_loop import (
    PromptQueue as _PromptQueue,
)
from omega_prime.agent.conversation_loop import (
    PromptStatus,
    RunState,
)
from omega_prime.agent.conversation_loop import (
    RunHandle as _RunHandle,
)

# Out-of-band provisioning: the production classes deliberately expose no
# public ``steer_token`` (any holder of the handle could otherwise read
# the credential and launder itself as operator). Tests provision a fixed
# token through the constructor, as a trusted host would, and these
# subclasses surface that test-only token under the old attribute name.
STEER_TOKEN = "test-steer-token-00000001"


class PromptQueue(_PromptQueue):
    def __init__(self, *args, steer_token=STEER_TOKEN, **kw):
        super().__init__(*args, steer_token=steer_token, **kw)

    @property
    def steer_token(self):
        return STEER_TOKEN


class RunHandle(_RunHandle):
    def __init__(self, *args, steer_token=STEER_TOKEN, **kw):
        super().__init__(*args, steer_token=steer_token, **kw)

    @property
    def steer_token(self):
        return STEER_TOKEN


def test_steer_token_is_not_readable_from_production_objects():
    assert (
        not hasattr(_PromptQueue(), "steer_token")
        or isinstance(getattr(type(_PromptQueue()), "steer_token", None), property)
        is False
    )
    assert _PromptQueue.__dict__.get("steer_token") is None
    assert _RunHandle.__dict__.get("steer_token") is None


def test_queue_is_fifo_for_prompts():
    q = PromptQueue()
    a = q.submit("first")
    b = q.submit("second")
    assert q.next() is a
    assert q.next() is b
    assert q.next() is None


def test_steer_jumps_ahead_of_queued_prompts_but_not_earlier_steer():
    q = PromptQueue()
    q.submit("work one")
    q.submit("work two")
    s1 = q.submit("correct course", kind="steer", steer_token=q.steer_token)
    s2 = q.submit("also this", kind="steer", steer_token=q.steer_token)
    assert q.next() is s1
    assert q.next() is s2
    nxt = q.next()
    assert nxt is not None
    assert nxt.text == "work one"


def test_steer_snapshot_survives_kind_mutation_and_id_reuse_shape():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    prompt = q.submit("work")
    steer = PromptItem(text="correct", kind="steer", origin="operator")
    q.submit_item(steer, steer_token=q.steer_token)
    steer.kind = "prompt"  # caller mutation must not demote queued steer
    prompt.item_id = steer.item_id  # duplicate/mutated ids must not matter
    assert q.next() is steer
    assert q.next() is prompt


def test_queue_rejects_empty_text_and_unknown_kind():
    q = PromptQueue()
    with pytest.raises(ValueError):
        q.submit("   ")
    with pytest.raises(ValueError):
        q.submit("x", kind="shout")


def test_handle_drains_queue_through_runner_and_emits_events():
    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text.upper())  # type: ignore[func-returns-value]
    handle.submit_text("alpha")
    handle.submit_text("beta")
    done = handle.resume()
    assert [d.result for d in done] == ["ALPHA", "BETA"]
    assert seen == ["alpha", "beta"]
    kinds = [e.kind for e in handle.events]
    assert kinds.count("prompt_done") == 2
    assert handle.state is RunState.IDLE


def test_handle_without_runner_refuses_to_run():
    handle = RunHandle()
    handle.submit_text("queued only")
    assert len(handle.queue) == 1
    with pytest.raises(RuntimeError):
        handle.run_next()


def test_finish_cancels_queued_work_and_is_terminal_and_idempotent():
    handle = RunHandle(runner=lambda item: item.text)
    item = handle.submit_text("never runs")
    assert handle.finish("operator done") is True
    assert item.status is PromptStatus.CANCELLED
    assert handle.finish() is False
    with pytest.raises(RuntimeError):
        handle.submit_text("too late")
    with pytest.raises(RuntimeError):
        handle.resume()


def test_runner_failure_fails_item_and_run_with_error_recorded():
    def boom(item):
        raise RuntimeError("engine gone")

    handle = RunHandle(runner=boom)
    handle.submit_text("do it")
    item = handle.run_next()
    assert item is not None
    assert item.status is PromptStatus.FAILED
    assert "engine gone" in (item.error or "")
    assert handle.state is RunState.FAILED


def test_active_ids_released_on_all_terminal_paths():
    # Success: drained items must not linger in _active_ids.
    handle = RunHandle(runner=lambda item: item.text)
    handle.submit_text("one")
    handle.submit_text("two")
    handle.drain()
    assert handle.queue._active_ids == {}

    # Failure: the failed item's entry is released too.
    def boom(item):
        raise RuntimeError("engine gone")

    failing = RunHandle(runner=boom)
    failing.submit_text("do it")
    failing.run_next()
    assert failing.queue._active_ids == {}
    # finish() during the runner releases the entry immediately and
    # it stays released after the late runner result lands.
    finishing: Any = None

    def finish_runner(item):
        finishing.finish("stop")
        assert finishing.queue._active_ids == {}
        return "late"

    finishing = RunHandle(runner=finish_runner)
    finishing.submit_text("work")
    finishing.run_next()
    assert finishing.queue._active_ids == {}
    # finish() during prompt_started likewise leaves nothing behind.
    started = RunHandle(runner=lambda item: item.text)

    def listener(event):
        if event.kind == "prompt_started":
            started.finish("stop")

    started.subscribe(listener)
    started.submit_text("work")
    started.run_next()
    assert started.queue._active_ids == {}


def test_pause_blocks_delivery_until_resume():
    parked = RunHandle(runner=lambda item: item.text)
    parked.submit_text("held")
    parked.pause()
    assert parked.run_next() is None
    done = parked.resume()
    assert [d.text for d in done] == ["held"]


def test_double_submit_of_same_item_is_refused():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    item = PromptItem(text="once")
    q.submit_item(item)
    with pytest.raises(ValueError):
        q.submit_item(item)
    assert q.next() is item


def test_resume_from_inside_runner_is_a_noop_not_reentrant():
    seen = []
    handle: Any = None

    def runner(item):
        seen.append(item.text)
        if handle is not None:
            assert handle.resume() == []
        return item.text

    handle = RunHandle(runner=runner)
    handle.submit_text("one")
    handle.submit_text("two")
    done = handle.drain()
    assert seen == ["one", "two"]
    assert [d.text for d in done] == ["one", "two"]


def test_runner_pause_mid_run_still_emits_prompt_done_and_stops_drain():
    handle: Any = None

    def runner(item):
        handle.pause()
        return item.text.upper()

    handle = RunHandle(runner=runner)
    handle.submit_text("first")
    handle.submit_text("second")
    done = handle.drain()
    assert [d.text for d in done] == ["first"]
    assert handle.state is RunState.PAUSED
    assert [e.kind for e in handle.events].count("prompt_done") == 1


def test_steer_submitted_by_runner_jumps_queued_prompts():
    handle: Any = None

    def runner(item):
        if item.text == "work":
            handle.submit_steer("correct course", steer_token=handle.steer_token)
        return item.text

    handle = RunHandle(runner=runner)
    handle.submit_text("work")
    handle.submit_text("later prompt")
    done = handle.drain()
    assert [d.text for d in done] == ["work", "correct course", "later prompt"]


def test_subscriber_run_next_during_prompt_started_and_done_is_not_reentrant():
    seen, nested = [], []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]
    fired = set()

    def listener(event):
        if event.kind in ("prompt_started", "prompt_done") and event.kind not in fired:
            fired.add(event.kind)
            nested.append((event.kind, handle.run_next(), handle.drain()))

    handle.subscribe(listener)
    handle.submit_text("one")
    handle.submit_text("two")
    done = handle.drain()
    assert seen == ["one", "two"]
    assert [d.text for d in done] == ["one", "two"]
    assert nested == [("prompt_started", None, []), ("prompt_done", None, [])]


def test_subscriber_pause_during_prompt_started_prevents_runner_until_resume():
    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]
    paused_once: list[bool] = []

    def listener(event):
        if event.kind == "prompt_started" and not paused_once:
            paused_once.append(True)
            handle.pause()

    handle.subscribe(listener)
    handle.submit_text("one")
    handle.submit_text("two")
    assert handle.drain() == []
    assert seen == [] and handle.state is RunState.PAUSED
    assert [d.text for d in handle.resume()] == ["one", "two"]
    assert seen == ["one", "two"]


def test_pause_during_prompt_started_steer_first_and_single_start():
    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]
    fired: list[bool] = []

    def listener(event):
        if event.kind == "prompt_started" and not fired:
            fired.append(True)
            handle.submit_steer("correct course", steer_token=handle.steer_token)
            handle.pause()

    handle.subscribe(listener)
    first = handle.submit_text("one")
    handle.submit_text("two")
    assert handle.drain() == []
    assert seen == []
    assert [d.text for d in handle.resume()] == ["correct course", "one", "two"]
    starts = [
        e
        for e in handle.events
        if e.kind == "prompt_started" and e.detail.get("item_id") == first.item_id
    ]
    assert len(starts) == 1


def test_subscriber_finish_during_prompt_started_prevents_runner():
    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]

    def listener(event):
        if event.kind == "prompt_started":
            handle.finish("stop")

    handle.subscribe(listener)
    first = handle.submit_text("one")
    second = handle.submit_text("two")
    assert handle.drain() == []
    assert seen == []
    assert first.status is PromptStatus.CANCELLED
    assert second.status is PromptStatus.CANCELLED


def test_runner_pause_then_resume_inside_runner_honours_resume():
    seen = []
    handle: Any = None

    def runner(item):
        seen.append(item.text)
        if item.text == "one":
            handle.pause()
            assert handle.resume() == []
        return item.text

    handle = RunHandle(runner=runner)
    handle.submit_text("one")
    handle.submit_text("two")
    done = handle.drain()
    assert seen == ["one", "two"]
    assert [d.text for d in done] == ["one", "two"]
    assert handle.state is RunState.IDLE


def test_resume_between_manual_run_next_calls_drains_remaining():
    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]
    handle.submit_text("one")
    handle.submit_text("two")
    handle.submit_text("three")
    first_run = handle.run_next()
    assert first_run is not None
    assert first_run.text == "one"
    assert handle.state is RunState.RUNNING
    assert [d.text for d in handle.resume()] == ["two", "three"]
    assert seen == ["one", "two", "three"]


def test_mutated_steer_reports_and_requeues_as_steer():
    from omega_prime.agent.conversation_loop import PromptItem

    seen = []
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text)  # type: ignore[func-returns-value]
    fired: list[bool] = []

    def listener(event):
        if event.kind == "prompt_started" and not fired:
            fired.append(True)
            handle.submit_steer("later steer", steer_token=handle.steer_token)
            handle.pause()

    handle.subscribe(listener)
    steer = handle.submit(
        PromptItem(text="correct course", kind="steer", origin="operator"),
        steer_token=handle.steer_token,
    )
    steer.kind = "prompt"  # caller mutation must not change queued kind
    handle.submit_text("work")
    assert handle.drain() == []
    starts = [
        e
        for e in handle.events
        if e.kind == "prompt_started" and e.detail.get("item_id") == steer.item_id
    ]
    assert [e.detail.get("prompt_kind") for e in starts] == ["steer"]
    assert [d.text for d in handle.resume()] == [
        "correct course",
        "later steer",
        "work",
    ]


def test_subscribers_receive_events_and_bad_listeners_do_not_break_the_run():
    handle = RunHandle(runner=lambda item: 1)

    def bad(event):
        raise ValueError("listener bug")

    got: list[Any] = []
    handle.subscribe(bad)
    handle.subscribe(got.append)
    handle.submit_text("x")
    handle.drain()
    assert any(e.kind == "prompt_done" for e in got)


def test_finish_during_prompt_started_emits_prompt_cancelled_and_counts_it():
    handle = RunHandle(runner=lambda item: item.text)

    def listener(event):
        if event.kind == "prompt_started":
            handle.finish("stop")

    handle.subscribe(listener)
    first = handle.submit_text("one")
    second = handle.submit_text("two")
    assert handle.drain() == []
    cancelled = [e for e in handle.events if e.kind == "prompt_cancelled"]
    assert [e.detail["item_id"] for e in cancelled] == [first.item_id]
    finished = [e for e in handle.events if e.kind == "run_finished"]
    assert finished[-1].detail["cancelled"] == 2
    assert first.status is PromptStatus.CANCELLED
    assert second.status is PromptStatus.CANCELLED


def test_finish_after_pause_during_prompt_started_emits_prompt_cancelled():
    handle = RunHandle(runner=lambda item: item.text)
    fired: list[bool] = []

    def listener(event):
        if event.kind == "prompt_started" and not fired:
            fired.append(True)
            handle.pause()

    handle.subscribe(listener)
    first = handle.submit_text("one")
    second = handle.submit_text("two")
    assert handle.drain() == []
    assert handle.finish("stop") is True
    cancelled = [e for e in handle.events if e.kind == "prompt_cancelled"]
    assert [e.detail["item_id"] for e in cancelled] == [first.item_id]
    kinds = [e.kind for e in handle.events]
    assert kinds.index("prompt_cancelled") < kinds.index("run_finished")
    assert handle.events[kinds.index("run_finished")].detail["cancelled"] == 2
    assert first.status is PromptStatus.CANCELLED
    assert second.status is PromptStatus.CANCELLED


def test_prompt_started_inplace_result_mutation_does_not_forge_paused_resume():
    from omega_prime.agent.conversation_loop import PromptItem

    seen = []
    handle = RunHandle(
        runner=lambda item: seen.append(dict(item.result)) or item.result  # type: ignore[func-returns-value]
    )
    item = PromptItem(text="work", result={"x": "original"})
    handle.submit(item)
    fired: list[bool] = []

    def listener(event):
        if event.kind == "prompt_started" and not fired:
            fired.append(True)
            item.result["x"] = "forged"
            handle.pause()

    handle.subscribe(listener)
    assert handle.drain() == []
    assert seen == []
    done = handle.resume()
    assert seen == [{"x": "original"}]
    assert done[0].result == {"x": "original"}


def test_post_submit_text_and_id_mutation_do_not_change_executed_payload():
    seen = []
    handle = RunHandle(
        runner=lambda item: seen.append((item.item_id, item.text)) or item.text  # type: ignore[func-returns-value]
    )
    item = handle.submit_text("original")
    queued_id = item.item_id
    item.text = "swapped"
    item.item_id = "forged-id"
    done = handle.drain()
    assert seen == [(queued_id, "original")]
    assert [d.text for d in done] == ["original"]
    assert done[0].item_id == queued_id


def test_post_submit_status_mutation_cannot_drop_or_uncount_items():
    q = PromptQueue()
    item = q.submit("work")
    item.status = PromptStatus.DONE
    item.result = "forged"
    item.error = "forged"
    assert q.pending == [item] and len(q) == 1
    assert q.next() is item and item.status is PromptStatus.ACTIVE
    q2 = PromptQueue()
    other = q2.submit("never")
    other.status = PromptStatus.ACTIVE
    assert q2.cancel_all("stop") == 1
    assert other.status is PromptStatus.CANCELLED and other.error == "stop"


def test_runner_exception_after_pause_resume_inside_runner_fails_run():
    handle: Any = None

    def runner(item):
        handle.pause()
        handle.resume()
        raise RuntimeError("boom")

    handle = RunHandle(runner=runner)
    first = handle.submit_text("work")
    second = handle.submit_text("queued")
    handle.run_next()
    assert first.status is PromptStatus.FAILED
    assert second.status is PromptStatus.CANCELLED
    assert handle.state is RunState.FAILED


def test_finish_during_runner_cancels_before_run_finished_no_prompt_done():
    handle: Any = None

    def runner(item):
        handle.finish("stop now")
        return "late"

    handle = RunHandle(runner=runner)
    item = handle.submit_text("work")
    handle.submit_text("queued")
    handle.run_next()
    kinds = [e.kind for e in handle.events]
    assert item.status is PromptStatus.CANCELLED
    assert "prompt_done" not in kinds
    assert kinds.index("prompt_cancelled") < kinds.index("run_finished")
    assert handle.events[kinds.index("run_finished")].detail["cancelled"] == 2


def test_steer_origin_rejected_and_consecutive_steers_bounded():
    handle = RunHandle(runner=lambda item: item.text)
    with pytest.raises(PermissionError):
        handle.submit_steer("evil", origin="remote")
    seen = []

    steer_count = [0]

    def looping(item):
        seen.append(item.text)
        if item.kind == "steer":
            steer_count[0] += 1
            if steer_count[0] <= 2:
                handle2.submit_steer("again", steer_token=handle2.steer_token)
        return item.text

    handle2 = RunHandle(runner=looping, max_consecutive_steers=2)
    handle2.submit_text("operator work")
    handle2.submit_steer("correct", steer_token=handle2.steer_token)
    done = handle2.drain()
    assert done[2].text == "operator work"  # prompt not starved by steer loop
    assert seen[:3] == ["correct", "again", "operator work"]


def test_requeue_snapshots_explicit_fields_not_live_item():
    q = PromptQueue()
    item = q.submit("work")
    text, item_id = item.text, item.item_id
    orig_at, orig_origin = item.submitted_at, item.origin
    popped = q.next()
    assert popped is not None
    popped.submitted_at = 0.0
    popped.origin = "remote"
    popped.result = "forged"
    popped.error = "forged"
    popped.status = PromptStatus.ACTIVE
    q._requeue(
        popped,
        "prompt",
        text,
        item_id,
        status=PromptStatus.QUEUED,
        result=None,
        error=None,
        submitted_at=orig_at,
        origin=orig_origin,
    )
    assert popped.submitted_at == orig_at and popped.origin == orig_origin
    assert popped.result is None and popped.error is None
    assert popped.status is PromptStatus.QUEUED
    assert q.next() is item
    assert item.submitted_at == orig_at and item.origin == orig_origin


def test_pause_requeue_preserves_submitted_at_and_origin_snapshot():
    seen = []
    handle = RunHandle(
        runner=lambda item: (
            seen.append((item.text, item.submitted_at, item.origin)) or item.text  # type: ignore[func-returns-value]
        )
    )
    fired: list[bool] = []
    holder: dict[str, Any] = {}

    def listener(event):
        if event.kind == "prompt_started" and not fired:
            fired.append(True)
            item = holder["item"]
            item.submitted_at = 0.0
            item.origin = "remote"
            item.result = "forged"
            item.error = "forged"
            item.status = PromptStatus.DONE
            handle.pause()

    handle.subscribe(listener)
    item = handle.submit_text("one")
    holder["item"] = item
    orig_at, orig_origin = item.submitted_at, item.origin
    assert handle.drain() == []
    assert item.submitted_at == orig_at and item.origin == orig_origin
    assert item.result is None and item.error is None
    assert item.status is PromptStatus.QUEUED
    assert [d.text for d in handle.resume()] == ["one"]
    assert seen == [("one", orig_at, orig_origin)]
    assert item.submitted_at == orig_at and item.origin == orig_origin


def test_duplicate_item_id_while_active_is_refused():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    first = q.submit("one")
    popped = q.next()
    assert popped is first
    with pytest.raises(ValueError):
        q.submit_item(PromptItem(text="two", item_id=first.item_id))


def test_repop_after_requeue_does_not_inflate_consecutive_steers():
    q = PromptQueue(max_consecutive_steers=3)
    steer = q.submit("correct course", kind="steer", steer_token=q.steer_token)
    popped = q.next()
    assert popped is not None
    assert q._consecutive_steers == 1
    q._requeue(
        popped,
        "steer",
        popped.text,
        popped.item_id,
        status=PromptStatus.QUEUED,
        result=None,
        error=None,
        submitted_at=popped.submitted_at,
        origin=popped.origin,
    )
    assert q.next() is steer
    assert q._consecutive_steers == 1


def test_steer_requires_credential_not_just_origin_label():
    from omega_prime.agent.conversation_loop import PromptItem

    handle = RunHandle(runner=lambda item: item.text)
    assert PromptItem(text="x").origin == "untrusted"
    with pytest.raises(PermissionError):
        handle.submit_steer("evil", origin="operator")
    with pytest.raises(PermissionError):
        handle.submit_steer("evil", origin="operator", source="operator")
    with pytest.raises(PermissionError):
        handle.submit_steer("evil", steer_token="wrong-token-123456")
    q = PromptQueue()
    with pytest.raises(PermissionError):
        q.submit("evil", kind="steer", origin="operator")
    handle.submit_text("work")
    steer = handle.submit_steer("correct", steer_token=handle.steer_token)
    assert handle.queue.next() is steer


def test_submit_item_does_not_mutate_caller_and_snapshots_nested_result():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    item = PromptItem(
        text="correct course", kind="prompt", origin="untrusted", result={"nested": [1]}
    )
    q.submit_item(item, kind="steer", origin="operator", steer_token=q.steer_token)
    assert item.kind == "prompt" and item.origin == "untrusted"
    item.result["nested"].append(2)
    popped = q.next()
    assert popped is item
    assert popped.kind == "steer" and popped.origin == "operator"
    assert popped.result == {"nested": [1]}


def test_reuse_of_same_object_after_cancel_is_refused():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    item = PromptItem(text="work")
    q.submit_item(item)
    q.cancel_all("stop")
    item.status = PromptStatus.QUEUED
    with pytest.raises(ValueError):
        q.submit_item(item)


def test_handle_validation_precedes_steer_authorization():
    handle = RunHandle(runner=lambda item: item.text)
    with pytest.raises(ValueError):
        handle.submit("", kind="steer", steer_token="wrong-token-123456")
    with pytest.raises(ValueError):
        handle.submit("x", kind="bogus", steer_token="wrong-token-123456")
    with pytest.raises(ValueError):
        handle.submit_steer("   ", steer_token="wrong-token-123456")
    with pytest.raises(PermissionError):
        handle.submit_steer("valid text", steer_token="wrong-token-123456")


def test_runner_inplace_result_mutation_does_not_forge_cancelled_result():
    from omega_prime.agent.conversation_loop import PromptItem

    handle: Any = None

    def runner(item):
        item.result["x"] = "forged"
        handle.finish("stop")
        return "late"

    handle = RunHandle(runner=runner)
    item = PromptItem(text="work", result={"x": "original"})
    handle.submit(item)
    handle.run_next()
    assert item.status is PromptStatus.CANCELLED
    assert item.result == {"x": "original"}
