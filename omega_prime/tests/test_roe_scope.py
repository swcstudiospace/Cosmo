"""RoE multi-scope grant composition: narrowing a merged allowlist.

Covers :func:`omega_prime.redteam.roe.grant_scope_filter`, used when an
operator restricts a multi-artifact union (see ``authorize_all``) to a
specific engagement type before registering tools.
"""

from __future__ import annotations

from omega_prime.redteam.roe import grant_scope_filter
from omega_prime.tools.redteam import REDTEAM_TOOL_NAMES

ALLOWLIST = set(REDTEAM_TOOL_NAMES)


def test_allowlist_fixture_is_the_eleven_registered_tools():
    assert len(ALLOWLIST) == 11


def test_scope_mission_keeps_only_mission_tools():
    assert (
        grant_scope_filter(ALLOWLIST, "mission")
        == {tool for tool in ALLOWLIST if "mission" in tool}
        == {"tempest_mission_start", "tempest_mission_stop"}
    )


def test_scope_hat_keeps_only_hat_tools():
    assert (
        grant_scope_filter(ALLOWLIST, "hat")
        == {tool for tool in ALLOWLIST if "hat" in tool}
        == {"tempest_hats_list", "tempest_hat_dispatch"}
    )


def test_scope_without_match_returns_empty_set():
    assert grant_scope_filter(ALLOWLIST, "audit") == set()


def test_unrestricted_allowlist_passes_through_as_none():
    assert grant_scope_filter(None, "mission") is None


def test_blank_scope_fails_closed_to_empty():
    assert grant_scope_filter(ALLOWLIST, "  ") == set()


def test_matching_is_case_insensitive():
    assert grant_scope_filter(ALLOWLIST, "Mission") == {
        "tempest_mission_start",
        "tempest_mission_stop",
    }
