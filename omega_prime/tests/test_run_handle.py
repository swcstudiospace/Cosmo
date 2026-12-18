"""Wave 5 clean-room core contract: RunHandle + PromptQueue semantics."""

import pytest

from omega_prime.agent.conversation_loop import (
    PromptQueue,
    PromptStatus,
    RunHandle,
    RunState,
)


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
    s1 = q.submit("correct course", kind="steer")
    s2 = q.submit("also this", kind="steer")
    assert q.next() is s1
    assert q.next() is s2
    assert q.next().text == "work one"


def test_steer_snapshot_survives_kind_mutation_and_id_reuse_shape():
    from omega_prime.agent.conversation_loop import PromptItem

    q = PromptQueue()
    prompt = q.submit("work")
    steer = PromptItem(text="correct", kind="steer")
    q.submit_item(steer)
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
    handle = RunHandle(runner=lambda item: seen.append(item.text) or item.text.upper())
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
    assert item.status is PromptStatus.FAILED
    assert "engine gone" in item.error
    assert handle.state is RunState.FAILED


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
    handle = None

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
    handle = None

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
    handle = None

    def runner(item):
        if item.text == "work":
            handle.submit_steer("correct course")
        return item.text

    handle = RunHandle(runner=runner)
    handle.submit_text("work")
    handle.submit_text("later prompt")
    done = handle.drain()
    assert [d.text for d in done] == ["work", "correct course", "later prompt"]


def test_subscribers_receive_events_and_bad_listeners_do_not_break_the_run():
    handle = RunHandle(runner=lambda item: 1)

    def bad(event):
        raise ValueError("listener bug")

    got = []
    handle.subscribe(bad)
    handle.subscribe(got.append)
    handle.submit_text("x")
    handle.drain()
    assert any(e.kind == "prompt_done" for e in got)
