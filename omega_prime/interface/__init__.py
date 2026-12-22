"""Omega Prime Interface service (contract v1, docs/interface-contract-v1.md)."""

from .errors import RefusalError
from .executor import McpStdioExecutor
from .loop_runner import (HitlClarifyInteraction, HitlExpiredError,
                          LoopRunner, build_loop_registry,
                          compose_seat_message)
from .roster import RepoSkills
from .service import CONTRACT_VERSION, InterfaceService

__all__ = ["CONTRACT_VERSION", "InterfaceService", "McpStdioExecutor",
           "RefusalError", "RepoSkills", "LoopRunner",
           "HitlClarifyInteraction", "HitlExpiredError",
           "build_loop_registry", "compose_seat_message"]
