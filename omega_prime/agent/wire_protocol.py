"""Wire protocol patterns (Wave 5 row O-9, oh-my-pi port — patterns only).

oh-my-pi's wire protocol contributes three patterns worth keeping:

* **framing** — a message is a 4-byte big-endian length prefix plus
  that many bytes of UTF-8 JSON; a decoder is incremental and holds a
  partial frame across chunks;
* **a versioned envelope** — every frame carries ``version`` and
  ``kind`` beside its ``payload``, so a peer can refuse a version it
  does not speak instead of misreading it;
* **refusal as data** — an unsupported version or an oversized frame
  is a named error value on the decoder, not a hang or a crash.

**Transport is explicitly not ported.** Task 76's JetStream taxonomy
(``op.>`` subjects, the interface service) owns the seam between
Omega Prime surfaces; this module is the framing/envelope pattern
library a future local transport can adopt, and nothing in the
estate's live paths routes through it.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from typing import Any

WIRE_VERSION = 1
MAX_FRAME_BYTES = 16 * 1024 * 1024

_HEADER_BYTES = 4


def encode_frame(envelope: dict[str, Any]) -> bytes:
    body = json.dumps(envelope, separators=(",", ":"), sort_keys=True).encode("utf-8")
    if len(body) > MAX_FRAME_BYTES:
        raise ValueError(f"frame too large: {len(body)} bytes (max {MAX_FRAME_BYTES})")
    return len(body).to_bytes(_HEADER_BYTES, "big") + body


def make_envelope(kind: str, payload: Any, *, version: int = WIRE_VERSION) -> dict[str, Any]:
    return {"version": version, "kind": kind, "payload": payload}


@dataclass
class FrameDecoder:
    """Incremental frame decoder. ``feed`` returns every complete
    envelope in the chunk; a trailing partial frame is held for the
    next chunk. A frame declaring more than ``MAX_FRAME_BYTES``, a
    body that is not a JSON object, or an envelope whose version this
    decoder does not speak raises ``ValueError`` and poisons the
    decoder (``error`` set) — the stream is not resynchronized,
    because a length-prefixed stream that loses framing has no safe
    resync point."""

    supported_versions: frozenset[int] = frozenset({WIRE_VERSION})
    _buffer: bytearray = field(default_factory=bytearray)
    error: str | None = None

    def feed(self, chunk: bytes) -> list[dict[str, Any]]:
        if self.error is not None:
            raise ValueError(self.error)
        self._buffer.extend(chunk)
        envelopes: list[dict[str, Any]] = []
        try:
            while len(self._buffer) >= _HEADER_BYTES:
                size = int.from_bytes(self._buffer[:_HEADER_BYTES], "big")
                if size > MAX_FRAME_BYTES:
                    raise ValueError(
                        f"frame too large: {size} bytes (max {MAX_FRAME_BYTES})"
                    )
                if len(self._buffer) < _HEADER_BYTES + size:
                    break
                body = bytes(self._buffer[_HEADER_BYTES : _HEADER_BYTES + size])
                del self._buffer[: _HEADER_BYTES + size]
                envelope = json.loads(body.decode("utf-8"))
                if not isinstance(envelope, dict):
                    raise ValueError("frame body is not a JSON object")
                version = envelope.get("version")
                if version not in self.supported_versions:
                    raise ValueError(f"unsupported wire version: {version!r}")
                envelopes.append(envelope)
        except ValueError as exc:
            self.error = str(exc)
            raise
        return envelopes

    @property
    def pending_bytes(self) -> int:
        return len(self._buffer)
