"""Refusal vocabulary for the Omega Prime Interface (contract v1 §10.3)."""

GATE_REFUSAL = "GATE_REFUSAL"
VERSION_MISMATCH = "VERSION_MISMATCH"
CAPABILITY_MISMATCH = "CAPABILITY_MISMATCH"
PAYLOAD_TOO_LARGE = "PAYLOAD_TOO_LARGE"
HITL_EXPIRED = "HITL_EXPIRED"
UPSTREAM_ERROR = "UPSTREAM_ERROR"


class RefusalError(Exception):
    """A named, recorded refusal. Never a silent fallback (contract §1.3)."""

    def __init__(self, code: str, reason: str):
        super().__init__(f"{code}: {reason}")
        self.code = code
        self.reason = reason
