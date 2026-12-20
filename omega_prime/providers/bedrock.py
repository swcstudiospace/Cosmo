"""Bedrock Converse wire: toolSpec tools, text/toolUse/toolResult blocks.

MIT port from Hermes Agent (``agent/bedrock_adapter.py`` -- the Converse
message/tool conversion functions), (c) 2025 Nous Research, ported under the
MIT licence. Adaptations for Omega Prime: Hermes drives boto3; OP adapters
are wire shapes over an injected transport, so this module builds the
Converse request JSON and parses the Converse response JSON, and nothing
else. AWS SigV4 signing and credential resolution belong to the transport /
broker layer, never to this adapter -- which is why ``requires_key`` is
False: there is no bearer key for ``ProviderModel`` to demand.

Ported conversion rules worth naming: Converse rejects empty or
whitespace-only text blocks, so blank text becomes the ``(empty)``
placeholder; system content becomes ``system`` blocks with blanks dropped
(not placeholder-filled); consecutive same-role messages are merged, as
Converse requires role alternation.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from typing import Any
from urllib.parse import quote, urlsplit

from omega_prime.providers.base import Provider, ProviderError

_EMPTY_TEXT_PLACEHOLDER = "(empty)"


def _safe_text(text: Any) -> str:
    """``text`` if it has non-whitespace content, else the placeholder."""
    text = "" if text is None else str(text)
    return text if text.strip() else _EMPTY_TEXT_PLACEHOLDER


def _parse_tool_args(args: Any) -> Any:
    """JSON-decode a tool-call argument string; {} on failure."""
    try:
        return json.loads(args) if isinstance(args, str) else args
    except (json.JSONDecodeError, TypeError):
        return {}


def convert_tools_to_converse(tools: Any) -> list[dict] | None:
    """OpenAI ``{"function": {...}}`` tool defs -> Converse ``toolSpec``."""
    if not tools:
        return None
    converted = []
    for tool in tools:
        fn = tool.get("function", {}) if isinstance(tool, dict) else {}
        converted.append(
            {
                "toolSpec": {
                    "name": fn.get("name", ""),
                    "description": fn.get("description", ""),
                    "inputSchema": {
                        "json": fn.get(
                            "parameters", {"type": "object", "properties": {}}
                        )
                    },
                }
            }
        )
    return converted or None


def _content_blocks(content: Any) -> list[dict]:
    """OpenAI message content -> Converse blocks for one message."""
    if not isinstance(content, list):
        return [{"text": _safe_text(content)}]
    blocks: list[dict] = []
    for part in content:
        if isinstance(part, str):
            blocks.append({"text": _safe_text(part)})
        elif isinstance(part, dict) and part.get("type") == "text":
            blocks.append({"text": _safe_text(part.get("text", ""))})
    return blocks or [{"text": _EMPTY_TEXT_PLACEHOLDER}]


def _system_blocks(content: Any) -> list[dict]:
    """System content -> text blocks; blank parts dropped, not filled."""
    parts = (
        [content]
        if isinstance(content, str)
        else content
        if isinstance(content, list)
        else []
    )
    texts = [part.get("text", "") if isinstance(part, dict) else part for part in parts]
    return [{"text": text} for text in texts if isinstance(text, str) and text.strip()]


def to_converse_messages(messages: list) -> tuple[list[dict], list[dict]]:
    """Split OP messages into ``(system blocks, Converse messages)``."""
    system: list[dict] = []
    wire: list[dict] = []

    def append(role: str, blocks: list[dict]) -> None:
        if wire and wire[-1]["role"] == role:
            wire[-1]["content"].extend(blocks)
        else:
            wire.append({"role": role, "content": list(blocks)})

    for message in messages:
        if not isinstance(message, dict):
            continue
        role = message.get("role")
        if role == "system":
            system.extend(_system_blocks(message.get("content")))
        elif role == "user":
            append("user", _content_blocks(message.get("content")))
        elif role == "assistant":
            blocks: list[dict[str, Any]] = []
            content = message.get("content")
            if isinstance(content, str) and content.strip():
                blocks.append({"text": content})
            elif isinstance(content, list):
                blocks.extend(_content_blocks(content))
            for call in message.get("tool_calls") or []:
                fn = call.get("function", {}) if isinstance(call, dict) else {}
                blocks.append(
                    {
                        "toolUse": {
                            "toolUseId": str(call.get("id", "")),
                            "name": str(fn.get("name", "")),
                            "input": _parse_tool_args(fn.get("arguments", {})),
                        }
                    }
                )
            append("assistant", blocks or [{"text": _EMPTY_TEXT_PLACEHOLDER}])
        elif role == "tool":
            result = {
                "toolResult": {
                    "toolUseId": str(message.get("tool_call_id", "")),
                    "content": [{"text": _safe_text(message.get("content"))}],
                }
            }
            append("user", [result])
    return system, wire


@dataclass
class BedrockProvider(Provider):
    """POST ``{endpoint}/model/{modelId}/converse`` (Converse API)."""

    name: str = "bedrock"
    base_url: str = "https://bedrock-runtime.us-east-1.amazonaws.com"
    env_vars: tuple = (
        "AWS_ACCESS_KEY_ID",
        "AWS_SECRET_ACCESS_KEY",
        "AWS_SESSION_TOKEN",
        "AWS_PROFILE",
    )
    api_mode: str = "converse"
    requires_key: bool = False
    region: str = "us-east-1"
    max_tokens: int = 8192

    _KNOWN_REGIONS = frozenset(
        {
            "us-east-1",
            "us-east-2",
            "us-west-1",
            "us-west-2",
            "ca-central-1",
            "eu-west-1",
            "eu-west-2",
            "eu-west-3",
            "eu-central-1",
            "eu-north-1",
            "eu-south-1",
            "eu-south-2",
            "ap-south-1",
            "ap-south-2",
            "ap-northeast-1",
            "ap-northeast-2",
            "ap-northeast-3",
            "ap-southeast-1",
            "ap-southeast-2",
            "ap-southeast-3",
            "ap-southeast-4",
            "ap-southeast-5",
            "ap-east-1",
            "sa-east-1",
            "me-central-1",
            "me-south-1",
            "af-south-1",
            "il-central-1",
            "mx-central-1",
            "ca-west-1",
            "us-gov-east-1",
            "us-gov-west-1",
        }
    )

    def _endpoint(self) -> str:
        default = "https://bedrock-runtime.us-east-1.amazonaws.com"
        if self.base_url and self.base_url.rstrip("/") != default:
            parsed = urlsplit(self.base_url)
            host = parsed.hostname or ""
            if (
                parsed.scheme != "https"
                or not host
                or parsed.username
                or parsed.password
                or parsed.port not in (None, 443)
                or parsed.query
                or parsed.fragment
                or not re.fullmatch(
                    r"bedrock-runtime\.[a-z0-9-]+\.amazonaws\.com", host
                )
            ):
                raise ProviderError(
                    f"{self.name} has an invalid base_url {self.base_url!r}"
                )
            return self.base_url.rstrip("/")
        if (self.region or "") not in self._KNOWN_REGIONS:
            raise ProviderError(f"{self.name} has an invalid region {self.region!r}")
        return f"https://bedrock-runtime.{self.region}.amazonaws.com"

    def build_request(
        self, model: str, messages: list, tools: Any, api_key: str
    ) -> tuple[str, dict, dict]:
        url = f"{self._endpoint()}/model/{quote(model, safe='')}/converse"
        headers = {"Content-Type": "application/json"}
        system, wire = to_converse_messages(messages)
        body: dict[str, Any] = {
            "messages": wire,
            "inferenceConfig": {"maxTokens": self.max_tokens},
        }
        if system:
            body["system"] = system
        wire_tools = convert_tools_to_converse(tools)
        if wire_tools is not None:
            body["toolConfig"] = {"tools": wire_tools}
        return url, headers, body

    def parse_response(self, payload: dict) -> dict:
        try:
            message = payload["output"]["message"]
            blocks = message["content"]
        except (KeyError, TypeError) as exc:
            raise ProviderError(
                f"{self.name} response has no output message: {exc}"
            ) from exc
        if not isinstance(blocks, list) or not blocks:
            raise ProviderError(f"{self.name} response has no content blocks")
        texts: list[str] = []
        calls: list[dict] = []
        for block in blocks:
            if not isinstance(block, dict):
                continue
            if "text" in block:
                texts.append(str(block["text"]))
            tool_use = block.get("toolUse")
            if isinstance(tool_use, dict) and tool_use.get("name"):
                calls.append(
                    {
                        "id": str(tool_use.get("toolUseId", "")),
                        "type": "function",
                        "function": {
                            "name": str(tool_use["name"]),
                            "arguments": json.dumps(tool_use.get("input", {})),
                        },
                    }
                )
        if not texts and not calls:
            raise ProviderError(f"{self.name} response has no usable content")
        row: dict[str, Any] = {"role": "assistant", "content": "\n".join(texts)}
        if calls:
            row["tool_calls"] = calls
        stop = payload.get("stopReason")
        if stop:
            row["finish_reason"] = str(stop)
        return row

    def parse_usage(self, payload: dict) -> dict[str, int] | None:
        return self._usage_from(
            payload,
            "usage",
            (
                ("inputTokens", "prompt_tokens"),
                ("outputTokens", "completion_tokens"),
                ("totalTokens", "total_tokens"),
            ),
        )

    def parse_stream(self, lines: Any) -> tuple[dict[str, Any], dict[str, int] | None]:
        raise ProviderError(
            f"{self.name} streaming uses the Converse event-stream binary "
            "protocol, which the line-based transport does not carry"
        )


__all__ = ["BedrockProvider", "convert_tools_to_converse", "to_converse_messages"]
