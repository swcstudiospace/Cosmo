#!/usr/bin/env python3
"""Kernel-ledger client for the harness continuum seam.

Provenance: built by the Graph Phase Continuum programme's Wave 5
(commit ``4461d43e``, branch ``w5/continuum-conversion``) against this
seam's contract, in that programme's worktree; brought into the
harness branch by the harness programme's Wave 5, which also wired
``select_binding`` to construct it on configuration. The GPSL
continuum bridge it drives (``omega_prime/gpsl/continuum_bridge.mjs``
+ ``continuum_schema.sql``) came with it from the same commit.

Implements EXACTLY the client protocol that
``omega_prime/harness/seam.py``'s ``KernelLedgerBinding`` requires.
The binding calls six methods:

    tables_available() -> bool
    insert_graph(row: dict) -> Any
    insert_transition(row: dict) -> Any
    upsert_snapshot(snapshot: dict) -> Any
    get_receipt(receipt_id: str) -> dict | None
    publish(subject: str, payload: dict) -> Any

All six are thin wrappers over the ``seam-*`` modes of
omega_prime/gpsl/continuum_bridge.mjs (SQL/publish wrappers over the
local plane: Databend ledger + JetStream flow).

Contract translations implemented here (normative for this client):

(a) SEQ: the seam's ``TransitionRecord.seq`` is 0-based (the record's
    position in the machine history BEFORE the append — seam.py sets
    ``seq=len(history)`` at send time and the binding's comment reads
    "seq=history len-1" after it). The ledger's ``seq`` is 1-based
    (SPEC §6: seq = history length AFTER the transition). So
    insert_transition stores ``ledger_seq = seam_seq + 1``.
(b) insert_graph: the seam row is {graph_id, node_id, kind, state,
    kernel_version, machine_version, seam_version} — a per-NODE
    registration. The ledger registry holds ONE continuum_graphs row
    per graph_id: insert if absent; title/owner are empty (the seam
    row carries none).
(c) upsert_snapshot: the client tracks the transitions it has
    inserted per node and passes them with the snapshot; the bridge
    derives the KERNEL persisted snapshot by replaying them through
    the XState phase machine and stores that (state column from the
    replayed actor) — the artefact every other continuum writer
    stores and the shape restore/reconcile read. (Harness W5 fix: as
    first shipped, the seam's own cache dict was stored, which has no
    context.history; the kit's K2/K8/K9 failed on it.)
(d) get_receipt: returns the continuum_receipts row as a dict, or
    None when no such receipt exists (the binding's LAND evidence
    resolver relies on None == does-not-resolve).
(e) publish: goes to the CONTINUUM_MACHINES subject
    ``continuum.machine.<node_id>`` EXACTLY as given by the binding —
    this client neither rewrites nor prefixes the subject.

Standard library only.
"""

from __future__ import annotations

import contextlib
import json
import os
import subprocess
import tempfile
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

BRIDGE = (Path(__file__).resolve().parents[1]
          / "gpsl" / "continuum_bridge.mjs")

#: The six method names seam.py's KernelLedgerBinding requires.
PROTOCOL_METHODS = ("tables_available", "insert_graph",
                    "insert_transition", "upsert_snapshot",
                    "get_receipt", "publish")


def _iso(at: Any) -> str:
    try:
        return datetime.fromtimestamp(float(at), tz=UTC).isoformat()
    except (TypeError, ValueError):
        return str(at)


def _note_for(event: str, payload: dict) -> str:
    """The ledger's plain note for a transition (mirrors the bridge's
    seam-insert-transition mapping): question for GATE, reason for the
    hold family, the evidence ref for LAND, else the payload note."""
    if event == "GATE":
        return str(payload.get("question") or "")
    if event in ("HOLD", "BLOCK", "GATE_REJECT"):
        return str(payload.get("reason") or "")
    if event == "LAND":
        return str(payload.get("evidence_ref") or "")
    return str(payload.get("note") or "")


class KernelClientError(RuntimeError):
    """The bridge seam mode failed (plane unreachable, bad output...)."""


class KernelClient:
    """The kernel-ledger client for KernelLedgerBinding (see docstring)."""

    def __init__(self, bridge: Path | None = None):
        self.bridge = Path(bridge) if bridge else BRIDGE
        # Per-node transition log (event/at/note), for the bridge's
        # kernel-snapshot derivation in upsert_snapshot.
        self._transitions: dict[str, list[dict]] = {}

    # -- plumbing (stubbed in unit tests via _call) ---------------------
    def _call(self, mode: str, obj: Any = None,
              extra: list[str] | None = None) -> dict:
        args = ["node", str(self.bridge), mode]
        tmp = None
        try:
            if obj is not None:
                fd, tmp = tempfile.mkstemp(
                    suffix=".json", prefix="omega-seam-")
                with os.fdopen(fd, "w", encoding="utf-8") as handle:
                    json.dump(obj, handle)
                args.append(tmp)
            args.extend(extra or [])
            proc = subprocess.run(args, capture_output=True, text=True,
                                  timeout=120)
        finally:
            if tmp:
                with contextlib.suppress(OSError):
                    os.unlink(tmp)
        out = proc.stdout.strip()
        try:
            payload = json.loads(out) if out else {}
        except ValueError:
            payload = {"raw": out}
        if proc.returncode != 0:
            raise KernelClientError(
                f"bridge {mode} failed ({proc.returncode}): "
                f"{proc.stderr.strip() or payload}")
        return payload

    # -- the six protocol methods ----------------------------------------
    def tables_available(self) -> bool:
        """True when all four continuum_* tables exist in the ledger."""
        try:
            return bool(self._call("seam-tables").get("all"))
        except Exception:
            return False

    def insert_graph(self, row: dict) -> Any:
        """Translation (b): one continuum_graphs row per graph_id."""
        return self._call("seam-insert-graph", row)

    def insert_transition(self, row: dict) -> Any:
        """Translation (a): ledger seq = seam 0-based seq + 1."""
        translated = {**row, "seq": int(row["seq"]) + 1}
        result = self._call("seam-insert-transition", translated)
        payload = dict(row.get("payload") or {})
        self._transitions.setdefault(row["node_id"], []).append(
            {"event": row["event"], "at": _iso(row.get("at")),
             "note": _note_for(row["event"], payload)})
        return result

    def upsert_snapshot(self, snapshot: dict) -> Any:
        """Translation (c): the tracked transitions ride along; the
        bridge derives and stores the kernel persisted snapshot."""
        body = dict(snapshot)
        body["transitions"] = list(
            self._transitions.get(snapshot["node_id"], []))
        return self._call("seam-upsert-snapshot", body)

    def get_receipt(self, receipt_id: str) -> dict | None:
        """Translation (d): the receipt row as a dict, or None."""
        payload = self._call("seam-get-receipt", None, extra=[receipt_id])
        if not payload.get("exists"):
            return None
        return {k: v for k, v in payload.items() if k != "exists"}

    def publish(self, subject: str, payload: dict) -> Any:
        """Translation (e): publish to the subject exactly as given."""
        fd, tmp = tempfile.mkstemp(suffix=".json", prefix="omega-seam-pub-")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(payload, handle)
            proc = subprocess.run(
                ["node", str(self.bridge), "seam-publish", subject, tmp],
                capture_output=True, text=True, timeout=120)
        finally:
            with contextlib.suppress(OSError):
                os.unlink(tmp)
        if proc.returncode != 0:
            raise KernelClientError(
                f"bridge seam-publish failed ({proc.returncode}): "
                f"{proc.stderr.strip() or proc.stdout.strip()}")
        return json.loads(proc.stdout.strip() or "{}")
