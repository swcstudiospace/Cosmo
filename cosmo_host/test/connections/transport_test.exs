defmodule CosmoHost.Connections.TransportTest do
  @moduledoc """
  Parser tests for the five transports (Wave 4), against fixtures
  captured from the systems' real outputs on the estate host on
  2026-12-23 (trimmed to shape; counts/ids are the live values the
  wave's probes read). The live reads themselves are proven in the
  wave's receipts, not here — these tests pin the parsers so a shape
  change on any surface fails loudly instead of silently.
  """

  use ExUnit.Case, async: true

  alias CosmoHost.Connections.{Core, Realm, Substrate, Swarm, Ultrathink}

  test "core: parses the registry validation verdict" do
    out = """
    OK: registry valid (79 tools) at /home/administrator/src/repos/gsd-pstack/omp-plugin/registry/tools.json
    """

    assert {:ok, summary} = Core.parse_validate(out)
    assert summary["registry_tools"] == 79
    assert summary["verdict"] == "registry valid"
  end

  test "core: an unrecognised output is an error, never a pass" do
    assert {:error, reason} = Core.parse_validate("registry exploded\n")
    assert reason =~ "unexpected output"
  end

  test "swarm: parses the live view" do
    out =
      Jason.encode!(%{
        "status" => "ok",
        "source" => "task-store",
        "live" => %{
          "correlation_id" => "muse-omega-prime-harness-continuum-20261223",
          "swarm" => %{
            "state" => "completed",
            "running" => 0,
            "queued" => 0,
            "completed" => 2,
            "failed" => 0
          }
        }
      })

    assert {:ok, summary} = Swarm.parse_live(out)
    assert summary["source"] == "task-store"
    assert summary["correlation_id"] == "muse-omega-prime-harness-continuum-20261223"
    assert summary["swarm_state"] == "completed"
    assert summary["completed"] == 2
  end

  test "realm: parses the status snapshot, fail-closed state and all" do
    out =
      Jason.encode!(%{
        "snapshot" => %{
          "state" => "unbound",
          "reason" => "no workspace",
          "lastTransitionAt" => "2026-12-23T08:18:10.200Z",
          "contractVersion" => "1.0"
        },
        "boundRoot" => "/home/administrator/src/repos/agent-realm",
        "sessionId" => "p3840e664640d",
        "mode" => "fail-closed"
      })

    assert {:ok, summary} = Realm.parse_status(out)
    assert summary["state"] == "unbound"
    assert summary["reason"] == "no workspace"
    assert summary["session_id"] == "p3840e664640d"
    assert summary["mode"] == "fail-closed"
  end

  test "substrate: parses an SSE-framed planning_status result" do
    planning =
      Jason.encode!(%{
        "state" => "unavailable",
        "code" => "planning-dir-unavailable",
        "checkouts" => [
          %{"key" => "wt-a", "view" => %{"state" => "unavailable"}},
          %{"key" => "wt-b", "view" => %{"state" => "ok"}},
          %{"key" => "wt-c", "view" => %{"state" => "ok"}}
        ]
      })

    body =
      "event: message\ndata: " <>
        Jason.encode!(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "result" => %{"content" => [%{"type" => "text", "text" => planning}]}
        }) <> "\n\n"

    assert {:ok, summary} = Substrate.parse_planning(body)
    assert summary["checkouts"] == 3
    assert summary["checkouts_ok"] == 2
    assert summary["checkouts_unavailable"] == 1
    assert summary["state"] == "unavailable"
  end

  test "substrate: an MCP error is an error" do
    body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "error" => %{"code" => -32601}})
    assert {:error, reason} = Substrate.parse_planning(body)
    assert reason =~ "MCP error"
  end

  test "ultrathink: parses the structured sessions content" do
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{
          "content" => [%{"type" => "text", "text" => "sessions"}],
          "structuredContent" => %{
            "sessions" => [
              %{"sessionId" => "940570f9-9eae-4e29-9f48-5a3957b529cf", "status" => "running"},
              %{"sessionId" => "ac8f1b51-4163-41d1-a0a9-d38896324f71", "status" => "running"}
            ]
          }
        }
      })

    assert {:ok, summary} = Ultrathink.parse_sessions(body)
    assert summary["sessions"] == 2
    assert summary["by_status"] == %{"running" => 2}
    assert hd(summary["recent_ids"]) == "940570f9-9eae-4e29-9f48-5a3957b529cf"
  end

  test "ultrathink: the full read never cuts a text result" do
    text = String.duplicate("prompt ", 500)

    body =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        result: %{content: [%{type: "text", text: text}]}
      })

    assert {:ok, %{"text" => ^text}} = Ultrathink.parse_call_full("ultrathink_show", body)
    assert {:ok, %{"text" => cut}} = Ultrathink.parse_call("ultrathink_show", body)
    assert String.length(cut) == 1000
  end

  test "ultrathink: falls back to the text form's stated count" do
    text = "Planning: client-driven.\nRecent sessions, newest first (5):\n```text\n- x\n```"

    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{"content" => [%{"type" => "text", "text" => text}]}
      })

    assert {:ok, summary} = Ultrathink.parse_sessions(body)
    assert summary["sessions"] == 5
  end
end
