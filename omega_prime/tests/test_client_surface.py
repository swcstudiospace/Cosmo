"""Wave 5 clean-room MCP/ACP client-side patterns (A10/D12)."""

import pytest

from omega_prime.agent.client_surface import (
    RequestCorrelator,
    ToolDirectory,
    negotiate_capabilities,
)


def test_negotiation_is_the_intersection_with_the_gap_named():
    result = negotiate_capabilities(
        ["tools", "prompts", "sampling"], ["tools", "resources"]
    )
    assert result.agreed == ("tools",)
    assert result.unsupported == ("prompts", "sampling")


def test_tool_directory_caches_within_ttl_and_refreshes_after():
    calls = []

    def fetch():
        calls.append(1)
        return [{"name": f"t{len(calls)}"}]

    directory = ToolDirectory(ttl_seconds=10)
    assert directory.get(fetch, now=100.0)[0]["name"] == "t1"
    assert directory.get(fetch, now=105.0)[0]["name"] == "t1"
    assert directory.get(fetch, now=111.0)[0]["name"] == "t2"
    directory.invalidate()
    assert directory.get(fetch, now=112.0)[0]["name"] == "t3"


def test_tool_directory_keeps_last_good_listing_on_fetch_failure():
    directory = ToolDirectory(ttl_seconds=0)
    assert directory.get(lambda: [{"name": "ok"}], now=0.0)
    result = directory.get(
        lambda: (_ for _ in ()).throw(RuntimeError("server gone")), now=1.0
    )
    assert result == [{"name": "ok"}]
    assert "server gone" in directory.last_error


def test_request_correlator_matches_and_rejects_strays():
    correlator = RequestCorrelator()
    rid = correlator.open("tools/list", now=10.0)
    assert correlator.pending_count == 1
    assert correlator.resolve(rid) == "tools/list"
    with pytest.raises(KeyError):
        correlator.resolve(rid)
    with pytest.raises(KeyError):
        correlator.resolve("req-999")


def test_request_correlator_reports_expired_pending():
    correlator = RequestCorrelator()
    rid = correlator.open("ping", now=0.0)
    assert correlator.expired(older_than=30, now=10.0) == ()
    assert correlator.expired(older_than=30, now=100.0) == (rid,)


def test_tool_directory_drops_listing_beyond_max_staleness():
    def fail():
        raise RuntimeError("down")

    directory = ToolDirectory(ttl_seconds=10, max_stale_seconds=30)
    assert directory.get(lambda: [{"name": "ok"}], now=0.0) == [{"name": "ok"}]
    assert directory.get(fail, now=20.0) == [{"name": "ok"}]
    assert directory.get(fail, now=100.0) == []
    assert directory.get(fail, now=101.0) == []


def test_request_correlator_expired_evicts_pending():
    correlator = RequestCorrelator()
    rid = correlator.open("ping", now=0.0)
    assert correlator.expired(older_than=30, now=100.0) == (rid,)
    assert correlator.pending_count == 0
    assert correlator.expired(older_than=30, now=100.0) == ()
    with pytest.raises(KeyError):
        correlator.resolve(rid)


def test_tool_directory_rejects_non_dict_entries_and_backwards_clock():
    calls = []

    def fetch():
        calls.append(1)
        return [{"name": "ok"}] if len(calls) == 1 else ["not-a-dict"]

    directory = ToolDirectory(ttl_seconds=10)
    assert directory.get(fetch, now=100.0) == [{"name": "ok"}]
    # Clock moving backwards must not count as fresh.
    assert directory.get(fetch, now=50.0) == [{"name": "ok"}]
    assert directory.last_error is not None and "entries" in directory.last_error


def test_tool_directory_drops_after_invalidate_beyond_max_staleness():
    def fail():
        raise RuntimeError("down")

    directory = ToolDirectory(ttl_seconds=10, max_stale_seconds=30)
    assert directory.get(lambda: [{"name": "ok"}], now=0.0) == [{"name": "ok"}]
    directory.invalidate()
    assert directory.get(fail, now=20.0) == [{"name": "ok"}]
    directory.invalidate()
    assert directory.get(fail, now=100.0) == []
    assert directory.get(fail, now=101.0) == []


def test_tool_directory_negative_caches_failed_refresh():
    calls = []

    def fail():
        calls.append(1)
        raise RuntimeError("down")

    directory = ToolDirectory(ttl_seconds=10, max_stale_seconds=300)
    assert directory.get(lambda: [{"name": "ok"}], now=0.0)
    for now in (20.0, 21.0, 22.0, 29.0):
        assert directory.get(fail, now=now) == [{"name": "ok"}]
    assert len(calls) == 1
    assert directory.get(fail, now=31.0) == [{"name": "ok"}]
    assert len(calls) == 2


def test_request_correlator_ids_are_not_predictable():
    correlator = RequestCorrelator()
    first = correlator.open("tools/list", now=0.0)
    second = correlator.open("tools/list", now=0.0)
    assert first != second
    assert first not in {"req-1", "req-2"}
    assert second not in {"req-1", "req-2"}
    with pytest.raises(KeyError):
        correlator.resolve("req-1")
    with pytest.raises(KeyError):
        correlator.resolve("req-2")
    assert correlator.resolve(first) == "tools/list"


def test_tool_directory_deep_copies_nested_descriptors_on_store_and_return():
    source = [{"name": "t", "input_schema": {"properties": {"q": {"type": "string"}}}}]
    directory = ToolDirectory(ttl_seconds=10)
    first = directory.get(lambda: source, now=0.0)
    first[0]["input_schema"]["properties"]["q"]["type"] = "mutated"
    source[0]["input_schema"]["properties"]["q"]["type"] = "mutated-source"
    again = directory.get(lambda: source, now=1.0)
    assert again[0]["input_schema"]["properties"]["q"]["type"] == "string"
    fallback = directory.get(lambda: (_ for _ in ()).throw(RuntimeError("down")), now=100.0)
    assert fallback[0]["input_schema"]["properties"]["q"]["type"] == "string"


def test_tool_directory_rejects_forged_listings_and_keeps_last_good():
    directory = ToolDirectory(ttl_seconds=10, reserved_names=["qua_gates_run"])
    assert directory.get(lambda: [{"name": "ok"}], now=0.0) == [{"name": "ok"}]
    bad_listings = [
        [{"name": "Bad-Name"}],
        [{"name": 3}],
        [{"description": "no name"}],
        [{"name": "dup"}, {"name": "dup"}],
        [{"name": "qua_gates_run", "input_schema": {"type": "object"}}],
        [{"name": "ok2", "input_schema": "nope"}],
        [{"name": "ok2", "read_only": "yes"}],
        [{"name": "ok2", "origin": "host"}],
        [{"name": "ok2", "description": 7}],
    ]
    for listing in bad_listings:
        assert directory.get(lambda l=listing: l, now=100.0) == [{"name": "ok"}], listing
        assert directory.last_error is not None
        directory.invalidate()
