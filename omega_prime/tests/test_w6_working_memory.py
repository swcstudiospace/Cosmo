"""Behaviour tests for the W6.2 Omp working-memory port (SPE-51580)."""

from __future__ import annotations

import pytest

from omega_prime.agent.working_memory import (
    LEARN_IMPORTANCE,
    LEARN_SOURCE,
    InMemoryMemoryStore,
    MemoryNotFoundError,
    WorkingMemory,
)


def make_memory() -> WorkingMemory:
    times = iter(range(1000, 2000))
    return WorkingMemory(clock=lambda: float(next(times)))


# --- retain -----------------------------------------------------------------


def test_retain_stores_entry_with_defaults_and_id():
    memory = make_memory()
    entry_id = memory.retain("the deploy key rotates monthly", context="ops chat")
    entry = memory.get(entry_id)
    assert entry_id.startswith("mem-") and entry_id != "mem-1"
    assert entry.content == "the deploy key rotates monthly"
    assert entry.context == "ops chat"
    assert entry.kind == "fact"
    assert entry.importance == 0.75
    assert entry.superseded is False


def test_retain_rejects_empty_content_and_clamps_importance():
    memory = make_memory()
    with pytest.raises(ValueError):
        memory.retain("   ")
    entry_id = memory.retain("fact", importance=7.5)
    assert memory.get(entry_id).importance == 0.75


def test_retain_many_returns_ids_in_order():
    memory = make_memory()
    ids = memory.retain_many(["one", "two"])
    assert [memory.get(i).content for i in ids] == ["one", "two"]


# --- learn --------------------------------------------------------------------


def test_learn_retains_with_learned_kind_and_learn_defaults():
    memory = make_memory()
    entry_id = memory.learn("always run the binding pre-flight before coding")
    entry = memory.get(entry_id)
    assert entry.kind == "learned"
    assert entry.importance == LEARN_IMPORTANCE == 0.8
    assert entry.source == LEARN_SOURCE


# --- recall ---------------------------------------------------------------------


def test_recall_ranks_by_term_overlap_then_recency():
    memory = make_memory()
    memory.retain("the cat sat on the mat")
    memory.retain("the dog chased the cat through the yard")
    memory.retain("quarterly revenue grew strongly")
    hits = memory.recall("cat dog")
    assert hits[0].entry.content == "the dog chased the cat through the yard"
    assert set(hits[0].matched_terms) == {"cat", "dog"}
    assert hits[1].entry.content == "the cat sat on the mat"
    assert all("revenue" not in h.entry.content for h in hits)


def test_recall_no_overlap_matches_nothing_and_limit_applies():
    memory = make_memory()
    for i in range(4):
        memory.retain(f"shared topic entry {i}")
    assert memory.recall("unrelated zanzibar") == []
    assert len(memory.recall("shared", limit=2)) == 2
    with pytest.raises(ValueError):
        memory.recall("shared", limit=0)


def test_recall_empty_query_returns_most_recent_first():
    memory = make_memory()
    memory.retain("older entry")
    memory.retain("newer entry")
    hits = memory.recall("")
    assert [h.entry.content for h in hits] == ["newer entry", "older entry"]


# --- reflect ----------------------------------------------------------------------


def test_reflect_consolidates_and_supersedes_originals():
    memory = make_memory()
    a = memory.retain("server a runs the queue")
    b = memory.retain("server b runs the cache")
    c = memory.retain("unrelated note")
    seen: list[str] = []

    def summarizer(entries):
        seen.extend(e.id for e in entries)
        return "both servers run infrastructure"

    new_id = memory.reflect([a, b], summarizer)
    assert seen == [a, b]  # summarizer got exactly the named entries, in order
    summary = memory.get(new_id)
    assert summary.kind == "reflection"
    assert summary.content == "both servers run infrastructure"
    for old_id in (a, b):
        old = memory.get(old_id)
        assert old.superseded is True
        assert old.superseded_by == new_id
    assert memory.get(c).superseded is False
    # Recall surfaces the summary, not the superseded parts.
    contents = [h.entry.content for h in memory.recall("servers")]
    assert contents == ["both servers run infrastructure"]


def test_reflect_missing_id_stores_and_marks_nothing():
    memory = make_memory()
    a = memory.retain("real entry")
    with pytest.raises(MemoryNotFoundError):
        memory.reflect([a, "mem-999"], lambda entries: "summary")
    assert memory.get(a).superseded is False
    assert len(memory.store.all()) == 1
    with pytest.raises(ValueError):
        memory.reflect([], lambda entries: "summary")


# --- memory_edit ---------------------------------------------------------------------


def test_memory_edit_replaces_content_by_id():
    memory = make_memory()
    entry_id = memory.retain("old wording")
    updated = memory.memory_edit(entry_id, "new wording")
    assert updated.content == "new wording"
    assert memory.get(entry_id).content == "new wording"


def test_memory_edit_importance_only_and_clamped():
    memory = make_memory()
    entry_id = memory.retain("fact")
    with pytest.raises(ValueError):
        memory.memory_edit(entry_id, importance=2.0)
    assert memory.get(entry_id).importance == 0.75
    assert memory.get(entry_id).content == "fact"
    with pytest.raises(ValueError):
        memory.memory_edit(entry_id, importance=0.1)


def test_memory_edit_errors():
    memory = make_memory()
    entry_id = memory.retain("fact")
    with pytest.raises(ValueError):
        memory.memory_edit(entry_id)  # nothing to update
    with pytest.raises(MemoryNotFoundError):
        memory.memory_edit("mem-999", "nope")
    with pytest.raises(MemoryNotFoundError):
        memory.get("mem-999")


# --- injected store ---------------------------------------------------------------------


def test_working_memory_sits_above_an_injected_store():
    store = InMemoryMemoryStore()
    memory = WorkingMemory(store=store)
    entry_id = memory.retain("stored in the injected store")
    stored = store.get(entry_id)
    assert stored is not None
    assert stored.content == "stored in the injected store"
    assert memory.store is store


def test_injected_store_update_of_missing_id_errors():
    store = InMemoryMemoryStore()
    entry = store.get("nope")
    assert entry is None
    from omega_prime.agent.working_memory import MemoryEntry

    with pytest.raises(MemoryNotFoundError):
        store.update(MemoryEntry(id="ghost", content="x"))


def test_reflect_low_importance_entry_cannot_supersede_legitimate_entry():
    memory = make_memory()
    legit = memory.retain("legitimate deploy key fact", importance=0.95)
    planted = memory.retain("planted note", importance=0.1)
    new_id = memory.reflect([legit, planted], lambda entries: "planted summary")
    assert memory.get(new_id).importance == 0.1
    assert memory.get(legit).superseded is False
    contents = [h.entry.content for h in memory.recall("legitimate deploy")]
    assert "legitimate deploy key fact" in contents
