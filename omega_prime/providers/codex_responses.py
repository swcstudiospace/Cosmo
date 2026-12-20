"""Codex Responses wire: the ChatGPT-backend variant of the Responses API.

MIT port from Hermes Agent (``agent/codex_responses_adapter.py`` and
``agent/codex_headers.py``), (c) 2025 Nous Research, ported under the MIT
licence. The generic Responses wire (input items, tools, response parsing)
already lives in :mod:`omega_prime.providers.openai` and is reused as-is;
what this adapter adds is the Codex-backend delta Hermes carries:

- the official endpoint ``https://chatgpt.com/backend-api/codex`` (matched
  exactly -- host and path, never by substring);
- the system prompt travels as the top-level ``instructions`` field rather
  than an input item, and requests are ``store: False`` (stateless: the
  loop owns history);
- identity headers: the harness names itself (``originator`` /
  ``User-Agent``) -- OP uses its own identity, never Hermes';
- workspace headers derived from the OAuth JWT (``ChatGPT-Account-ID``,
  ``x-openai-internal-codex-residency``); a malformed token drops the
  headers rather than raising, so the failure surfaces as the backend's
  401 instead of a crash at request build.
"""

from __future__ import annotations

import base64
import json
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse

from omega_prime.providers.openai import (
    OpenAIProvider,
    to_responses_input,
    to_responses_tools,
)

CODEX_BASE_URL = "https://chatgpt.com/backend-api/codex"


def is_official_codex_base_url(base_url: str) -> bool:
    """Identify OpenAI's Codex endpoint without matching custom proxies."""
    try:
        parsed = urlparse(base_url)
        path = parsed.path.rstrip("/")
        return (
            parsed.scheme == "https"
            and parsed.hostname == "chatgpt.com"
            and parsed.port in (None, 443)
            and not parsed.username
            and not parsed.password
            and path == "/backend-api/codex"
        )
    except (TypeError, ValueError):
        return False


def codex_account_headers(access_token: str) -> dict[str, str]:
    """Workspace headers the Codex backend derives from the OAuth JWT."""
    headers: dict[str, str] = {}
    if not isinstance(access_token, str) or not access_token.strip():
        return headers
    try:
        parts = access_token.split(".")
        if len(parts) < 2:
            return headers
        payload_b64 = parts[1] + "=" * (-len(parts[1]) % 4)
        payload = json.loads(base64.urlsafe_b64decode(payload_b64))
        if not isinstance(payload, dict):
            return headers
        auth = payload.get("https://api.openai.com/auth", {})
    except (ValueError, TypeError):
        return headers
    if not isinstance(auth, dict):
        return headers

    def _safe_header(value: object) -> str | None:
        # JWT claims are unverified: only emit header-safe values (no
        # controls/CRLF/quotes/separators) so a crafted token cannot
        # inject headers through account/residency fields.
        if not isinstance(value, str) or not (1 <= len(value) <= 200):
            return None
        if all(c.isalnum() or c in "-_." for c in value):
            return value
        return None

    account_id = _safe_header(auth.get("chatgpt_account_id"))
    if account_id:
        headers["ChatGPT-Account-ID"] = account_id
    residency = _safe_header(
        auth.get("chatgpt_data_residency") or auth.get("chatgpt_compute_residency")
    )
    if residency:
        headers["x-openai-internal-codex-residency"] = residency
    return headers


def codex_identity_headers(base_url: str, access_token: str) -> dict[str, str]:
    """Identity + account headers for one Codex-backend request."""
    if is_official_codex_base_url(base_url):
        headers = {
            "User-Agent": "OmegaPrime (codex-responses port)",
            "originator": "omega-prime",
        }
    else:
        headers = {
            "User-Agent": "codex_cli_rs/0.0.0 (Omega Prime)",
            "originator": "codex_cli_rs",
        }
    headers.update(codex_account_headers(access_token))
    return headers


@dataclass
class CodexResponsesProvider(OpenAIProvider):
    """POST ``{base_url}/responses`` against the Codex backend."""

    name: str = "openai-codex"
    base_url: str = CODEX_BASE_URL
    env_vars: tuple = ("CODEX_ACCESS_TOKEN", "OPENAI_API_KEY")
    api_mode: str = "responses"

    def _responses_request(
        self, model: str, messages: list, tools: Any, api_key: str
    ) -> tuple[str, dict, dict]:
        if not is_official_codex_base_url(self.base_url):
            raise PermissionError(
                "refusing to send Codex credentials to a non-official Codex base_url"
            )
        url = self.base_url.rstrip("/") + "/responses"
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        headers.update(codex_identity_headers(self.base_url, api_key))
        instructions: list[str] = []
        rest: list = []
        for message in messages:
            if isinstance(message, dict) and message.get("role") == "system":
                content = message.get("content")
                if isinstance(content, str) and content.strip():
                    instructions.append(content)
                elif isinstance(content, list):
                    texts = []
                    for part in content:
                        if isinstance(part, str) and part.strip():
                            texts.append(part)
                        elif isinstance(part, dict):
                            text = part.get("text") or part.get("content")
                            if isinstance(text, str) and text.strip():
                                texts.append(text)
                    if texts:
                        instructions.append("".join(texts))
                elif isinstance(content, dict):
                    text = content.get("text") or content.get("content")
                    if isinstance(text, str) and text.strip():
                        instructions.append(text)
                    elif content:
                        instructions.append(str(content))
                    else:
                        rest.append(message)
                elif content is not None:
                    if str(content).strip():
                        instructions.append(str(content))
                    else:
                        rest.append(message)
                else:
                    rest.append(message)
                continue
            rest.append(message)
        body: dict[str, Any] = {
            "model": model,
            "input": to_responses_input(rest),
            "store": False,
        }
        if instructions:
            body["instructions"] = "\n\n".join(instructions)
        wire_tools = to_responses_tools(tools)
        if wire_tools is not None:
            body["tools"] = wire_tools
        return url, headers, body


__all__ = [
    "CODEX_BASE_URL",
    "CodexResponsesProvider",
    "codex_account_headers",
    "codex_identity_headers",
    "is_official_codex_base_url",
]
