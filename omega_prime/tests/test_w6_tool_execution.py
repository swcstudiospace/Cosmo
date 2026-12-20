"""W6.6: batch partitioning, order guarantees, and error isolation."""

from __future__ import annotations

from omega_prime.agent.tool_execution import (
    execute_tool_batch,
    plan_tool_batch_segments,
    should_parallelize_tool_batch,
)


def _call(name: str, call_id: str, arguments: str = "{}") -> dict:
    return {"id": call_id, "function": {"name": name, "arguments": arguments}}


def test_all_parallel_safe_batch_is_one_parallel_segment():
    calls = [
        _call("read_file", "a"),
        _call("web_search", "b"),
        _call("search_files", "c"),
    ]
    segments = plan_tool_batch_segments(calls)
    assert [(kind, [c["id"] for c in group]) for kind, group in segments] == [
        ("parallel", ["a", "b", "c"])
    ]
    assert should_parallelize_tool_batch(calls) is True


def test_barrier_splits_and_merges_sequential_in_order():
    calls = [
        _call("read_file", "a"),
        _call("web_search", "b"),
        _call("write_file", "c"),  # unlisted: sequential barrier
        _call("clarify", "d"),  # never-parallel: merges with the barrier segment
        _call("read_file", "e"),  # single parallel run demotes to sequential
    ]
    segments = plan_tool_batch_segments(calls)
    assert [(kind, [c["id"] for c in group]) for kind, group in segments] == [
        ("parallel", ["a", "b"]),
        ("sequential", ["c", "d", "e"]),
    ]
    assert should_parallelize_tool_batch(calls) is False


def test_unparseable_arguments_are_a_barrier():
    calls = [_call("read_file", "a"), _call("read_file", "b", "{not json")]
    segments = plan_tool_batch_segments(calls)
    kinds = [(kind, [c["id"] for c in group]) for kind, group in segments]
    # The lone parallel-safe call demotes to sequential and merges with the barrier.
    assert kinds == [("sequential", ["a", "b"])]


def test_execute_preserves_order_and_isolates_errors():
    calls = [_call("read_file", "a"), _call("explode", "b"), _call("web_search", "c")]
    ran: list[str] = []

    def executor(name: str, arguments: dict) -> str:
        ran.append(name)
        if name == "explode":
            raise RuntimeError("boom")
        return f"ok:{name}"

    # explode is unlisted (sequential), so segments keep strict ordering.
    results = execute_tool_batch(calls, executor)
    assert [r.call_id for r in results] == ["a", "b", "c"]
    assert [r.ok for r in results] == [True, False, True]
    assert results[0].content == "ok:read_file"
    assert "boom" in (results[1].error or "")
    assert results[1].content.startswith("error:")
    assert results[2].content == "ok:web_search"
    assert ran == ["read_file", "explode", "web_search"]
    assert results[1].to_message()["role"] == "tool"


def test_parallel_segment_error_does_not_abort_batch():
    calls = [_call("read_file", "a"), _call("read_file", "b"), _call("read_file", "c")]

    def executor(name: str, arguments: dict) -> str:
        raise ValueError("always fails")

    results = execute_tool_batch(calls, executor)
    assert len(results) == 3
    assert all(not r.ok for r in results)
    assert [r.call_id for r in results] == ["a", "b", "c"]


def test_executor_error_string_is_an_error_envelope():
    calls = [_call("read_file", "a")]
    results = execute_tool_batch(calls, lambda name, args: "error: denied")
    assert results[0].ok is False
    assert results[0].error == "denied"
