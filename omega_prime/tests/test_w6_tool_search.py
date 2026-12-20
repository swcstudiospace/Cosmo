"""W6.6: BM25 tool search — ranking order and field weighting."""

from __future__ import annotations

from typing import Any

from omega_prime.agent.tool_search import ToolEntry, ToolSearch, search_tools

CATALOGUE = [
    ToolEntry(
        name="read_file",
        description="Read a file from disk and return its contents.",
        parameters_text="path offset",
    ),
    ToolEntry(
        name="write_file",
        description="Write contents to a file on disk, creating it if needed.",
        parameters_text="path content",
    ),
    ToolEntry(
        name="web_search",
        description="Search the web for current information and return results.",
        parameters_text="query limit",
    ),
    ToolEntry(
        name="send_email",
        description="Send an email message to a recipient.",
        parameters_text="recipient subject body",
    ),
    ToolEntry(
        name="search_files",
        description="Search file contents across a directory tree for a pattern.",
        parameters_text="pattern path",
    ),
]


def test_search_ranks_best_match_first():
    results = ToolSearch(CATALOGUE).search("search the web", limit=3)
    assert results[0][0] == "web_search"
    assert results[0][1] > 0
    names = [name for name, _ in results]
    assert "send_email" not in names


def test_search_file_reading_query():
    results = ToolSearch(CATALOGUE).search("read file contents", limit=2)
    assert results[0][0] in ("read_file", "search_files")
    assert results[0][0] == "read_file"


def test_name_match_outweighs_description_match():
    catalogue = [
        ToolEntry(
            name="weather_lookup",
            description="Get the forecast.",
            parameters_text="city",
        ),
        ToolEntry(
            name="generic_tool",
            description="weather weather weather lookup",
            parameters_text="",
        ),
    ]
    results = ToolSearch(catalogue).search("weather lookup", limit=2)
    assert results[0][0] == "weather_lookup"


def test_parameter_text_is_searchable_but_weakest_field():
    results = ToolSearch(CATALOGUE).search("recipient", limit=5)
    assert len(results) == 1
    assert results[0][0] == "send_email"


def test_search_from_tool_defs_and_limits():
    defs: list[ToolEntry | dict[str, Any]] = [
        {
            "type": "function",
            "function": {
                "name": "read_file",
                "description": "Read a file.",
                "parameters": {
                    "type": "object",
                    "properties": {"path": {"type": "string"}},
                },
            },
        },
        {
            "name": "web_search",
            "description": "Search the web.",
            "parameters_text": "query",
        },
    ]
    results = search_tools(defs, "read file path", limit=1)
    assert len(results) == 1
    assert results[0][0] == "read_file"
    assert search_tools(defs, "read file", limit=0) == []
    assert search_tools(defs, "zzzznomatch", limit=5) == []
    assert search_tools([], "anything") == []
