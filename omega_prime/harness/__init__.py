"""Omega Prime harness component — the runtime continuum surface.

The harness is the operator-facing component through which Omega
Prime's runtime continuum is observed and steered (design §1):
``HarnessService`` facade over ``InterfaceService``, continuum
operations in ``ops.py``, receipts in ``receipts.py``, and the one
seam module (``seam.py``) that knows which continuum binding is live.
"""

from . import receipts, seam, turnloop
from .ops import ContinuumOps
from .receipts import (
                       evidence_ref,
                       resolve_evidence_ref,
                       write_evidence_receipt,
                       write_invocation_receipt,
)
from .seam import (
                       EVENTS,
                       SEAM_VERSION,
                       STATES,
                       ContinuumBinding,
                       ContinuumMachine,
                       KernelLedgerBinding,
                       LocalBinding,
                       NotBoundError,
                       SeamRefusal,
                       select_binding,
)
from .service import HarnessService

__all__ = [
                       "EVENTS",
                       "SEAM_VERSION",
                       "STATES",
                       "ContinuumBinding",
                       "ContinuumMachine",
                       "ContinuumOps",
                       "HarnessService",
                       "KernelLedgerBinding",
                       "LocalBinding",
                       "NotBoundError",
                       "SeamRefusal",
                       "evidence_ref",
                       "receipts",
                       "resolve_evidence_ref",
                       "seam",
                       "select_binding",
                       "turnloop",
                       "write_evidence_receipt",
                       "write_invocation_receipt",
]
