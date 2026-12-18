"""Wave 5 clean-room memory skill surface (A7/D9): surface only, store injected."""

import pytest

from omega_prime.agent.memory_skill import MemoryRequest, MemorySkillSurface


def make_surface():
    stored = {}

    def store(request):
        if request.operation == "remember":
            stored["m1"] = request.text
            return "m1"
        if request.operation == "recall":
            return [v for v in stored.values() if request.query in v]
        if request.operation == "forget":
            return stored.pop(request.memory_id, None) is not None
        raise AssertionError(request.operation)

    return MemorySkillSurface(store), stored


def test_remember_recall_forget_round_trip():
    surface, _ = make_surface()
    assert surface.remember("the sky is blue").content == "m1"
    found = surface.recall("sky")
    assert found.ok and found.content == ["the sky is blue"]
    assert surface.forget("m1").content is True
    assert surface.recall("sky").content == []


def test_validation_errors_are_results_not_exceptions():
    surface, _ = make_surface()
    assert surface.remember("  ").ok is False
    assert surface.recall("").ok is False
    assert surface.forget("").ok is False
    bad = surface.invoke(MemoryRequest(operation="erase", text="x"))
    assert bad.ok is False and "unknown" in bad.error


def test_store_failure_is_captured():
    def boom(request):
        raise RuntimeError("store down")

    surface = MemorySkillSurface(boom)
    result = surface.remember("x")
    assert result.ok is False and "store down" in result.error


def test_non_callable_store_is_refused():
    with pytest.raises(ValueError):
        MemorySkillSurface(store=None)


def test_invoke_uses_captured_operation_for_duck_typed_requests():
    class Duck:
        def validate(self):
            return None

    surface = MemorySkillSurface(lambda req: "stored")
    result = surface.invoke(Duck())
    assert result.ok is True
    assert result.operation == ""
