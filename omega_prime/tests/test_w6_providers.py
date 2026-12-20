"""Wave 6 provider breadth: registry, Bedrock, Vertex, Codex, Gemini-connect.

Ports under test: Hermes provider_registry/provider_base (registry),
bedrock_adapter Converse conversion (bedrock), vertex_adapter URL shape
(vertex), codex_responses_adapter + codex_headers (codex), and the dark
Gemini-connect placeholder (matrix C8 / constraint C6).
"""

from __future__ import annotations

import base64
import json

import pytest

from omega_prime.providers.base import ProviderError, ProviderModel
from omega_prime.providers.bedrock import BedrockProvider
from omega_prime.providers.codex_responses import (
    CodexResponsesProvider,
    codex_account_headers,
    is_official_codex_base_url,
)
from omega_prime.providers.fake import FakeTransport
from omega_prime.providers.gemini import GeminiProvider
from omega_prime.providers.gemini_connect import DARK_REASON, GeminiConnectProvider
from omega_prime.providers.registry import (
    ProviderRegistry,
    build_default_registry,
    provider_available,
    setup_schema,
)
from omega_prime.providers.vertex import VertexProvider


def _jwt(payload: dict) -> str:
    def enc(obj: dict) -> str:
        raw = json.dumps(obj).encode()
        return base64.urlsafe_b64encode(raw).decode().rstrip("=")

    return f"{enc({'alg': 'none'})}.{enc(payload)}.sig"


# --- registry ---------------------------------------------------------------


def test_registry_register_get_and_case_insensitive_names():
    registry = ProviderRegistry()
    gemini = GeminiProvider()
    registry.register(gemini)
    assert registry.get_provider("gemini") == gemini
    assert registry.get_provider("gemini") is not gemini
    assert registry.get_provider("  GEMINI ") == gemini
    assert registry.get_provider("missing") is None
    assert registry.list_providers() == [gemini]


def test_registry_rejects_non_provider_and_empty_name():
    registry = ProviderRegistry()
    with pytest.raises(TypeError):
        registry.register(object())  # type: ignore[arg-type]
    bad = GeminiProvider()
    bad.name = "  "
    with pytest.raises(ValueError):
        registry.register(bad)


def test_registry_scoped_overlay_wins_and_generations_move():
    registry = ProviderRegistry()
    global_provider = GeminiProvider()
    scoped_provider = GeminiProvider()
    registry.register(global_provider)
    gen_before = registry.registry_generation()
    registry.register(scoped_provider, scope="profile-a")
    assert registry.get_provider("gemini", scope="profile-a") == scoped_provider
    assert registry.get_provider("gemini") == global_provider
    assert registry.get_provider("gemini", scope="profile-b") == global_provider
    gen_after = registry.registry_generation(scope="profile-a")
    assert gen_after[0] == gen_before[0]
    assert gen_after[1] == 1


def test_registry_snapshot_and_restore_unwinds_a_plugin_registration():
    registry = ProviderRegistry()
    original = GeminiProvider()
    registry.register(original)
    previous = registry.snapshot_registration("gemini")
    replacement = GeminiProvider()
    registry.register(replacement)
    assert registry.get_provider("gemini") == replacement
    assert registry.restore_registration("gemini", replacement, previous)
    assert registry.get_provider("gemini") == original
    # A stale restore (current no longer installed) is refused.
    assert not registry.restore_registration("gemini", replacement, None)


def test_registry_builtin_names_are_protected():
    registry = build_default_registry()
    impostor = GeminiProvider()
    impostor.name = "bedrock"
    registry.register(impostor)
    assert isinstance(registry.get_provider("bedrock"), BedrockProvider)


def test_default_registry_contents_and_dark_absence():
    registry = build_default_registry()
    names = {p.name for p in registry.list_providers()}
    assert {
        "anthropic",
        "bedrock",
        "gemini",
        "openai",
        "openai-codex",
        "vertex",
    } <= names
    assert "gemini-connect" not in names


def test_setup_schema_and_availability():
    schema = setup_schema(GeminiProvider())
    assert schema["name"] == "gemini"
    assert {entry["key"] for entry in schema["env_vars"]} == {
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
    }
    assert provider_available(GeminiProvider(), environ={}) is False
    assert provider_available(GeminiProvider(), environ={"GEMINI_API_KEY": "x"}) is True
    assert provider_available(BedrockProvider(), environ={}) is True


# --- bedrock ----------------------------------------------------------------


def test_bedrock_adapter_answers_the_contract():
    transport = FakeTransport(
        script=[
            {
                "output": {
                    "message": {
                        "role": "assistant",
                        "content": [
                            {"text": "reading"},
                            {
                                "toolUse": {
                                    "toolUseId": "tu-1",
                                    "name": "read_file",
                                    "input": {"path": "x"},
                                }
                            },
                        ],
                    }
                },
                "stopReason": "tool_use",
                "usage": {"inputTokens": 10, "outputTokens": 5, "totalTokens": 15},
            }
        ]
    )
    model = ProviderModel(BedrockProvider(), "anthropic.claude-sonnet-4", transport)
    row = model.complete(
        [
            {"role": "system", "content": "sys"},
            {"role": "user", "content": "read x"},
        ],
        tools=[
            {
                "type": "function",
                "function": {
                    "name": "read_file",
                    "description": "Read a file",
                    "parameters": {
                        "type": "object",
                        "properties": {"path": {"type": "string"}},
                    },
                },
            }
        ],
    )
    assert row["content"] == "reading"
    assert row["tool_calls"] == [
        {
            "id": "tu-1",
            "type": "function",
            "function": {"name": "read_file", "arguments": '{"path": "x"}'},
        }
    ]
    assert row["finish_reason"] == "tool_use"
    assert model.last_usage == {
        "prompt_tokens": 10,
        "completion_tokens": 5,
        "total_tokens": 15,
    }
    _method, url, _headers, body = transport.calls[0]
    assert url == (
        "https://bedrock-runtime.us-east-1.amazonaws.com"
        "/model/anthropic.claude-sonnet-4/converse"
    )
    assert body["system"] == [{"text": "sys"}]
    assert body["messages"] == [{"role": "user", "content": [{"text": "read x"}]}]
    assert body["toolConfig"]["tools"][0]["toolSpec"]["name"] == "read_file"


def test_bedrock_tool_round_trip_and_empty_text_placeholder():
    provider = BedrockProvider(region="eu-west-1")
    _url, _headers, body = provider.build_request(
        "some-model",
        [
            {
                "role": "assistant",
                "content": "",
                "tool_calls": [
                    {
                        "id": "tu-9",
                        "type": "function",
                        "function": {"name": "read_file", "arguments": '{"path": "y"}'},
                    }
                ],
            },
            {"role": "tool", "tool_call_id": "tu-9", "content": ""},
        ],
        None,
        "",
    )
    url, _h, _b = provider.build_request("m", [], None, "")
    assert url.startswith("https://bedrock-runtime.eu-west-1.amazonaws.com/model/")
    messages = body["messages"]
    assert messages[0]["role"] == "assistant"
    assert messages[0]["content"] == [
        {"toolUse": {"toolUseId": "tu-9", "name": "read_file", "input": {"path": "y"}}}
    ]
    assert messages[1] == {
        "role": "user",
        "content": [
            {"toolResult": {"toolUseId": "tu-9", "content": [{"text": "(empty)"}]}}
        ],
    }


# --- vertex -----------------------------------------------------------------


def test_vertex_adapter_answers_the_contract():
    transport = FakeTransport(
        script=[
            {
                "candidates": [
                    {"content": {"parts": [{"text": "hello"}]}},
                ],
                "usageMetadata": {
                    "promptTokenCount": 4,
                    "candidatesTokenCount": 1,
                    "totalTokenCount": 5,
                },
            }
        ]
    )
    model = ProviderModel(
        VertexProvider(project="proj-1", location="europe-west4"),
        "gemini-3",
        transport,
        api_key="oauth-token",
    )
    row = model.complete([{"role": "user", "content": "hi"}])
    assert row["content"] == "hello"
    _method, url, headers, body = transport.calls[0]
    assert url == (
        "https://europe-west4-aiplatform.googleapis.com/v1/projects/proj-1"
        "/locations/europe-west4/publishers/google/models/gemini-3:generateContent"
    )
    assert headers["Authorization"] == "Bearer oauth-token"
    assert body["contents"][0]["role"] == "user"


def test_vertex_without_project_fails_closed():
    provider = VertexProvider()
    with pytest.raises(ProviderError, match="project"):
        provider.build_request(
            "gemini-3", [{"role": "user", "content": "hi"}], None, "tok"
        )


# --- codex responses ----------------------------------------------------------


def test_codex_adapter_answers_the_contract():
    token = _jwt(
        {
            "https://api.openai.com/auth": {
                "chatgpt_account_id": "acct-1",
                "chatgpt_data_residency": "us",
            }
        }
    )
    transport = FakeTransport(
        script=[
            {
                "output": [
                    {
                        "type": "message",
                        "content": [{"type": "output_text", "text": "done"}],
                    }
                ],
                "usage": {"input_tokens": 3, "output_tokens": 2},
            }
        ]
    )
    model = ProviderModel(
        CodexResponsesProvider(), "gpt-5-codex", transport, api_key=token
    )
    row = model.complete(
        [
            {"role": "system", "content": "be terse"},
            {"role": "user", "content": "go"},
        ]
    )
    assert row["content"] == "done"
    _method, url, headers, body = transport.calls[0]
    assert url == "https://chatgpt.com/backend-api/codex/responses"
    assert headers["originator"] == "omega-prime"
    assert headers["ChatGPT-Account-ID"] == "acct-1"
    assert headers["x-openai-internal-codex-residency"] == "us"
    assert body["instructions"] == "be terse"
    assert body["store"] is False
    # OP's shared Responses converter passes a plain user message through
    # in shorthand form; the system row is gone (it became instructions).
    assert body["input"] == [{"role": "user", "content": "go"}]


def test_codex_official_url_matching_is_exact():
    assert is_official_codex_base_url("https://chatgpt.com/backend-api/codex")
    assert is_official_codex_base_url("https://chatgpt.com/backend-api/codex/")
    assert not is_official_codex_base_url(
        "https://evil.com/chatgpt.com/backend-api/codex"
    )
    assert not is_official_codex_base_url(
        "https://chatgpt.com.evil.com/backend-api/codex"
    )
    assert not is_official_codex_base_url("http://chatgpt.com/backend-api/codex")


def test_codex_account_headers_tolerate_malformed_tokens():
    assert codex_account_headers("not-a-jwt") == {}
    assert codex_account_headers("") == {}
    assert codex_account_headers(_jwt({"unrelated": True})) == {}
    assert codex_account_headers(_jwt([1, 2])) == {}  # type: ignore[arg-type]
    assert codex_account_headers(_jwt("x")) == {}  # type: ignore[arg-type]


def test_codex_system_list_content_becomes_instructions():
    provider = CodexResponsesProvider()
    _url, _headers, body = provider._responses_request(
        "m",
        [
            {
                "role": "system",
                "content": [
                    {"type": "text", "text": "be "},
                    {"type": "text", "text": "terse"},
                ],
            },
            {"role": "user", "content": "go"},
        ],
        None,
        "tok",
    )
    assert body["instructions"] == "be terse"
    assert body["input"] == [{"role": "user", "content": "go"}]


# --- gemini-connect (dark, C6) ------------------------------------------------


def test_gemini_connect_is_dark_and_fails_closed():
    provider = GeminiConnectProvider()
    assert provider.dark is True
    with pytest.raises(ProviderError, match="dark"):
        provider.build_request(
            "gemini-3", [{"role": "user", "content": "hi"}], None, ""
        )
    assert "C6" in DARK_REASON
    assert "Nous" in DARK_REASON


def test_vertex_url_quotes_path_segments_and_rejects_bad_location():
    provider = VertexProvider(project="proj/evil?x=1", location="us-central1")
    url, _h, _b = provider.build_request(
        "m@del:1", [{"role": "user", "content": "hi"}], None, "tok"
    )
    assert "/projects/proj%2Fevil%3Fx%3D1/" in url
    assert "/models/m%40del%3A1:generateContent" in url
    bad = VertexProvider(project="p", location="evil.com@x")
    with pytest.raises(ProviderError):
        bad.build_request("m", [], None, "tok")


def test_codex_non_text_system_content_is_not_dropped():
    provider = CodexResponsesProvider()
    _u, _h, body = provider._responses_request(
        "m",
        [
            {"role": "system", "content": {"type": "text", "text": "be terse"}},
            {"role": "user", "content": "go"},
        ],
        None,
        "tok",
    )
    assert body["instructions"] == "be terse"
    _u, _h, body2 = provider._responses_request(
        "m",
        [{"role": "system", "content": 123}, {"role": "user", "content": "go"}],
        None,
        "tok",
    )
    assert body2["instructions"] == "123"
    _u, _h, body3 = provider._responses_request(
        "m",
        [{"role": "system", "content": None}, {"role": "user", "content": "go"}],
        None,
        "tok",
    )
    assert any(item.get("role") == "system" for item in body3["input"])
