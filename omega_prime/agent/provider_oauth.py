"""Provider OAuth + model catalogue patterns (Wave 6: PA-7, PA-8).

Both rows are **Pattern → Python** in the port matrix (architecture
P1: provider clients stay Python; the catalogue and credentials churn
too fast for the core). Wave 5 landed the adapter *dialect/auth*
patterns and the credential pool (`provider_adapters.py`); this
module carries the two prime-agent families that sit above them:

- **PA-7 (`pa-ai` OAuth family + registry)** — the flow discipline
  shared by the anthropic / openai_codex / xai / github_copilot
  providers: authorization-code with PKCE wherever a browser can be
  involved (a public client never holds a secret), the device flow
  where it cannot, and a token record that names its own refresh
  path. PKCE itself is small enough to carry for real (stdlib
  hashlib), and it is carried for real below.
- **PA-8 (`pa-models`)** — the catalogue shape: one descriptor per
  model carrying the facts routing decisions are allowed to use
  (context window, tool support, cost class), validated as a set —
  duplicate ids and non-positive windows are catalogue bugs, caught
  at load, not at call time.
"""

from __future__ import annotations

import base64
import hashlib
import secrets
from dataclasses import dataclass, field
from typing import Any


def pkce_pair() -> tuple[str, str]:
    """A fresh PKCE (verifier, challenge) pair, S256 (PA-7)."""
    verifier = secrets.token_urlsafe(48)
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


@dataclass(frozen=True)
class OAuthFlow:
    """One provider's OAuth posture (PA-7). `pkce` is mandatory for
    authorization-code flows; a flow that cannot do PKCE must say why
    via the device flow instead."""

    provider: str
    flow: str  # "authorization_code" | "device" | "client_credentials"
    pkce: bool = True
    scopes: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        if self.flow == "authorization_code" and not self.pkce:
            raise ValueError(
                f"{self.provider}: authorization_code flow requires PKCE"
            )


@dataclass(frozen=True)
class TokenRecord:
    """A stored credential's shape (PA-7): the refresh path is part
    of the record, so an expired token is a procedure, not a mystery."""

    provider: str
    access_token_ref: str  # a reference (vault key), never the token
    refresh_token_ref: str | None = None
    expires_at: float | None = None

    def refresh_due(self, now: float, *, skew_s: float = 60.0) -> bool:
        return (
            self.expires_at is not None
            and self.refresh_token_ref is not None
            and now >= self.expires_at - skew_s
        )


# -- PA-8: the model catalogue ------------------------------------------------


@dataclass(frozen=True)
class ModelDescriptor:
    id: str
    provider: str
    context_window: int
    supports_tools: bool = True
    cost_class: str = "standard"  # "budget" | "standard" | "frontier"
    extra: dict[str, Any] = field(default_factory=dict)


class ModelCatalogue:
    """A validated set of model descriptors (PA-8)."""

    def __init__(self, descriptors: list[ModelDescriptor]) -> None:
        seen: set[str] = set()
        for descriptor in descriptors:
            if descriptor.id in seen:
                raise ValueError(f"duplicate model id: {descriptor.id}")
            if descriptor.context_window <= 0:
                raise ValueError(
                    f"{descriptor.id}: context_window must be positive"
                )
            seen.add(descriptor.id)
        self._by_id = {d.id: d for d in descriptors}

    def get(self, model_id: str) -> ModelDescriptor | None:
        return self._by_id.get(model_id)

    def for_provider(self, provider: str) -> list[ModelDescriptor]:
        return [d for d in self._by_id.values() if d.provider == provider]

    def tool_capable(self) -> list[ModelDescriptor]:
        return [d for d in self._by_id.values() if d.supports_tools]

    def __len__(self) -> int:
        return len(self._by_id)


__all__ = [
    "ModelCatalogue",
    "ModelDescriptor",
    "OAuthFlow",
    "TokenRecord",
    "pkce_pair",
]
