"""Vertex AI wire: Gemini contents against the AI Platform endpoint.

MIT port from Hermes Agent (``agent/vertex_adapter.py`` -- the Vertex base
URL shape ``projects/{project}/locations/{region}/publishers/google``),
(c) 2025 Nous Research, ported under the MIT licence. Adaptations for
Omega Prime: Hermes resolves Google credentials itself (service-account
files, token refresh, caching); OP never handles credentials -- the caller
supplies an OAuth access token as ``api_key`` (resolved by the broker like
every other key) and this adapter only shapes the request. The message and
tool conversion is Gemini's, reused from
:mod:`omega_prime.providers.gemini`.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any
from urllib.parse import quote

from omega_prime.providers.base import ProviderError
from omega_prime.providers.gemini import (
    GeminiProvider,
    to_gemini_contents,
    to_gemini_tools,
)


@dataclass
class VertexProvider(GeminiProvider):
    """POST ``{location}-aiplatform.googleapis.com/.../models/{model}:generateContent``."""

    name: str = "vertex"
    base_url: str = "https://aiplatform.googleapis.com/v1"
    env_vars: tuple = ("GOOGLE_CLOUD_PROJECT", "GOOGLE_APPLICATION_CREDENTIALS")
    api_mode: str = "generate_content"
    project: str = ""
    location: str = "us-central1"

    def _url(self, model: str, verb: str) -> str:
        if not self.project:
            raise ProviderError(
                f"{self.name} needs a Google Cloud project: set the "
                "provider's project field (credential resolution stays "
                "with the broker; this adapter never reads key files)"
            )
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", self.location or ""):
            raise ProviderError(
                f"{self.name} has an invalid location {self.location!r}"
            )
        return (
            f"https://{self.location}-aiplatform.googleapis.com/v1"
            f"/projects/{quote(self.project, safe='')}"
            f"/locations/{quote(self.location, safe='')}"
            f"/publishers/google/models/{quote(model, safe='')}:{verb}"
        )

    def _body(self, messages: list, tools: Any) -> dict:
        system, contents = to_gemini_contents(messages)
        body: dict[str, Any] = {"contents": contents}
        if system:
            body["systemInstruction"] = {"parts": [{"text": system}]}
        declarations = to_gemini_tools(tools)
        if declarations is not None:
            body["tools"] = [{"functionDeclarations": declarations}]
        return body

    def build_request(
        self, model: str, messages: list, tools: Any, api_key: str
    ) -> tuple[str, dict, dict]:
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        return self._url(model, "generateContent"), headers, self._body(messages, tools)

    def stream_request(
        self, model: str, messages: list, tools: Any, api_key: str
    ) -> tuple[str, dict, dict]:
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        url = self._url(model, "streamGenerateContent") + "?alt=sse"
        return url, headers, self._body(messages, tools)


__all__ = ["VertexProvider"]
