"""Omega Prime harness component — the runtime continuum surface.

The harness is the operator-facing component through which Omega
Prime's runtime continuum is observed and steered (design §1):
``HarnessService`` facade over ``InterfaceService``, continuum
operations in ``ops.py``, receipts in ``receipts.py``, and the one
seam module (``seam.py``) that knows which continuum binding is live.
"""

from . import receipts, seam, turnloop, workpool
from .console_client import ConsoleClient
from .kernel_client import PROTOCOL_METHODS as KERNEL_CLIENT_PROTOCOL
from .kernel_client import KernelClient, KernelClientError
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
from .workpool import (
                       HelperSwarmClient,
                       PoolError,
                       PoolLandError,
                       PoolManifest,
                       PoolSyncError,
                       SwarmCallError,
                       UnitSpec,
                       Workpool,
                       correlation_for,
)

__all__ = [
                       "EVENTS",
                       "KERNEL_CLIENT_PROTOCOL",
                       "SEAM_VERSION",
                       "STATES",
                       "ConsoleClient",
                       "ContinuumBinding",
                       "ContinuumMachine",
                       "ContinuumOps",
                       "HarnessService",
                       "HelperSwarmClient",
                       "KernelClient",
                       "KernelClientError",
                       "KernelLedgerBinding",
                       "LocalBinding",
                       "NotBoundError",
                       "PoolError",
                       "PoolLandError",
                       "PoolManifest",
                       "PoolSyncError",
                       "SeamRefusal",
                       "SwarmCallError",
                       "UnitSpec",
                       "Workpool",
                       "correlation_for",
                       "evidence_ref",
                       "receipts",
                       "resolve_evidence_ref",
                       "seam",
                       "select_binding",
                       "turnloop",
                       "workpool",
                       "write_evidence_receipt",
                       "write_invocation_receipt",
]
