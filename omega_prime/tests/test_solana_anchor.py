"""Tests for the Solana devnet anchor payload + tool (Wave 3 Unit A).

Golden vectors are pinned below. No real Substrate anchor record was
available through the connector read surfaces at build time (see the
Wave 3 receipt): verification is exercised against these golden
vectors, labelled as such, plus tamper cases.
"""

from __future__ import annotations

import pytest

from omega_prime.agent.anchor_payload import (
    AnchorPayloadError,
    anchor_hash,
    build_anchor_record,
    build_payload,
    canonical_bytes,
    canonical_json,
    content_hash_for,
)
from omega_prime.tools.solana_anchor import (
    RESOURCE,
    construct_anchor,
    register_solana_anchor_tools,
    submit_anchor,
    verify_anchor,
)

GOLDEN_CONTENT_HASH = "5116760bec1d32d0ed7f5e831e53ebccf23119a3d97e7c648fb40b9853915418"
GOLDEN_CANONICAL = (
    '{"content_hash":"5116760bec1d32d0ed7f5e831e53ebccf23119a3d97e7c648fb40b9853915418",'
    '"correlation_id":"corr-golden-1","payload_version":1,'
    '"programme_id":"omega-prime-substrate-leverage","task_id":"SPE-52573",'
    '"timestamp":"2026-12-20T00:00:00Z"}'
)
GOLDEN_ANCHOR_HASH = "9aee7c66def722b0a6e6bd8b232dbf741a244477aaee8d6f2ed60e9f5ec0f713"
FAKE_SIGNER_REF = "owner-keypair-ref:W64"


def golden_payload() -> dict:
    return build_payload(
        content_hash=GOLDEN_CONTENT_HASH,
        timestamp="2026-12-20T00:00:00Z",
        correlation_id="corr-golden-1",
        task_id="SPE-52573",
        programme_id="omega-prime-substrate-leverage",
    )


def golden_record() -> dict:
    return {"payload": golden_payload(), "anchor_hash": GOLDEN_ANCHOR_HASH}


def test_golden_vector_content_hash():
    assert content_hash_for(b"omega-prime-anchor-golden") == GOLDEN_CONTENT_HASH


def test_golden_vector_canonical_and_anchor_hash():
    payload = golden_payload()
    assert canonical_json(payload) == GOLDEN_CANONICAL
    assert anchor_hash(payload) == GOLDEN_ANCHOR_HASH
    record = build_anchor_record(
        content_hash=GOLDEN_CONTENT_HASH,
        timestamp="2026-12-20T00:00:00Z",
        correlation_id="corr-golden-1",
        task_id="SPE-52573",
        programme_id="omega-prime-substrate-leverage",
    )
    assert record["anchor_hash"] == GOLDEN_ANCHOR_HASH


def test_canonicalisation_determinism_key_order():
    a = golden_payload()
    b = dict(reversed(list(a.items())))
    assert canonical_bytes(a) == canonical_bytes(b)
    assert anchor_hash(a) == anchor_hash(b)


def test_allowlist_unknown_field_rejected():
    payload = golden_payload()
    payload["signature"] = "nope"
    with pytest.raises(AnchorPayloadError, match="unknown field"):
        canonical_json(payload)


def test_allowlist_missing_field_rejected():
    payload = golden_payload()
    del payload["task_id"]
    with pytest.raises(AnchorPayloadError, match="missing field"):
        canonical_json(payload)


def test_bad_content_hash_rejected():
    with pytest.raises(AnchorPayloadError):
        build_payload(
            content_hash="not-a-hash",
            timestamp="2026-12-20T00:00:00Z",
            correlation_id="c",
            task_id="t",
            programme_id="p",
        )


def test_verify_accepts_golden_record():
    env = verify_anchor(golden_record())
    assert env["status"] == "reachable-and-answering"
    assert env["data"]["verified"] is True
    assert env["data"]["anchor_hash"] == GOLDEN_ANCHOR_HASH
    assert env["provenance"]["resource"] == RESOURCE == "substrate-solana-devnet"
    assert env["provenance"]["freshness"] == "live"


def test_verify_rejects_tampered_record():
    record = golden_record()
    record["payload"] = dict(record["payload"], programme_id="tampered")
    env = verify_anchor(record)
    assert env["status"] == "unknown"
    assert env["data"] is None
    assert "verification_failed" in env["error"]


def test_verify_mirror_freshness_passes_through_never_live():
    env = verify_anchor(
        golden_record(), freshness="stale", provenance_timestamp="2026-12-11T03:47:33Z"
    )
    assert env["provenance"]["freshness"] == "stale"
    assert env["provenance"]["timestamp"] == "2026-12-11T03:47:33Z"


def test_construct_envelope_shape():
    env = construct_anchor(
        content_hash=GOLDEN_CONTENT_HASH,
        timestamp="2026-12-20T00:00:00Z",
        correlation_id="corr-golden-1",
        task_id="SPE-52573",
        programme_id="omega-prime-substrate-leverage",
    )
    assert set(env) == {"status", "data", "error", "degraded", "provenance"}
    assert env["status"] == "reachable-and-answering"
    assert env["error"] is None
    assert env["degraded"] == {"active": False, "reason": None, "source_field": None}
    assert env["data"]["anchor_hash"] == GOLDEN_ANCHOR_HASH


class FakeTransport:
    def __init__(self):
        self.calls = 0

    def __call__(self, *args, **kwargs):  # pragma: no cover - must never run
        self.calls += 1
        raise AssertionError("transport must never be called")

    def send(self, *args, **kwargs):  # pragma: no cover - must never run
        self.calls += 1
        raise AssertionError("transport must never be called")


@pytest.mark.parametrize(
    "record,signer_ref",
    [
        (None, None),
        (golden_record(), FAKE_SIGNER_REF),
        ({"payload": {}, "anchor_hash": "x"}, FAKE_SIGNER_REF),
        ("anything", "owner-keypair-ref:W64"),
    ],
)
def test_submit_cannot_send(record, signer_ref):
    transport = FakeTransport()
    env = submit_anchor(record, signer_ref=signer_ref, transport=transport)
    assert transport.calls == 0
    assert env["status"] == "not_configured"
    assert env["data"] is None
    assert "W64" in env["error"]
    assert "solana-activation" in env["error"]
    assert env["provenance"]["resource"] == "substrate-solana-devnet"


def test_submit_envelope_shape():
    env = submit_anchor(golden_record(), signer_ref=FAKE_SIGNER_REF)
    assert set(env) == {"status", "data", "error", "degraded", "provenance"}
    assert set(env["provenance"]) == {
        "resource",
        "instance",
        "surface",
        "timestamp",
        "freshness",
        "state",
    }


def test_registration_names():
    class FakeRegistry:
        def __init__(self):
            self.registered = {}

        def register(self, name, description, parameters, handler):
            self.registered[name] = (description, parameters, handler)

    registry = FakeRegistry()
    names = register_solana_anchor_tools(registry)
    assert names == [
        "substrate_solana_anchor_construct",
        "substrate_solana_anchor_verify",
        "substrate_solana_anchor_submit",
    ]
    assert set(registry.registered) == set(names)
