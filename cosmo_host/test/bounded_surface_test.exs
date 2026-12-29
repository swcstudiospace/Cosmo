defmodule CosmoHost.BoundedSurfaceTest do
  @moduledoc """
  Cosmo Tool Manipulation W3 — the bounded action surface:
  exactly three tools join the served set (14 → 17), each behaves
  to its contract, and the archived surface stays refused.
  (The Wave 1 desk core later grew the served set 17 → 35, the Wave 2 state writes grew it 35 → 44, and the
  Wave 3 bounded compute grew it 44 → 53; the Books personalisation
  engine grew it 53 → 68 and the LSP broker (B1) grew it 68 → 74
  with the six `lsp_*` reads; the count test below pins the
  current total.)
  """
  use ExUnit.Case, async: true

  alias CosmoHost.KeptTools

  # ------------------------------------------------------------------
  # Registry

  test "the served set is exactly 100: the kept 14 plus skill_read, forge_run, dispatch, the Wave 1 desk core, the Wave 2 state writes, the Wave 3 bounded compute, the LSP reads, the Books engine and the Storefront toolset and the AgentOS tools" do
    tools = KeptTools.tools()
    assert length(tools) == 100
    assert "skill_read" in tools
    assert "forge_run" in tools
    assert "dispatch" in tools

    for tool <- ~w(lsp_diagnostics lsp_definition lsp_references lsp_hover lsp_symbols lsp_status) do
      assert tool in tools
    end

    # The write-shaped LSP verbs stay unserved in B1.
    refute "lsp_rename" in tools
    refute "lsp_format" in tools
  end

  test "an archived tool still refuses cleanly (omega_command)" do
    assert {:error, why} = KeptTools.run("omega_command", %{"command" => "status"})
    assert why =~ "kept surface is closed"
    assert {:error, _} = KeptTools.run("lead_dispatch")
    assert {:error, _} = KeptTools.run("forge_promote")
  end

  # ------------------------------------------------------------------
  # skill_read

  test "skill_read returns the carried content and its manifest metadata, sha256 verified" do
    assert {:ok, envelope} = KeptTools.run("skill_read", %{"id" => "commands/audit"})
    # W4: served outputs arrive in the structured-output envelope
    assert envelope["tool"] == "skill_read"
    result = envelope["result"]
    assert result["tool"] == "skill_read"
    assert result["id"] == "commands/audit"
    assert result["pack"] == "commands"
    assert result["path"] == "commands/audit/SKILL.json"
    # Manifest spot-check: the sha256 recorded in
    # priv/skills/manifest.json for commands/audit.
    assert result["sha256"] == "b044111bc99ad4fdf8fe5f75b755b9269278b91afdfc0fd0de650208d0d653b0"
    assert result["bytes"] == 1028
    assert result["sha256_verified"] == true
    assert CosmoHost.Skills.sha256(result["content"]) == result["sha256"]
    assert byte_size(result["content"]) == 1028
  end

  test "skill_read refuses an unknown id cleanly" do
    assert {:error, why} = KeptTools.run("skill_read", %{"id" => "commands/no-such-skill"})
    assert why["error"] =~ "no carried skill"
  end

  test "skill_read requires an id" do
    assert {:error, why} = KeptTools.run("skill_read", %{})
    assert why["error"] =~ "requires an id"
    assert {:error, _} = KeptTools.run("skill_read", %{"id" => "  "})
  end

  # ------------------------------------------------------------------
  # forge_run

  test "forge_run refuses a malformed spec with the validation errors" do
    assert {:error, why} =
             KeptTools.run("forge_run", %{"spec" => %{"kind" => "tool", "name" => "x"}})

    assert why["error"] =~ "malformed spec"
    assert why["error"] =~ "capability"
  end

  test "forge_run requires a spec object" do
    assert {:error, why} = KeptTools.run("forge_run", %{})
    assert why["error"] =~ "requires a spec object"
    assert {:error, _} = KeptTools.run("forge_run", %{"spec" => "not-a-map"})
  end

  test "forge_run with a valid spec stops at the disabled ledger in the test env (nothing forged silently)" do
    spec = %{
      "kind" => "tool",
      "name" => "ledger_peek",
      "capability" => "Reads one receipt back from the continuum ledger by id.",
      "answers_gap" => "manual: W3 forge_run test fixture",
      "category" => "read",
      "risk_class" => "R0",
      "contract" => %{"inputs" => ["receipt_id"], "outputs" => ["receipt"]},
      "verification_plan" => ["unit_tests", "trial_invocation"]
    }

    assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec})
    assert why["error"] =~ "ledger disabled"
  end

  test "forge_run never exposes a promotion path" do
    refute "forge_promote" in KeptTools.tools()
    assert {:error, _} = KeptTools.run("forge_promote", %{"id" => "anything"})
  end

  # ------------------------------------------------------------------
  # dispatch (validation + disabled-ledger behaviour; the live
  # origination write is proven by the staging invocation, and the
  # seam's pure logic by CosmoHost.DispatchTest)

  test "dispatch validates seat, task and idempotency_key" do
    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "nobody",
               "task" => "work",
               "idempotency_key" => "k1"
             })

    assert why["error"] =~ "unknown seat"

    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "",
               "idempotency_key" => "k1"
             })

    assert why["error"] =~ "task"

    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "work",
               "idempotency_key" => ""
             })

    assert why["error"] =~ "idempotency_key"
  end

  test "dispatch with valid args stops at the disabled ledger in the test env (no silent origination)" do
    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "staging validation work order",
               "idempotency_key" => "w3-test-key"
             })

    assert why["error"] =~ "ledger disabled"
  end

  test "the dispatch bounds are the commissioned ones" do
    assert CosmoHost.Dispatch.max_in_flight() == 3
    assert CosmoHost.Dispatch.max_per_hour() == 10
    assert CosmoHost.Dispatch.roster_seats() == ["ember", "wonder", "haiku", "spark"]

    assert CosmoHost.Dispatch.in_flight_states() == [
             "QUEUED",
             "CLAIMED",
             "RUNNING",
             "WAITING_HITL"
           ]
  end
end
