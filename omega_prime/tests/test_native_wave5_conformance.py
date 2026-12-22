"""Conformance: the Wave 5 ports (prime-agent + hermes-agent + Evot),
two engines, one protocol.

Rows PA-2/PA-3 (response assembly + tool pairing), PA-4 (streaming +
abort), PA-6 (SSE decoding + resilience), PA-9 (session engine),
O-6 (compaction mechanics), E-2 (retry machinery), E-3 (engine tools)
and E-4 (spill) run unchanged against the pure-Python fallback and,
when the compiled module is present, the Rust core through the PyO3
shim. Both engines must produce identical outcomes — including error
messages — because the fallback is a supported configuration, not a
degradation (pyo3-contract.md §6/§7).

Known executor-level divergence, recorded in the phase record: a spill
I/O failure raises ``ValueError`` in both engines with the message
``spill io: ...``, but the OS error rendering inside the message is the
host runtime's own (Rust ``io::Error`` Display vs Python ``OSError``
str), so only the exception type and prefix are asserted there.
"""

from __future__ import annotations

from typing import Any

import pytest

from omega_prime.native import fallback as fb

IMPLS: list[dict[str, Any]] = [
    {
        "MessageTokenCache": fb.FallbackMessageTokenCache,
        "SpillStore": fb.FallbackSpillStore,
        "SseDecoder": fb.FallbackSseDecoder,
        "AbortFlag": fb.FallbackAbortFlag,
        "ResponseAssembler": fb.FallbackResponseAssembler,
        "SessionInbox": fb.FallbackSessionInbox,
        "TurnBoundaryLog": fb.FallbackTurnBoundaryLog,
        "AutoRetry": fb.FallbackAutoRetry,
        "DecisionLog": fb.FallbackDecisionLog,
        "SemanticEdgeLog": fb.FallbackSemanticEdgeLog,
        "CompactionTraceLog": fb.FallbackCompactionTraceLog,
        "ToolRegistry": fb.FallbackToolRegistry,
        "compact_count_message": fb.compact_count_message,
        "compact_estimate_transcript": fb.compact_estimate_transcript,
        "compact_calculate_context_tokens": fb.compact_calculate_context_tokens,
        "compact_slice": fb.compact_slice,
        "compact_prune": fb.compact_prune,
        "retry_delay_ms": fb.retry_delay_ms,
        "retry_schedule": fb.retry_schedule,
        "classify_provider_error": fb.classify_provider_error,
        "should_retry_error": fb.should_retry_error,
        "is_context_overflow_message": fb.is_context_overflow_message,
        "parse_retry_after_ms": fb.parse_retry_after_ms,
        "settle_post_turn": fb.settle_post_turn,
        "aborted_assistant_message": fb.aborted_assistant_message,
        "validate_tool_pairing": fb.validate_tool_pairing,
        "make_tool_result_message": fb.make_tool_result_message,
        "goal_continuation_decision": fb.goal_continuation_decision,
        "fork_notice_message": fb.fork_notice_message,
        "branch_has_notice": fb.branch_has_notice,
        "truncate_error": fb.truncate_error,
        "truncate_tool_text": fb.truncate_tool_text,
        "cap_tool_result_content": fb.cap_tool_result_content,
    }
]
try:
    from omega_prime import _native as _native_module
except Exception:  # module not built here: fallback-only run
    _native_module = None
if _native_module is not None:
    from omega_prime.native import native_impl as ni

    IMPLS.append(
        {
            "MessageTokenCache": ni.NativeMessageTokenCache,
            "SpillStore": ni.NativeSpillStore,
            "SseDecoder": ni.NativeSseDecoder,
            "AbortFlag": ni.NativeAbortFlag,
            "ResponseAssembler": ni.NativeResponseAssembler,
            "SessionInbox": ni.NativeSessionInbox,
            "TurnBoundaryLog": ni.NativeTurnBoundaryLog,
            "AutoRetry": ni.NativeAutoRetry,
            "DecisionLog": ni.NativeDecisionLog,
            "SemanticEdgeLog": ni.NativeSemanticEdgeLog,
            "CompactionTraceLog": ni.NativeCompactionTraceLog,
            "ToolRegistry": ni.NativeToolRegistry,
            "compact_count_message": ni.compact_count_message,
            "compact_estimate_transcript": ni.compact_estimate_transcript,
            "compact_calculate_context_tokens": ni.compact_calculate_context_tokens,
            "compact_slice": ni.compact_slice,
            "compact_prune": ni.compact_prune,
            "retry_delay_ms": ni.retry_delay_ms,
            "retry_schedule": ni.retry_schedule,
            "classify_provider_error": ni.classify_provider_error,
            "should_retry_error": ni.should_retry_error,
            "is_context_overflow_message": ni.is_context_overflow_message,
            "parse_retry_after_ms": ni.parse_retry_after_ms,
            "settle_post_turn": ni.settle_post_turn,
            "aborted_assistant_message": ni.aborted_assistant_message,
            "validate_tool_pairing": ni.validate_tool_pairing,
            "make_tool_result_message": ni.make_tool_result_message,
            "goal_continuation_decision": ni.goal_continuation_decision,
            "fork_notice_message": ni.fork_notice_message,
            "branch_has_notice": ni.branch_has_notice,
            "truncate_error": ni.truncate_error,
            "truncate_tool_text": ni.truncate_tool_text,
            "cap_tool_result_content": ni.cap_tool_result_content,
        }
    )

IDS = ["python-fallback"] + (["rust-native"] if _native_module is not None else [])


@pytest.fixture(params=IMPLS, ids=IDS)
def impl(request: Any) -> dict[str, Any]:
    return request.param


def _strip_at(records: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Drop the wall-clock ``at`` field: present in both engines, but
    its value is nondeterministic by design (phase record, PA-9)."""
    return [{k: v for k, v in r.items() if k != "at"} for r in records]


# -- O-6: compaction mechanics -------------------------------------------------


def test_compact_count_message(impl: dict[str, Any]) -> None:
    count = impl["compact_count_message"]
    # ceil(11 / 4) = 3 chars-tokens + 4 overhead
    assert count({"role": "user", "content": "hello world"}) == 7
    assert count({"role": "user", "content": ""}) == 4
    blocks = {
        "role": "assistant",
        "content": [
            {"type": "text", "text": "abcd"},
            {"type": "toolCall", "name": "read", "arguments": {"path": "/x"}},
        ],
    }
    # text = "abcd" + "read" + canonical JSON {"path":"/x"} (13 chars)
    # = 21 chars -> ceil(21/4) = 6 + 4 overhead
    assert count(blocks) == 10


def test_compact_calculate_context_tokens(impl: dict[str, Any]) -> None:
    calc = impl["compact_calculate_context_tokens"]
    assert calc({"contextTokens": 1234, "totalTokens": 9}) == 1234
    assert calc({"input": 100, "output": 50, "cacheRead": 10, "cacheWrite": 5}) == 165
    assert (
        calc({"input": 100, "output": 50, "cacheRead": 10, "cacheWrite": 5, "totalTokens": 200})
        == 200
    )
    assert (
        calc(
            {
                "input": 100,
                "output": 50,
                "cacheRead": 10,
                "cacheWrite": 5,
                "orchestration": {"input": 10, "output": 5, "cacheRead": 0},
            }
        )
        == 150
    )


def test_compact_estimate_transcript_anchor_and_tail(impl: dict[str, Any]) -> None:
    estimate = impl["compact_estimate_transcript"]
    plain = [
        {"role": "user", "content": "aaaa"},
        {"role": "assistant", "content": "bbbb"},
    ]
    assert estimate(plain) == 5 + 5
    anchored = [
        {"role": "user", "content": "x" * 400},
        {
            "role": "assistant",
            "content": "done",
            "stopReason": "stop",
            "usage": {"input": 900, "output": 100, "cacheRead": 0, "cacheWrite": 0},
        },
        {"role": "user", "content": "tail"},
    ]
    # anchor reports 1000 context tokens; only the tail is counted locally
    assert estimate(anchored) == 1000 + 5
    aborted_anchor = [
        {
            "role": "assistant",
            "content": "done",
            "stopReason": "aborted",
            "usage": {"input": 900, "output": 100, "cacheRead": 0, "cacheWrite": 0},
        }
    ]
    # an aborted turn is not a usage anchor: local counting applies
    assert estimate(aborted_anchor) == 5


def test_compact_slice_keeps_last_message(impl: dict[str, Any]) -> None:
    messages = [
        {"role": "user", "content": "a" * 40},
        {"role": "assistant", "content": "b" * 40},
        {"role": "user", "content": "c" * 40},
    ]
    sliced = impl["compact_slice"](messages, 28)
    assert sliced == [messages[1], messages[2]]
    # a budget smaller than one message still keeps the last message
    assert impl["compact_slice"](messages, 1) == [messages[2]]


def test_compact_prune_superseded_and_useless(impl: dict[str, Any]) -> None:
    call = {
        "role": "assistant",
        "content": [
            {"type": "toolCall", "id": "c1", "name": "read", "arguments": {"path": "/f"}},
            {"type": "toolCall", "id": "c2", "name": "read", "arguments": {"path": "/f"}},
        ],
    }
    first = {
        "role": "toolResult",
        "toolCallId": "c1",
        "content": [{"type": "text", "text": "old contents"}],
    }
    second = {
        "role": "toolResult",
        "toolCallId": "c2",
        "content": [{"type": "text", "text": "new contents"}],
    }
    result = impl["compact_prune"]([call, first, second])
    assert result["superseded"] == 1
    assert result["useless"] == 0
    assert result["messages"][1]["content"] == [
        {"type": "text", "text": "[Superseded by a newer read of this file]"}
    ]
    assert result["messages"][1]["pruned"] is True
    assert result["messages"][2]["content"] == second["content"]

    padded_ok = {
        "role": "toolResult",
        "toolCallId": "c9",
        "content": [{"type": "text", "text": "ok" + " " * 200}],
    }
    useless = impl["compact_prune"]([padded_ok])
    assert useless["useless"] == 1
    assert useless["messages"][0]["content"] == [
        {"type": "text", "text": "[Uneventful result elided]"}
    ]


def test_message_token_cache(impl: dict[str, Any]) -> None:
    cache = impl["MessageTokenCache"]()
    message = {"role": "user", "content": "hello world"}
    assert cache.count(message) == 7
    assert cache.count(message) == 7
    assert len(cache) == 1
    assert cache.invalidate(message) is True
    assert cache.invalidate(message) is False
    assert len(cache) == 0


# -- E-2 / PA-6: retry machinery ------------------------------------------------


def test_retry_delay_and_schedule(impl: dict[str, Any]) -> None:
    delay = impl["retry_delay_ms"]
    assert delay(10, 1, 0.5) == 2000
    assert delay(10, 2, 0.5) == 4000
    assert delay(10, 3, 0.5) == 8000
    assert delay(10, 1, 0.0) == 1600
    assert delay(10, 1, 1.0) == 2400
    assert delay(10, 10, 0.5) == 30000  # 30 s cap binds before jitter
    assert impl["retry_schedule"](3, [0.5, 0.5, 0.5]) == [2000, 4000, 8000]
    assert impl["retry_schedule"](0, []) == []


@pytest.mark.parametrize(
    "status,message,error_type,expected",
    [
        (413, "anything", None, "context_overflow"),
        (400, "", None, "context_overflow"),
        (None, "prompt is too long", None, "context_overflow"),
        (None, "rate limit hit", "rate_limit_error", "rate_limited"),
        (429, "slow down", None, "rate_limited"),
        (None, "x", "overloaded_error", "overloaded"),
        (529, "x", None, "overloaded"),
        (401, "x", None, "auth"),
        (None, "x", "permission_error", "auth"),
        (404, "x", None, "model_not_found"),
        (408, "x", None, "transient"),
        (503, "x", None, "transient"),
        (400, "bad request", None, "invalid_request"),
        (None, "rate limit exceeded, try again", None, "transient"),
        (None, "hello", None, "other"),
    ],
)
def test_classify_provider_error(
    impl: dict[str, Any], status: Any, message: str, error_type: Any, expected: str
) -> None:
    assert impl["classify_provider_error"](status, message, error_type) == expected


def test_should_retry_error(impl: dict[str, Any]) -> None:
    should = impl["should_retry_error"]
    assert should("transient", "x") is True
    assert should("rate_limited", "x") is True
    assert should("overloaded", "x") is True
    assert should("quota_limited", "x") is True
    assert should("invalid_request", "x") is False
    assert should("model_not_found", "x") is False
    assert should("auth", "x") is False
    assert should("context_overflow", "x") is False
    assert should("api", "rate limit, please retry") is True
    # the overflow veto beats an otherwise retryable api message
    assert should("api", "prompt is too long") is False


def test_context_overflow_phrases(impl: dict[str, Any]) -> None:
    is_overflow = impl["is_context_overflow_message"]
    assert is_overflow("Prompt is too long") is True
    assert is_overflow("input exceeds the context window") is True
    # a non-overflow phrase vetoes an overflow phrase in the same text
    assert is_overflow("rate limit: too many tokens") is False
    assert is_overflow("all good") is False


def test_parse_retry_after_ms(impl: dict[str, Any]) -> None:
    parse = impl["parse_retry_after_ms"]
    assert parse({"retry-after-ms": "1500"}, 0) == 1500
    assert parse({"Retry-After": "2"}, 0) == 2000
    # Sun, 06 Nov 1994 08:49:37 GMT == epoch 784111777 s
    assert (
        parse({"retry-after": "Sun, 06 Nov 1994 08:49:37 GMT"}, 784_111_000_000)
        == 777_000
    )
    # a date in the past clamps to zero, never negative
    assert (
        parse({"retry-after": "Sun, 06 Nov 1994 08:49:37 GMT"}, 784_112_000_000) == 0
    )
    assert parse({}, 0) is None
    assert parse({"retry-after": "not a date"}, 0) is None


# -- E-4: spill ------------------------------------------------------------------


def test_spill_threshold_and_reference(impl: dict[str, Any], tmp_path: Any) -> None:
    store = impl["SpillStore"](str(tmp_path / "spill"), threshold_bytes=10, preview_bytes=8)
    assert store.spill("small", "tiny") is None
    reference = store.spill_text("a/b c:d", "aaaa\nbbbb\ncccc")
    assert reference["size_bytes"] == 14
    assert reference["path"].endswith("a_b_c_d.txt")
    assert reference["preview"] == "aaaa"
    with open(reference["path"], encoding="utf-8") as handle:
        assert handle.read() == "aaaa\nbbbb\ncccc"
    big = store.spill("big", "x" * 11)
    assert big is not None
    assert big["size_bytes"] == 11
    assert store.path_for_key("big").endswith("big.txt")


def test_spill_io_error_is_value_error(impl: dict[str, Any], tmp_path: Any) -> None:
    blocker = tmp_path / "blocker"
    blocker.write_text("not a directory", encoding="utf-8")
    store = impl["SpillStore"](str(blocker / "spill"))
    with pytest.raises(ValueError) as caught:
        store.spill_text("k", "text")
    assert str(caught.value).startswith("spill io: ")


# -- PA-6: SSE decoding ------------------------------------------------------------


def test_sse_decoder_fragmented_crlf(impl: dict[str, Any]) -> None:
    decoder = impl["SseDecoder"]()
    assert decoder.push_text("event: msg\r") == []
    assert decoder.push_text("\ndata: hello\r\n\r") == []
    events = decoder.push_text("\n")
    assert events == [
        {"event": "msg", "data": "hello", "raw": ["event: msg", "data: hello"]}
    ]
    assert decoder.push_text("data: second\n\n") == [
        {"event": None, "data": "second", "raw": ["data: second"]}
    ]
    assert decoder.push_text("data: tail") == []
    assert decoder.finish() == [
        {"event": None, "data": "tail", "raw": ["data: tail"]}
    ]


def test_sse_decoder_multiline_data_and_comments(impl: dict[str, Any]) -> None:
    decoder = impl["SseDecoder"]()
    events = decoder.push_text(": ping\ndata: one\ndata: two\n\n")
    assert events == [
        {"event": None, "data": "one\ntwo", "raw": [": ping", "data: one", "data: two"]}
    ]
    assert decoder.finish() == []


# -- PA-4: abort -------------------------------------------------------------------


def test_abort_flag(impl: dict[str, Any]) -> None:
    flag = impl["AbortFlag"]()
    assert flag.is_aborted() is False
    flag.check()
    flag.abort()
    flag.abort()  # idempotent
    assert flag.is_aborted() is True
    with pytest.raises(ValueError) as caught:
        flag.check()
    assert str(caught.value) == "Request was aborted"


def test_settle_post_turn(impl: dict[str, Any]) -> None:
    settle = impl["settle_post_turn"]
    assert settle(None, False) == "completed"
    assert settle(None, True) == "completed"
    assert settle("Request was aborted", True) == "aborted"
    assert settle("Request was aborted", False) == "error"
    assert settle("boom", True) == "error"


def test_aborted_assistant_message(impl: dict[str, Any]) -> None:
    message = impl["aborted_assistant_message"](None, "api-x", "prov-y", "model-z")
    assert message == {
        "role": "assistant",
        "content": [{"type": "text", "text": ""}],
        "api": "api-x",
        "provider": "prov-y",
        "model": "model-z",
        "responseModel": None,
        "responseId": None,
        "diagnostics": None,
        "usage": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 0},
        "stopReason": "aborted",
        "stopReasonRaw": None,
        "errorMessage": "Request was aborted",
    }
    partial = {
        "content": [{"type": "text", "text": "half"}],
        "api": "kept",
        "usage": {"input": 3, "output": 1, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 4},
    }
    kept = impl["aborted_assistant_message"](partial, "api-x", "prov-y", "model-z")
    assert kept["content"] == partial["content"]
    assert kept["api"] == "kept"
    assert kept["usage"] == partial["usage"]


# -- PA-2 / PA-3: response assembly + tool pairing ---------------------------------


def _feed_text_and_tool(assembler: Any) -> None:
    assembler.push({"type": "start"})
    assembler.push({"type": "text_start"})
    assembler.push({"type": "text_delta", "delta": "Hel"})
    assembler.push({"type": "text_delta", "delta": "lo"})
    assembler.push({"type": "text_end"})
    assembler.push({"type": "toolcall_start", "id": "call-1", "name": "read"})
    assembler.push({"type": "toolcall_delta", "delta": '{"path": '})
    assembler.push({"type": "toolcall_delta", "delta": '"/f"}'})
    assembler.push({"type": "toolcall_end"})


def test_response_assembler_partial_and_finish(impl: dict[str, Any]) -> None:
    assembler = impl["ResponseAssembler"]()
    _feed_text_and_tool(assembler)
    partial = assembler.partial()
    assert "stopReason" not in partial
    assert partial["content"] == [
        {"type": "text", "text": "Hello"},
        {
            "type": "toolCall",
            "id": "call-1",
            "name": "read",
            "arguments": {"path": "/f"},
        },
    ]
    assert assembler.is_finished() is False
    assembler.push(
        {
            "type": "done",
            "stop_reason": "toolUse",
            "usage": {"input": 5, "output": 7, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 12},
        }
    )
    finished = assembler.finish()
    assert finished["stopReason"] == "toolUse"
    assert finished["usage"]["totalTokens"] == 12
    assert assembler.tool_calls() == [partial["content"][1]]
    assert assembler.is_finished() is True


def test_response_assembler_raw_string_arguments_and_defaults(
    impl: dict[str, Any],
) -> None:
    assembler = impl["ResponseAssembler"]()
    assembler.push({"type": "toolcall_start", "id": "c1", "name": "run"})
    assembler.push({"type": "toolcall_delta", "delta": "not json"})
    assembler.push({"type": "toolcall_end"})
    # unparseable argument text stays the raw string; finish() defaults
    # the stop reason to "stop" when no done/error event arrived
    assert assembler.finish() == {
        "role": "assistant",
        "content": [
            {"type": "toolCall", "id": "c1", "name": "run", "arguments": "not json"}
        ],
        "stopReason": "stop",
    }
    errored = impl["ResponseAssembler"]()
    errored.push({"type": "error", "error_message": "provider died"})
    message = errored.finish()
    assert message["stopReason"] == "error"
    assert message["errorMessage"] == "provider died"


def test_validate_tool_pairing(impl: dict[str, Any]) -> None:
    validate = impl["validate_tool_pairing"]
    calls = [{"id": "1"}, {"id": "2"}]
    assert validate(calls, [{"toolCallId": "1"}, {"toolCallId": "2"}]) == []
    assert validate(calls, [{"toolCallId": "1"}]) == ["missing tool result for call: 2"]
    assert validate(calls, [{"toolCallId": "9"}]) == [
        "orphan tool result for call: 9",
        "missing tool result for call: 1",
        "missing tool result for call: 2",
    ]
    assert validate([{"id": "1"}, {"id": "1"}], [{"toolCallId": "1"}]) == [
        "duplicate tool call id: 1"
    ]
    assert validate(
        [{"id": "1"}], [{"toolCallId": "1"}, {"toolCallId": "1"}]
    ) == ["duplicate tool result for call: 1"]


def test_make_tool_result_message(impl: dict[str, Any]) -> None:
    assert impl["make_tool_result_message"]("c1", "read", "body", True, 12.5) == {
        "role": "toolResult",
        "toolCallId": "c1",
        "toolName": "read",
        "content": [{"type": "text", "text": "body"}],
        "isError": True,
        "timestamp": 12.5,
    }
    defaulted = impl["make_tool_result_message"]("c2", "grep", "x")
    assert defaulted["isError"] is False
    assert defaulted["timestamp"] == 0.0


# -- PA-9: session engine ------------------------------------------------------------


def test_session_inbox_flow(impl: dict[str, Any]) -> None:
    inbox = impl["SessionInbox"]()
    first = inbox.push("steer", "hello", 100)
    assert first == {
        "id": "inbox-1",
        "kind": "steer",
        "text": "hello",
        "arrived_at_ms": 100,
        "read": False,
    }
    inbox.push("note", "world", 200)
    assert len(inbox) == 2
    assert inbox.waiting_ids() == ["inbox-1", "inbox-2"]
    assert inbox.is_waiting("inbox-1") is True
    read = inbox.read("steer")
    assert [item["id"] for item in read] == ["inbox-1"]
    assert read[0]["read"] is True
    assert inbox.waiting_ids() == ["inbox-2"]
    assert inbox.remove_kind("note") == 1
    # the read item stays in the log; only the waiting set empties
    assert len(inbox) == 1
    assert inbox.waiting() == []


def test_session_inbox_caps(impl: dict[str, Any]) -> None:
    inbox = impl["SessionInbox"]()
    for n in range(512):
        inbox.push("k", f"m{n}")
    with pytest.raises(RuntimeError) as caught:
        inbox.push("k", "one too many")
    assert str(caught.value) == "inbox full: item limit 512 reached"
    fresh = impl["SessionInbox"]()
    with pytest.raises(RuntimeError) as caught_bytes:
        fresh.push("k", "x" * (4 * 1024 * 1024 + 1))
    assert str(caught_bytes.value) == "inbox full: byte limit 4194304 reached"


def test_turn_boundary_log(impl: dict[str, Any]) -> None:
    log = impl["TurnBoundaryLog"]()
    assert log.current_turn() is None
    assert log.end_turn(1.0, 3) is False
    assert log.begin_turn(10.0) == 1
    assert log.current_turn() == 1
    assert log.end_turn(12.5, 4) is True
    assert log.current_turn() is None
    assert log.begin_turn(20.0) == 2
    assert log.boundaries() == [
        {"turn": 1, "started_at": 10.0, "ended_at": 12.5, "message_count": 4},
        {"turn": 2, "started_at": 20.0, "ended_at": None, "message_count": 0},
    ]


def test_auto_retry_events_and_budget(impl: dict[str, Any]) -> None:
    retry = impl["AutoRetry"](2)
    first = retry.record_failure("boom", 2000)
    assert first == {
        "type": "auto_retry_start",
        "attempt": 1,
        "max_attempts": 2,
        "delay_ms": 2000,
        "error_message": "boom",
        "reason": {"kind": "quick"},
    }
    second = retry.record_failure("boom again", 4000, "backup-model")
    assert second["attempt"] == 2
    assert second["reason"] == {"kind": "backup", "backup_model": "backup-model"}
    assert retry.record_failure("third", 8000) is None
    assert retry.attempt() == 2
    end = retry.record_end(False, True, "boom again", "backup-model")
    assert end == {
        "type": "auto_retry_end",
        "aborted": False,
        "success": True,
        "attempt": 2,
        "final_error": None,
        "restored_model": "backup-model",
    }
    failed_end = retry.record_end(False, False, "still broken")
    assert failed_end["final_error"] == "still broken"
    retry.reset()
    assert retry.attempt() == 0


def test_decision_log(impl: dict[str, Any]) -> None:
    log = impl["DecisionLog"]()
    assert log.record("gate", {"allow": True}) == 1
    assert log.record("route", {"model": "ember"}) == 2
    assert log.record("gate", {"allow": False}) == 3
    assert len(log) == 3
    assert _strip_at(log.query()) == [
        {"seq": 1, "kind": "gate", "detail": {"allow": True}},
        {"seq": 2, "kind": "route", "detail": {"model": "ember"}},
        {"seq": 3, "kind": "gate", "detail": {"allow": False}},
    ]
    assert _strip_at(log.query("gate")) == [
        {"seq": 1, "kind": "gate", "detail": {"allow": True}},
        {"seq": 3, "kind": "gate", "detail": {"allow": False}},
    ]


@pytest.mark.parametrize(
    "args,expected",
    [
        ((False, "turn_end", True, False, True, False), "not_owned"),
        ((True, "owed_retry", False, False, True, False), "nothing_owed"),
        ((True, "turn_end", True, True, True, False), "owed"),
        ((True, "turn_end", True, False, True, True), "minted"),
        ((True, "turn_end", True, False, False, True), "not_minted"),
        ((True, "owed_retry", True, False, True, False), "minted"),
    ],
)
def test_goal_continuation_decision(
    impl: dict[str, Any], args: tuple, expected: str
) -> None:
    result = impl["goal_continuation_decision"](*args)
    assert result["decision"] == expected
    # the failed pair is dropped exactly when a mint decision follows a
    # failed last turn
    assert result["drop_failed_pair"] == (expected in ("minted", "not_minted") and args[5])


def test_fork_notice(impl: dict[str, Any]) -> None:
    notice = impl["fork_notice_message"]("logs\\active.jsonl", "logs\\origin.jsonl")
    assert notice["customType"] == "session_forked"
    assert notice["display"] is False
    assert notice["details"] == {
        "activeConversationLog": "logs/active.jsonl",
        "originConversationLog": "logs/origin.jsonl",
    }
    assert "logs/active.jsonl" in notice["content"]
    assert "logs/origin.jsonl" in notice["content"]
    assert impl["branch_has_notice"]([notice], "logs\\active.jsonl") is True
    assert impl["branch_has_notice"]([notice], "logs/other.jsonl") is False
    assert impl["branch_has_notice"]([{"customType": "other"}], "logs/active.jsonl") is False


def test_semantic_edge_log(impl: dict[str, Any]) -> None:
    log = impl["SemanticEdgeLog"]("sess-1")
    log.record_session_registered("parent-1", "req-0")
    log.record_request_started("req-1")
    log.record_request_finished("req-1")
    log.prepare_turn_retry()
    log.record_request_started("req-2")  # suppressed: a retry re-uses the edge
    log.record_child_returned("child-1")
    log.record_child_cancelled("child-2", "timeout")
    log.record_request_failed("req-2")
    assert log.events() == [
        {
            "type": "session_registered",
            "session_id": "sess-1",
            "parent_session_id": "parent-1",
            "spawned_by_request_id": "req-0",
        },
        {"type": "request_started", "request_id": "req-1", "session_id": "sess-1"},
        {"type": "request_finished", "request_id": "req-1"},
        {
            "type": "child_returned",
            "session_id": "sess-1",
            "child_session_id": "child-1",
            "request_id": "req-2",
        },
        {
            "type": "child_cancelled",
            "session_id": "sess-1",
            "child_session_id": "child-2",
            "request_id": "req-2",
            "reason": "timeout",
        },
        {"type": "request_failed", "request_id": "req-2"},
    ]
    assert log.last_committed_request_id() == "req-2"
    bare = impl["SemanticEdgeLog"]("sess-2")
    bare.record_session_registered()
    assert bare.events() == [{"type": "session_registered", "session_id": "sess-2"}]


def test_compaction_trace_log(impl: dict[str, Any]) -> None:
    log = impl["CompactionTraceLog"]()
    log.trace("begun", {"tokens": 10})
    log.trace("finished", {"tokens": 4})
    assert len(log) == 2
    assert _strip_at(log.entries()) == [
        {"phase": "begun", "detail": {"tokens": 10}},
        {"phase": "finished", "detail": {"tokens": 4}},
    ]


# -- E-3: tool registry ----------------------------------------------------------------


_TOOLS = [
    {
        "name": "grep",
        "description": "search text",
        "claude_name": "Grep",
        "aliases": {"query": ["pattern"]},
    },
    {"name": "read", "description": "read a file", "claude_name": "Read"},
    {"name": "run", "description": "run a command"},
]


def test_tool_registry_presented_names(impl: dict[str, Any]) -> None:
    registry = impl["ToolRegistry"](_TOOLS)
    assert len(registry) == 3
    assert registry.names() == ["grep", "read", "run"]
    assert registry.get("grep") == {
        "name": "grep",
        "description": "search text",
        "claude_name": "Grep",
    }
    assert registry.get("missing") is None
    assert registry.find_presented("Grep", "claude-sonnet-5")["name"] == "grep"
    assert registry.find_presented("Grep", "gpt-x") is None
    assert registry.find_presented("grep", "gpt-x")["name"] == "grep"
    # re-registering a name replaces it in place
    registry.register({"name": "run", "description": "run v2"})
    assert registry.names() == ["grep", "read", "run"]
    assert registry.get("run")["description"] == "run v2"


def test_tool_registry_resolve_refs(impl: dict[str, Any]) -> None:
    registry = impl["ToolRegistry"](_TOOLS)
    assert (
        registry.resolve_tool_refs("use {{grep}} then {{read}}", "claude-opus")
        == "use Grep then Read"
    )
    assert registry.resolve_tool_refs("use {{grep}}", "gpt-x") == "use grep"
    # unknown names lose their braces; unterminated placeholders stay verbatim
    assert registry.resolve_tool_refs("{{nope}} and {{open", "claude") == "nope and {{open"


def test_tool_registry_normalize_arguments(impl: dict[str, Any]) -> None:
    registry = impl["ToolRegistry"](_TOOLS)
    assert registry.normalize_arguments("grep", {"pattern": "x"}) == {"query": "x"}
    # the canonical key wins when both are present
    assert registry.normalize_arguments("grep", {"query": "y", "pattern": "x"}) == {
        "query": "y",
        "pattern": "x",
    }
    assert registry.normalize_arguments("unknown", {"pattern": "x"}) == {"pattern": "x"}


def test_truncate_and_cap(impl: dict[str, Any]) -> None:
    long_text = "a" * 6000 + "b" * 6000
    truncated = impl["truncate_error"](long_text)
    assert truncated.startswith("a" * 100)
    assert truncated.endswith("b" * 100)
    assert "... [2000 characters truncated] ..." in truncated
    assert impl["truncate_error"]("short") == "short"
    tool_text = impl["truncate_tool_text"]("x" * 100, 40)
    assert "... [60 bytes truncated] ..." in tool_text
    assert impl["truncate_tool_text"]("short", 40) == "short"
    content = [
        {"type": "text", "text": "hello "},
        {"type": "image", "data": "…"},
        {"type": "text", "text": "world"},
    ]
    assert impl["cap_tool_result_content"](content, 100) == content
    assert impl["cap_tool_result_content"](content, 0) == [content[1]]
    capped = impl["cap_tool_result_content"](content, 8)
    assert capped[1] == content[1]
    assert capped[0]["type"] == "text"
    assert len(capped) == 2
