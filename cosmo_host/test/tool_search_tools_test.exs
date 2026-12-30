defmodule CosmoHost.ToolSearchToolsTest do
  @moduledoc """
  Wave 11 — the tool search / deferral bridge: BM25F catalogue search
  (the Python W6 test intents, re-run against the Elixir port),
  tool_describe's full entry + surface facts, and tool_call's
  invoke-by-name with the target's gates unchanged.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.{KeptTools, ToolSearch}

  # The Python W6 fixture catalogue (test_w6_tool_search.py at tag
  # python-build-final-2026-12-23).
  @catalogue [
    %{
      "name" => "read_file",
      "description" => "Read a file from disk and return its contents.",
      "parameters_text" => "path offset"
    },
    %{
      "name" => "write_file",
      "description" => "Write contents to a file on disk, creating it if needed.",
      "parameters_text" => "path content"
    },
    %{
      "name" => "web_search",
      "description" => "Search the web for current information and return results.",
      "parameters_text" => "query limit"
    },
    %{
      "name" => "send_email",
      "description" => "Send an email message to a recipient.",
      "parameters_text" => "recipient subject body"
    },
    %{
      "name" => "search_files",
      "description" => "Search file contents across a directory tree for a pattern.",
      "parameters_text" => "pattern path"
    }
  ]

  defp names(results), do: Enum.map(results, &elem(&1, 0))

  # ------------------------------------------------------------------
  # The BM25 core — the Python W6 intents

  test "search ranks the best match first" do
    results = ToolSearch.search_entries(@catalogue, "search the web", 3)
    assert [{name, score} | _] = results
    assert name == "web_search"
    assert score > 0
    refute "send_email" in names(results)
  end

  test "a file-reading query ranks the file reader first" do
    results = ToolSearch.search_entries(@catalogue, "read file contents", 2)
    assert [{name, _score} | _] = results
    assert name in ["read_file", "search_files"]
    assert name == "read_file"
  end

  test "a name match outweighs a description match" do
    catalogue = [
      %{
        "name" => "weather_lookup",
        "description" => "Get the forecast.",
        "parameters_text" => "city"
      },
      %{
        "name" => "generic_tool",
        "description" => "weather weather weather lookup",
        "parameters_text" => ""
      }
    ]

    results = ToolSearch.search_entries(catalogue, "weather lookup", 2)
    assert [{name, _score} | _] = results
    assert name == "weather_lookup"
  end

  test "parameter text is searchable but the weakest field" do
    results = ToolSearch.search_entries(@catalogue, "recipient", 5)
    assert [{name, _score}] = results
    assert name == "send_email"
  end

  test "limits are honoured, and empty cases return nothing" do
    assert [first] = ToolSearch.search_entries(@catalogue, "read file path", 1)
    assert elem(first, 0) == "read_file"
    assert ToolSearch.search_entries(@catalogue, "read file", 0) == []
    assert ToolSearch.search_entries(@catalogue, "zzzznomatch", 5) == []
    assert ToolSearch.search_entries([], "anything") == []
    assert ToolSearch.search_entries(@catalogue, "   ", 5) == []
  end

  test "tokenisation splits camelCase and snake_case and lowercases" do
    assert ToolSearch.tokenize("readFile") == ["read", "file"]
    assert ToolSearch.tokenize("read_file") == ["read", "file"]
    assert ToolSearch.tokenize("HTTPServer") == ["http", "server"]
    assert ToolSearch.tokenize("") == []
  end

  # ------------------------------------------------------------------
  # Registration

  test "the three tools are on the roster and in the catalogue" do
    for tool <- ~w(tool_search tool_describe tool_call) do
      assert tool in KeptTools.tools()
      assert tool in KeptTools.served_tools()
    end

    assert length(KeptTools.tools()) == 137
  end

  test "tool_call is approval-required and not a default scoped read; search and describe are plain reads" do
    assert "tool_call" in KeptTools.approval_required_tools()
    refute "tool_call" in KeptTools.read_tools()
    refute "tool_call" in KeptTools.sensitive_tools()
    assert "tool_search" in KeptTools.read_tools()
    assert "tool_describe" in KeptTools.read_tools()
    refute "tool_search" in KeptTools.sensitive_tools()
    refute "tool_describe" in KeptTools.sensitive_tools()
  end

  # ------------------------------------------------------------------
  # tool_search through the served surface

  test "tool_search finds the Vercel deployments tool for a deployments query" do
    assert {:ok, envelope} =
             KeptTools.run("tool_search", %{"query" => "list vercel deployments"})

    assert envelope["tool"] == "tool_search"
    matches = envelope["result"]["matches"]
    assert [%{"name" => "web_vercel_deployments"} | _] = matches
    assert hd(matches)["description"] =~ "Vercel"
    # Summaries only: no full schema rides along (the deferral economy).
    refute Map.has_key?(hd(matches), "properties")
  end

  test "tool_search defaults to five matches and caps at twenty" do
    assert {:ok, envelope} = KeptTools.run("tool_search", %{"query" => "read"})
    assert length(envelope["result"]["matches"]) <= 5

    assert {:ok, envelope} =
             KeptTools.run("tool_search", %{"query" => "tool", "limit" => 500})

    assert length(envelope["result"]["matches"]) <= 20
  end

  test "tool_search without a query string refuses" do
    assert {:error, envelope} = KeptTools.run("tool_search", %{})
    assert envelope["error"] =~ "requires a \"query\" string"
  end

  # ------------------------------------------------------------------
  # tool_describe through the served surface

  test "tool_describe returns the full entry and surface facts of a known tool" do
    assert {:ok, envelope} = KeptTools.run("tool_describe", %{"name" => "mcp_call"})
    result = envelope["result"]
    assert result["name"] == "mcp_call"
    assert result["description"] =~ "MCP server"
    assert result["properties"]["server"]["type"] == "string"
    assert "server" in result["required"]
    assert result["approval_required"] == true
    assert result["sensitive"] == false
    assert result["served"] == true
  end

  test "tool_describe of the bridge itself reports it approval-required" do
    assert {:ok, envelope} = KeptTools.run("tool_describe", %{"name" => "tool_call"})
    assert envelope["result"]["approval_required"] == true
    assert envelope["result"]["served"] == true
  end

  test "tool_describe of an unknown name is a structured not_found" do
    assert {:error, envelope} = KeptTools.run("tool_describe", %{"name" => "no_such_tool"})
    assert envelope["error"] =~ "not_found"
  end

  # ------------------------------------------------------------------
  # tool_call through the served surface

  # F-10 regression: the scoped surface is the boundary. A principal
  # holding only the default scoped reads can search and describe (the
  # catalogue is documentation) but can never reach tool_call: the
  # scoped check refuses it before dispatch, whatever its args carry.
  test "a default scoped principal is refused tool_call at the scoped surface" do
    args = %{
      "name" => "skill_read",
      "arguments" => %{"id" => "cosmo"},
      "approved" => true
    }

    assert {:forbidden, "tool_call"} = KeptTools.run_scoped("tool_call", args, [])
    assert {:forbidden, "tool_call"} = KeptTools.run_scoped("tool_call", args, ["skill_read"])

    # The read side of the bridge stays available to the same principal.
    assert {:ok, _envelope} =
             KeptTools.run_scoped("tool_search", %{"query" => "deployments"}, [])
  end

  # F-8: the mounted-pack describe branch carries the same surface-fact
  # keys as every other branch — present and boolean, never nil.
  test "tool_describe of a mounted pack tool reports the full fact shape" do
    assert {:ok, _} =
             CosmoHost.ToolPacks.load(%{"app" => "fixture_echo", "task_id" => "w11-f8"})

    assert {:ok, envelope} = KeptTools.run("tool_describe", %{"name" => "fixture_echo_ping"})
    result = envelope["result"]
    assert result["mounted"] == true
    assert result["catalogue_entry"] == false
    assert result["approval_required"] == false
    assert result["sensitive"] == false

    assert {:ok, _} =
             CosmoHost.ToolPacks.load(%{
               "app" => "fixture_echo",
               "task_id" => "w11-f8",
               "unload" => true
             })
  end

  test "tool_call without its own approval invokes nothing" do
    assert {:error, envelope} =
             KeptTools.run("tool_call", %{"name" => "skill_read", "arguments" => %{"id" => "x"}})

    assert envelope["error"] =~ "approval_required: tool_call requires approval"
  end

  test "tool_call invokes a real served read end-to-end" do
    assert {:ok, envelope} =
             KeptTools.run("tool_call", %{
               "name" => "skill_read",
               "arguments" => %{"id" => "commands/audit"},
               "approved" => true
             })

    result = envelope["result"]
    assert result["tool"] == "skill_read"
    assert result["ok"] == true
    assert result["result"]["id"] == "commands/audit"
    assert result["result"]["sha256_verified"] == true
  end

  test "tool_call propagates an approval-required target's refusal when approval is absent" do
    assert {:error, envelope} =
             KeptTools.run("tool_call", %{
               "name" => "mcp_call",
               "arguments" => %{"server" => "fixture", "tool" => "echo"},
               "approved" => true
             })

    assert envelope["error"] =~ "approval_required: mcp_call requires approval"
  end

  test "tool_call refuses recursion into the meta-tools" do
    for meta <- ~w(tool_call tool_search tool_describe) do
      assert {:error, envelope} =
               KeptTools.run("tool_call", %{
                 "name" => meta,
                 "arguments" => %{},
                 "approved" => true
               })

      assert envelope["error"] =~ "meta-tool"
    end
  end

  test "tool_call refuses an unknown target with the closed-surface refusal" do
    assert {:error, envelope} =
             KeptTools.run("tool_call", %{
               "name" => "omega_command",
               "arguments" => %{"command" => "status"},
               "approved" => true
             })

    assert envelope["error"] =~ "kept surface is closed"
  end
end
