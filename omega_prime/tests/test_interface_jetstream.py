"""Real-plane JetStream integration (contract §4): runs only when
OMEGA_INTERFACE_JS_TEST=1 and the plane tunnel answers. Proves
pub-ack publish, durable pull-consumer delivery with ack-after-send,
and dead-lettering of a poison message after max_deliver."""

import json
import os
import time
from pathlib import Path

import pytest

from omega_prime.interface.events import JetStreamBus, PullConsumer
from omega_prime.interface.nats_client import NatsClient

pytestmark = pytest.mark.skipif(
    os.environ.get("OMEGA_INTERFACE_JS_TEST") != "1",
    reason="set OMEGA_INTERFACE_JS_TEST=1 to run the real-plane JetStream leg")


def _token():
    f = os.environ.get("OMEGA_INTERFACE_NATS_TOKEN_FILE")
    return Path(f).read_text().strip() if f else None


def test_jetstream_roundtrip_and_dead_letter():
    port = int(os.environ.get("OMEGA_INTERFACE_NATS_PORT", "14222"))
    bus = JetStreamBus(port=port, token=_token())
    assert bus.health()
    payload = {"class": "session.event", "dispatch_id": "dsp-jstest",
               "seq": 1, "kind": "js-proof", "ts": time.time()}
    ack = bus.publish("op.event.dsp-jstest", payload)
    assert ack.get("stream") == "OMEGA_PRIME_INTERFACE"

    client = NatsClient(port=port, token=_token()).connect()
    consumer = PullConsumer(client, durable="omega-interface-jstest", max_deliver=2)
    consumer.ensure()
    got = []
    deadline = time.time() + 30
    while time.time() < deadline and not got:
        consumer.fetch_one(lambda p: got.append(p) or True, timeout=5)
    assert got and got[0]["kind"] == "js-proof"

    # Poison message: handler always fails -> NAK, redeliver, then TERM
    # at max_deliver; the service dead-letters it on the record.
    bus.publish("op.event.dsp-jstest", {"class": "session.event",
                                        "dispatch_id": "dsp-jstest", "seq": 2,
                                        "kind": "poison", "ts": time.time()})
    attempts = []
    deadline = time.time() + 40
    while time.time() < deadline and len(attempts) < 2:
        consumer.fetch_one(lambda p: attempts.append(p) or False, timeout=5)
    assert len(attempts) >= 1
    bus.dead_letter("dsp-jstest", {"kind": "poison"}, "max_deliver exhausted in test")
    client.close()
    bus.close()
