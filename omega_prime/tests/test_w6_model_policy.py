"""Wave 6 tests: KDL-subset parser and model PolicyEngine (B13)."""

from __future__ import annotations

import pytest

from omega_prime.agent.model_policy import (
    KdlParseError,
    ModelRecord,
    PolicyEngine,
    parse_kdl,
)

POLICY = """
// A small caller-supplied policy in the ported dialect.
policy {
    rule "prefer-vision" priority=10 {
        match model="claude-*" provider="anthropic"
        require "vision"
        effect "prefer"
    }
    rule "no-legacy" {
        match model="*-legacy"
        effect "deny"
    }
    rule "openai-needs-tools" {
        match provider="openai"
        require "tool-use"
        effect "allow"
    }
}
"""

CATALOG: list[ModelRecord | dict[str, object]] = [
    {
        "id": "claude-opus-1",
        "provider": "anthropic",
        "capabilities": ["vision", "tool-use"],
    },
    {"id": "claude-haiku-1", "provider": "anthropic", "capabilities": ["tool-use"]},
    {"id": "gpt-legacy", "provider": "openai", "capabilities": ["tool-use"]},
    {"id": "gpt-plain", "provider": "openai", "capabilities": []},
    {"id": "local-1", "provider": "local", "capabilities": []},
]


class TestKdlParser:
    def test_nodes_args_properties_children(self) -> None:
        doc = parse_kdl(
            'class "anthropic" {\n'
            '  family "opus" {\n'
            '    revision ">=4.7" {\n'
            "      snapcompact-frame-size 1932\n"
            "    }\n"
            "  }\n"
            "  prompt-cache-lookback 20\n"
            "  classifier-cot-extraction #true\n"
            "}\n"
        )
        (root,) = doc.nodes
        assert root.name == "class"
        assert root.args == ("anthropic",)
        family = root.child("family")
        assert family is not None
        assert family.args == ("opus",)
        revision = family.child("revision")
        assert revision is not None
        assert revision.child("snapcompact-frame-size").args == (1932,)  # type: ignore[union-attr]
        assert root.child("prompt-cache-lookback").args == (20,)  # type: ignore[union-attr]
        assert root.child("classifier-cot-extraction").args == (True,)  # type: ignore[union-attr]

    def test_properties_and_model_node(self) -> None:
        doc = parse_kdl(
            'model "claude-x" name="Claude X" {\n'
            "  reasoning #true\n"
            "  cost input=10 output=50 cache-read=1.5\n"
            "  limits context=1000000 max-tokens=128000\n"
            "}\n"
        )
        (model,) = doc.nodes
        assert model.properties == {"name": "Claude X"}
        cost = model.child("cost")
        assert cost is not None
        assert cost.properties == {"input": 10, "output": 50, "cache-read": 1.5}
        limits = model.child("limits")
        assert limits is not None
        assert limits.properties["context"] == 1000000

    def test_comments_and_semicolons(self) -> None:
        doc = parse_kdl(
            "// leading comment\n"
            'a 1; b "two" /* block /* nested */ comment */ #false\n'
            "c 3 // trailing\n"
        )
        assert [node.name for node in doc.nodes] == ["a", "b", "c"]
        assert doc.nodes[1].args == ("two", False)

    def test_string_escapes_and_raw_string(self) -> None:
        doc = parse_kdl('a "line\\nbreak" #"raw \\n literal"#\n')
        assert doc.nodes[0].args == ("line\nbreak", "raw \\n literal")

    def test_malformed_raises_with_position(self) -> None:
        with pytest.raises(KdlParseError) as caught:
            parse_kdl('a "unterminated\n')
        assert caught.value.line == 2  # reported at end of input
        with pytest.raises(KdlParseError):
            parse_kdl("a {\n")
        with pytest.raises(KdlParseError):
            parse_kdl('a "\\u{110000}"\n')


class TestPolicyEngine:
    def test_prefer_marks_capable_model(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decision = engine.evaluate(CATALOG[0])
        assert decision.allowed is True
        assert decision.preferred is True
        assert "prefer-vision" in decision.matched_rules

    def test_prefer_skipped_without_capability(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decision = engine.evaluate(CATALOG[1])
        assert decision.allowed is True
        assert decision.preferred is False

    def test_deny_by_model_glob(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decision = engine.evaluate(CATALOG[2])
        assert decision.allowed is False
        assert decision.effect == "deny"

    def test_allow_rule_missing_capability_denies(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decision = engine.evaluate(CATALOG[3])
        assert decision.allowed is False
        assert decision.missing_capabilities == ("tool-use",)

    def test_default_allow(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decision = engine.evaluate(CATALOG[4])
        assert decision.allowed is True
        assert decision.effect == "default"

    def test_priority_ordering_decides(self) -> None:
        engine = PolicyEngine.from_kdl(
            "policy {\n"
            '  rule "allow-all" priority=1 { match model="*"; effect "allow" }\n'
            '  rule "deny-first" priority=9 { match model="*"; effect "deny" }\n'
            "}\n"
        )
        decision = engine.evaluate(ModelRecord(id="any", provider="p"))
        assert decision.allowed is False
        assert decision.matched_rules[-1] == "deny-first"

    def test_shorthand_effect_nodes(self) -> None:
        engine = PolicyEngine.from_kdl(
            'deny model="bad-*"\nprefer provider="local" capability="vision"\n'
        )
        denied = engine.evaluate({"id": "bad-1", "provider": "x"})
        assert denied.allowed is False
        preferred = engine.evaluate(
            {"id": "ok", "provider": "local", "capabilities": ["vision"]}
        )
        assert preferred.allowed is True
        assert preferred.preferred is True

    def test_catalog_evaluation(self) -> None:
        engine = PolicyEngine.from_kdl(POLICY)
        decisions = engine.evaluate_catalog(CATALOG)
        assert [d.allowed for d in decisions] == [True, True, False, False, True]
        assert [d.model_id for d in engine.preferred_models(CATALOG)] == [
            "claude-opus-1"
        ]
        assert len(engine.allowed_models(CATALOG)) == 3

    def test_rule_without_effect_rejected(self) -> None:
        with pytest.raises(ValueError, match="effect"):
            PolicyEngine.from_kdl('rule "empty" { match model="*" }\n')
