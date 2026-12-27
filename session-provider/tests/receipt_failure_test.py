#!/usr/bin/env python3
"""FR-05 fault injection: a Databend write failure inside write_receipt
must stop being a silent success shape.

Proves, with a raising fake ledger and a capturing fake flow:
  1. the returned receipt is marked ledger_persisted=False with the error,
  2. the RECEIPT_WRITE_FAILURES counter increments,
  3. a kb.receipt_error.receipt event is published on the flow plane,
  4. the jsonl copy carries the failure marker,
and the healthy path still reports ledger_persisted=True with the
counter unmoved. Exit 0 = all pass.
"""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = tempfile.TemporaryDirectory(prefix="sp-fr05-")
RUN = Path(TMP.name) / "run"
RUN.mkdir(parents=True)
os.environ["KBRIDGE_RUN_DIR"] = str(RUN)
sys.path[:0] = [str(ROOT / "src")]

from muse_session_provider import receipts  # noqa: E402


class RaisingPlane:
    def query(self, *args, **kwargs):
        raise RuntimeError("induced databend failure")


class RecordingPlane:
    def __init__(self):
        self.calls = []

    def query(self, *args, **kwargs):
        self.calls.append(args)
        return []


class CapturingFlow:
    def __init__(self):
        self.published = []

    def js_publish(self, subject, payload):
        self.published.append((subject, payload))
        return {"ok": True}


class ReceiptFailureTest(unittest.TestCase):
    def setUp(self):
        receipts.RECEIPT_WRITE_FAILURES.update(
            {"databend": 0, "jsonl": 0, "total": 0})
        self.flow = CapturingFlow()
        receipts.NATS = self.flow
        jsonl = RUN / "receipts.jsonl"
        if jsonl.exists():
            jsonl.unlink()

    def test_induced_failure_is_a_first_class_outcome(self):
        receipts.PLANE = RaisingPlane()
        receipt = receipts.write_receipt(
            "corr-1", "muse", "some_tool", "ok", 12)
        self.assertIs(receipt["ledger_persisted"], False)
        self.assertIn("induced databend failure", receipt["ledger_error"])
        self.assertEqual(receipts.RECEIPT_WRITE_FAILURES["databend"], 1)
        self.assertEqual(receipts.RECEIPT_WRITE_FAILURES["total"], 1)
        self.assertEqual(len(self.flow.published), 1)
        subject, payload = self.flow.published[0]
        self.assertEqual(subject, "kb.receipt_error.receipt")
        self.assertEqual(payload["context"]["receipt_id"], receipt["receipt_id"])
        lines = (RUN / "receipts.jsonl").read_text().strip().splitlines()
        self.assertEqual(len(lines), 1)
        self.assertIs(json.loads(lines[0])["ledger_persisted"], False)

    def test_healthy_write_reports_persisted_and_counter_unmoved(self):
        receipts.PLANE = RecordingPlane()
        receipt = receipts.write_receipt(
            "corr-2", "muse", "some_tool", "ok", 3)
        self.assertIs(receipt["ledger_persisted"], True)
        self.assertEqual(receipts.RECEIPT_WRITE_FAILURES["total"], 0)
        self.assertEqual(self.flow.published, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
