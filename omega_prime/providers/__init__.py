"""Model providers behind an injected transport. No socket in tests."""

from __future__ import annotations

from omega_prime.providers.anthropic import AnthropicProvider
from omega_prime.providers.base import Provider, ProviderError, ProviderModel, Transport
from omega_prime.providers.claude_session import ClaudeSessionModel, HttpBridgeClient
from omega_prime.providers.fake import FakeTransport
from omega_prime.providers.gemini import GeminiProvider
from omega_prime.providers.grok import GrokProvider
from omega_prime.providers.http import HttpTransport
from omega_prime.providers.ollama import OllamaProvider
from omega_prime.providers.openai import OpenAIProvider
from omega_prime.providers.prime import PrimeProviderModel

__all__ = [
    "AnthropicProvider",
    "ClaudeSessionModel",
    "FakeTransport",
    "GeminiProvider",
    "GrokProvider",
    "HttpBridgeClient",
    "HttpTransport",
    "OllamaProvider",
    "OpenAIProvider",
    "PrimeProviderModel",
    "Provider",
    "ProviderError",
    "ProviderModel",
    "Transport",
]
