"""Omega Prime Interface service (contract v1, docs/interface-contract-v1.md)."""

from .errors import RefusalError
from .service import CONTRACT_VERSION, InterfaceService

__all__ = ["CONTRACT_VERSION", "InterfaceService", "RefusalError"]
