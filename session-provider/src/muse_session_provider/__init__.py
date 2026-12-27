"""muse-session-provider — the Muse session-provider adapter,
extracted from the kanbanos-bridge monolith (bridge.py) in Wave 2 of
the Session Provider into the Omega-Prime repo programme, behind the
12 interfaces named by the Wave 1 seam census.

The host (the thin bridge.py launcher) owns the transport and the
plane clients; it binds them here through bind_host() before serving.
Provider-in-Reverse: this package is the provider; Muse sessions are
the resource it dispatches.
"""

from . import (auth, config, events, flow, health, hitl, ledger,  # noqa: F401
               provider, receipts, runtime, seat_contract, store, xml_hooks)
from .config import BRIDGE_VERSION as __version__  # noqa: F401
from .config import PROVIDER_ID  # noqa: F401
from .provider import ProviderService  # noqa: F401

# hitl's sweeps call the lifecycle transition; provider imports hitl,
# so the name is injected here once both modules exist (no cycle).
hitl.transition = provider.transition


def bind_host(plane=None, nats=None, link=None, flow_tracker=None,
              replay_events=None, check_write_ceiling=None):
    """Bind the host's legs into the provider modules (census R-3).

    plane/nats are wrapped in the Ledger/Flow adapters here unless the
    caller already adapted them; link/flow_tracker are the injected
    status providers (I-8/I-9). Must run before any provider call.
    Module attributes are set directly — the extracted functions read
    their module globals at call time.
    """
    ledger_adapter = plane
    if plane is not None and not isinstance(plane, ledger.PlaneLedgerAdapter):
        ledger_adapter = ledger.PlaneLedgerAdapter(plane)
    flow_adapter = nats
    if nats is not None and not isinstance(nats, flow.NatsFlowAdapter):
        flow_adapter = flow.NatsFlowAdapter(nats)
    for mod in (provider, events, store, receipts, hitl, health):
        if ledger_adapter is not None:
            mod.PLANE = ledger_adapter
    for mod in (provider, events, health, receipts):
        if flow_adapter is not None:
            mod.NATS = flow_adapter
    if link is not None:
        provider.LINK = link
    if flow_tracker is not None:
        provider.FLOW = flow_tracker
    if replay_events is not None:
        provider.replay_events = replay_events
    if check_write_ceiling is not None:
        provider.check_write_ceiling = check_write_ceiling
    return ledger_adapter, flow_adapter
