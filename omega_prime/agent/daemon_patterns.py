"""Daemon surface patterns (Wave 6: row PA-12).

**Pattern only — a coordination surface, not a port** (the matrix is
explicit): task 76's interface service owns this surface in Python.
What this module records is the shape discipline of `pa-daemon`'s
surface, as the reference the interface service's evolution is
checked against:

- **Session tree** — sessions form a tree (a fork's parent is a
  fact, recorded at fork time); navigation is by path, and a path
  that does not resolve is an error, never a guess.
- **Bindings catalogue** — what a session is bound to (models,
  tools, peers) is a catalogue the daemon *publishes*; consumers
  read the catalogue, they do not introspect the session.
- **Peer tickets** — a peer's right to act in a session is a ticket:
  scoped, expiring, and revocable. No ticket, no action — ambient
  peer authority is the failure mode this pattern exists to remove.
- **Agent inbox + RPC** — peers exchange envelopes (`rpc_envelope`)
  through inboxes, never by direct calls into each other's state.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass
class SessionNode:
    session_id: str
    parent_id: str | None = None
    children: list[str] = field(default_factory=list)


class SessionTree:
    """Fork-parentage as a tree (PA-12)."""

    def __init__(self) -> None:
        self._nodes: dict[str, SessionNode] = {}

    def add(self, session_id: str, parent_id: str | None = None) -> SessionNode:
        if session_id in self._nodes:
            raise ValueError(f"duplicate session {session_id}")
        if parent_id is not None and parent_id not in self._nodes:
            raise KeyError(f"unknown parent session {parent_id}")
        node = SessionNode(session_id=session_id, parent_id=parent_id)
        self._nodes[session_id] = node
        if parent_id is not None:
            self._nodes[parent_id].children.append(session_id)
        return node

    def path_to(self, session_id: str) -> list[str]:
        """Root → session, by recorded parentage."""
        if session_id not in self._nodes:
            raise KeyError(f"unknown session {session_id}")
        path: list[str] = []
        current: str | None = session_id
        while current is not None:
            path.append(current)
            current = self._nodes[current].parent_id
        return list(reversed(path))


@dataclass(frozen=True)
class PeerTicket:
    """A peer's scoped, expiring right to act (PA-12)."""

    peer: str
    session_id: str
    scopes: frozenset[str]
    expires_at: float

    def allows(self, scope: str, *, now: float) -> bool:
        return now < self.expires_at and scope in self.scopes


def rpc_envelope(kind: str, payload: dict[str, Any], *, ticket: PeerTicket) -> dict:
    """One peer RPC as an envelope: the ticket travels with the call,
    so authority is checked at the boundary, not assumed."""
    return {
        "kind": kind,
        "payload": payload,
        "peer": ticket.peer,
        "session_id": ticket.session_id,
        "scopes": sorted(ticket.scopes),
    }


__all__ = ["PeerTicket", "SessionNode", "SessionTree", "rpc_envelope"]
