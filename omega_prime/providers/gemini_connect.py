"""Gemini-connect: ported shape, deliberately DARK (constraint C6).

The matrix (Wave 6 row C8) ports Hermes Agent's Gemini-connect / ACP-client
auth surface (``agent/acp_client.py``, ``agent/copilot_acp_client.py``,
MIT, (c) 2025 Nous Research) with a hard constraint: **the ported code must
register its own Google Cloud OAuth client; Nous Research's client ID is
never reused.** That registration does not exist, so this provider is a
dark placeholder: it is not in the default registry, and every request it
is asked to build fails closed with the reason. When OP registers its own
OAuth client, the real adapter replaces this module and the registry gains
the entry -- until then, nothing here can silently route traffic through
someone else's OAuth client.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from omega_prime.providers.base import Provider, ProviderError

DARK_REASON = (
    "gemini-connect is dark: Omega Prime has not registered its own "
    "Google Cloud OAuth client (matrix constraint C6), and Nous "
    "Research's client ID is never reused"
)


@dataclass
class GeminiConnectProvider(Provider):
    """A provider that refuses every request until C6 is satisfied."""

    name: str = "gemini-connect"
    base_url: str = ""
    env_vars: tuple = ()
    api_mode: str = "gemini_connect"
    requires_key: bool = False
    dark: bool = True

    def build_request(
        self, model: str, messages: list, tools: Any, api_key: str
    ) -> tuple[str, dict, dict]:
        raise ProviderError(DARK_REASON)

    def parse_response(self, payload: dict) -> dict:
        raise ProviderError(DARK_REASON)

    def parse_usage(self, payload: dict) -> dict[str, int] | None:
        raise ProviderError(DARK_REASON)


__all__ = ["DARK_REASON", "GeminiConnectProvider"]
