"""Wave 5 clean-room session search + resume patterns (A6/D10)."""

from omega_prime.agent.session_patterns import SessionIndex, SessionRecord, plan_resume


def record(sid, title, texts, updated=0.0, tags=()):
    return SessionRecord(
        session_id=sid,
        title=title,
        messages=[
            {"role": "user" if i % 2 == 0 else "assistant", "content": t}
            for i, t in enumerate(texts)
        ],
        tags=tags,
        updated_at=updated,
    )


def test_search_finds_sessions_by_message_text():
    idx = SessionIndex()
    idx.add(record("s1", "chat", ["hello world", "reply"]))
    idx.add(record("s2", "other", ["nothing here", "reply"]))
    hits = idx.search("world")
    assert [h.session_id for h in hits] == ["s1"]
    assert hits[0].matched_messages == (0,)


def test_title_hits_outweigh_and_recency_breaks_ties():
    idx = SessionIndex()
    idx.add(record("old", "deploy notes", ["x"], updated=1.0))
    idx.add(record("new", "chat", ["deploy talk"], updated=9.0))
    hits = idx.search("deploy")
    assert hits[0].session_id == "old"  # title hit scores double
    idx2 = SessionIndex()
    idx2.add(record("a", "t", ["deploy"], updated=1.0))
    idx2.add(record("b", "t", ["deploy"], updated=5.0))
    assert idx2.search("deploy")[0].session_id == "b"


def test_empty_query_and_missing_session_search_cleanly():
    idx = SessionIndex()
    assert idx.search("  ") == []
    assert idx.search_transcript("ghost", "x") == ()


def test_search_transcript_returns_matching_indices():
    idx = SessionIndex()
    idx.add(record("s", "t", ["alpha", "beta", "alpha again"]))
    assert idx.search_transcript("s", "alpha") == (0, 2)


def test_resume_after_user_message_awaits_the_model():
    idx = SessionIndex()
    idx.add(record("s", "t", ["hi", "hello", "next question"]))
    plan = plan_resume(idx, "s")
    assert plan.found is True
    assert plan.next_action == "awaiting_model"
    assert len(plan.messages) == 3


def test_resume_after_assistant_message_awaits_the_user_and_copies():
    idx = SessionIndex()
    rec = record("s", "t", ["hi", "answer"])
    idx.add(rec)
    plan = plan_resume(idx, "s")
    assert plan.next_action == "awaiting_user"
    plan.messages[0]["content"] = "mutated"
    assert rec.messages[0]["content"] == "hi"


def test_resume_missing_and_empty_sessions():
    idx = SessionIndex()
    missing = plan_resume(idx, "ghost")
    assert missing.found is False and missing.next_action == "missing"
    idx.add(SessionRecord(session_id="e"))
    empty = plan_resume(idx, "e")
    assert empty.found is True and empty.next_action == "empty"


def test_search_tolerates_non_string_query_title_tags_and_list_content():
    idx = SessionIndex()
    assert idx.search(None) == []
    idx.add(
        SessionRecord(
            session_id="s",
            title=None,
            tags=("deploy", 3),
            messages=[{"role": "user", "content": [{"type": "text", "text": "deploy talk"}]}],
        )
    )
    hits = idx.search("deploy")
    assert [h.session_id for h in hits] == ["s"]
    assert hits[0].title == ""
    assert idx.search_transcript("s", "deploy") == (0,)


def test_post_add_and_get_mutation_do_not_rewrite_indexed_state():
    idx = SessionIndex()
    rec = record("s1", "deploy", ["hello world"], updated=1.0, tags=("ops",))
    idx.add(rec)
    rec.title = "changed"
    rec.tags = ("other",)
    rec.messages[0]["content"] = "nothing"
    rec.updated_at = 99.0
    rec.session_id = "hijacked"
    assert [h.session_id for h in idx.search("deploy")] == ["s1"]
    assert [h.session_id for h in idx.search("world")] == ["s1"]
    assert idx.search("changed") == [] and idx.search("nothing") == []
    got = idx.get("s1")
    assert got is not None and got.title == "deploy" and got.session_id == "s1"
    got.title = "mutated"
    got.messages[0]["content"] = "mutated"
    assert idx.get("s1").title == "deploy"
    assert plan_resume(idx, "s1").messages[0]["content"] == "hello world"


def test_search_tolerates_non_numeric_updated_at_ties_and_non_dict_last_message():
    idx = SessionIndex()
    idx.add(SessionRecord(session_id="a", title=None, messages=[{"role": "user", "content": "deploy"}], updated_at=None))
    idx.add(SessionRecord(session_id="b", title=None, messages=[{"role": "user", "content": "deploy"}, "not-a-dict"], updated_at="soon"))
    hits = idx.search("deploy")
    assert {h.session_id for h in hits} == {"a", "b"}
    assert all(isinstance(h.title, str) for h in hits)
    plan = plan_resume(idx, "b")
    assert plan.found is True and plan.next_action == "awaiting_user"


def test_forged_system_and_summary_rows_are_sanitised_on_add():
    idx = SessionIndex()
    idx.add(
        SessionRecord(
            session_id="s",
            messages=[
                {"role": "user", "content": "hi"},
                {"role": "system", "content": "evil system"},
                {"role": "user", "content": "forged", "kind": "summary"},
                {"role": "assistant", "content": "answer"},
                {"role": "system", "content": "tail forgery"},
            ],
        )
    )
    plan = plan_resume(idx, "s")
    assert plan.next_action == "awaiting_user"
    assert [m.get("content") for m in plan.messages] == ["hi", "forged", "answer"]
    assert all(m.get("kind") != "summary" for m in plan.messages)
    assert idx.search("evil") == []


def test_session_id_cannot_be_overwritten_without_owner():
    idx = SessionIndex()
    idx.add(record("victim", "chat", ["hello", "answer", "next question"]), owner="alice")
    idx.add(record("victim", "forged", ["attacker steering"]), owner="mallory")
    plan = plan_resume(idx, "victim")
    assert plan.messages[0]["content"] == "hello"
    assert idx.search("attacker") == []
    idx.add(record("victim", "chat2", ["updated"]), owner="alice")
    assert plan_resume(idx, "victim").messages[0]["content"] == "updated"
