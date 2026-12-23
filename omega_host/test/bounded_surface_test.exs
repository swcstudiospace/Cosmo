defmodule OmegaHost.BoundedSurfaceTest do
  @moduledoc """
  Cosmo Tool Manipulation W3 — the bounded action surface:
  exactly three tools join the served set (14 → 17), each behaves
  to its contract, and the archived surface stays refused.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.KeptTools

  # ------------------------------------------------------------------
  # Registry

  test "the served set is exactly 17: the kept 14 plus skill_read, forge_run, dispatch" do
    tools = KeptTools.tools()
    assert length(tools) == 17
    assert "skill_read" in tools
    assert "forge_run" in tools
    assert "dispatch" in tools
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
    assert {:ok, result} = KeptTools.run("skill_read", %{"id" => "commands/omega-audit"})
    assert result["tool"] == "skill_read"
    assert result["id"] == "commands/omega-audit"
    assert result["pack"] == "commands"
    assert result["path"] == "commands/omega-audit.md"
    # Manifest spot-check: the sha256 recorded in
    # priv/skills/manifest.json for commands/omega-audit.
    assert result["sha256"] == "d884b3dd645e78cdc42a028db1f48c37e556abc70de3ccc6e5eafef6ac1471ea"
    assert result["bytes"] == 554
    assert result["sha256_verified"] == true
    assert OmegaHost.Skills.sha256(result["content"]) == result["sha256"]
    assert byte_size(result["content"]) == 554
  end

  test "skill_read refuses an unknown id cleanly" do
    assert {:error, why} = KeptTools.run("skill_read", %{"id" => "commands/no-such-skill"})
    assert why =~ "no carried skill"
  end

  test "skill_read requires an id" do
    assert {:error, why} = KeptTools.run("skill_read", %{})
    assert why =~ "requires an id"
    assert {:error, _} = KeptTools.run("skill_read", %{"id" => "  "})
  end

  # ------------------------------------------------------------------
  # forge_run

  test "forge_run refuses a malformed spec with the validation errors" do
    assert {:error, why} = KeptTools.run("forge_run", %{"spec" => %{"kind" => "tool", "name" => "x"}})
    assert why =~ "malformed spec"
    assert why =~ "capability"
  end

  test "forge_run requires a spec object" do
    assert {:error, why} = KeptTools.run("forge_run", %{})
    assert why =~ "requires a spec object"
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
    assert why =~ "ledger disabled"
  end

  test "forge_run never exposes a promotion path" do
    refute "forge_promote" in KeptTools.tools()
    assert {:error, _} = KeptTools.run("forge_promote", %{"id" => "anything"})
  end

  # ------------------------------------------------------------------
  # dispatch (validation + disabled-ledger behaviour; the live
  # origination write is proven by the staging invocation, and the
  # seam's pure logic by OmegaHost.DispatchTest)

  test "dispatch validates seat, task and idempotency_key" do
    assert {:error, why} =
             KeptTools.run("dispatch", %{"seat" => "nobody", "task" => "work", "idempotency_key" => "k1"})

    assert why =~ "unknown seat"

    assert {:error, why} = KeptTools.run("dispatch", %{"seat" => "ember", "task" => "", "idempotency_key" => "k1"})
    assert why =~ "task"

    assert {:error, why} = KeptTools.run("dispatch", %{"seat" => "ember", "task" => "work", "idempotency_key" => ""})
    assert why =~ "idempotency_key"
  end

  test "dispatch with valid args stops at the disabled ledger in the test env (no silent origination)" do
    # F-33: identity comes from the authenticated principal (run/3
    # opts), never args["caller"] — a caller-asserted "operator"
    # is stripped and cannot impersonate anyone.
    assert {:error, why} =
             KeptTools.run(
               "dispatch",
               %{
                 "seat" => "ember",
                 "task" => "staging validation work order",
                 "idempotency_key" => "w3-test-key",
                 "caller" => "operator"
               },
               authenticated_caller: "ci-test"
             )

    assert why =~ "ledger disabled"
  end

  test "dispatch requires an authenticated principal (args caller is ignored), and a reason for wonder" do
    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "work",
               "idempotency_key" => "k2",
               "caller" => "operator"
             })

    assert why =~ "authenticated"

    # F-45: a caller-supplied _authenticated_principal in args is
    # stripped, so it cannot assert identity without a surface principal.
    assert {:error, why} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "work",
               "idempotency_key" => "k45",
               "_authenticated_principal" => "operator",
               "caller" => "operator"
             })

    assert why =~ "authenticated"

    # F-50: a non-string reason is a clean validation error, no raise.
    assert {:error, why} =
             KeptTools.run(
               "dispatch",
               %{"seat" => "ember", "task" => "work", "idempotency_key" => "k50", "reason" => %{"x" => 1}},
               authenticated_caller: "ci-test"
             )

    assert why =~ "reason"

    assert {:error, why} =
             KeptTools.run(
               "dispatch",
               %{"seat" => "wonder", "task" => "escalate", "idempotency_key" => "k3"},
               authenticated_caller: "ci-test"
             )

    assert why =~ "reason"
  end

  test "forge_run refuses malformed files and floors caller-declared risk host-side" do
    spec = %{
      "kind" => "tool",
      "name" => "ledger_peek2",
      "capability" => "Reads one receipt back from the continuum ledger by id.",
      "answers_gap" => "manual: W3 forge_run test fixture",
      "category" => "read",
      "risk_class" => "R0",
      "contract" => %{"inputs" => ["receipt_id"], "outputs" => ["receipt"]},
      "verification_plan" => ["unit_tests", "trial_invocation"]
    }

    assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec, "files" => "oops"})
    assert why =~ "files must be"

    assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec, "files" => %{"../evil.ex" => "x"}})
    assert why =~ "relative paths"

    # F-55: candidate files floor at R2 regardless of declared
    # category/contract — verify may execute them host-side.
    assert KeptTools.effective_forge_job(spec, %{"ledger_peek2.ex" => "x"})["risk_class"] == "R2"
    assert KeptTools.effective_forge_job(spec, %{"ledger_peek2.ex" => "alias :os _"})["risk_class"] == "R2"
    # F-32: trial_invocation in the verification plan floors a
    # "read" job at R1 even with no files; unknown category fails
    # closed at R2; contract effects override a lying category.
    assert KeptTools.effective_forge_job(spec, %{})["risk_class"] == "R1"
    assert KeptTools.effective_forge_job(%{spec | "category" => "bogus"}, %{})["risk_class"] == "R2"
    assert KeptTools.effective_forge_job(%{spec | "category" => nil}, %{})["risk_class"] == "R2"

    assert KeptTools.effective_forge_job(%{
             spec
             | "contract" => %{"inputs" => ["execute_deploy_command"], "outputs" => ["receipt"]}
           }, %{})["risk_class"] == "R2"

    assert KeptTools.effective_forge_job(%{spec | "category" => "execute"}, %{})["risk_class"] == "R2"
    assert KeptTools.effective_forge_job(%{spec | "risk_class" => "R2"}, %{})["risk_class"] == "R2"
    # F-93: non-whitelisted verification plans floor at R1 by default,
    # whatever spelling/structure they use.
    assert KeptTools.effective_forge_job(%{spec | "verification_plan" => ["unit_tests"]}, %{})["risk_class"] == "R0"
    assert KeptTools.effective_forge_job(%{spec | "verification_plan" => [%{"type" => "trial", "run" => true}]}, %{})["risk_class"] == "R1"
    assert KeptTools.effective_forge_job(%{spec | "verification_plan" => ["trial-invocation"]}, %{})["risk_class"] == "R1"
    assert KeptTools.effective_forge_job(%{spec | "verification_plan" => [], "answers_gap" => "spawn a process"}, %{})["risk_class"] == "R1"
    # F-94: invalid UTF-8 candidate contents refused at kept layer.
    assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec, "files" => %{"x.ex" => <<255>>}})
    assert why =~ "UTF-8"

    # F-66: effect keywords are read from actual values — atom terms
    # and keywords buried past inspect-truncation lengths count;
    # unextractable terms fail closed at R2.
    assert KeptTools.effective_forge_job(%{
             spec
             | "contract" => %{"inputs" => [:deploy_to_production], "outputs" => ["receipt"]}
           }, %{})["risk_class"] == "R2"

    long_prefix = String.duplicate("filler ", 200)

    assert KeptTools.effective_forge_job(%{
             spec
             | "capability" => long_prefix <> "then deploy to production"
           }, %{})["risk_class"] == "R2"

    assert KeptTools.effective_forge_job(%{
             spec
             | "contract" => %{"inputs" => [<<255, "deploy">>], "outputs" => ["receipt"]}
           }, %{})["risk_class"] == "R2"

    # F-69: drive/colon, dotted and tilde segments are refused.
    for path <- ["C:/evil.ex", ".../evil.ex", ".hidden/evil.ex", "dir./evil.ex", "~/evil.ex", "a:b.ex", ":evil.ex"] do
      assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec, "files" => %{path => "x"}})
      assert why =~ "relative paths"
    end
  end

  test "F-79/F-81/F-83: non-map args, leading-~ segments, and empty authenticated principal refuse cleanly" do
    for tool <- ["dispatch", "skill_read", "forge_run"] do
      assert {:error, _} = KeptTools.run(tool, "x")
      assert {:error, _} = KeptTools.run(tool, ["x"])
    end

    spec = %{
      "kind" => "tool",
      "name" => "ledger_peek3",
      "capability" => "Reads one receipt back from the continuum ledger by id.",
      "answers_gap" => "manual: W3 forge_run test fixture",
      "category" => "read",
      "risk_class" => "R0",
      "contract" => %{"inputs" => ["receipt_id"], "outputs" => ["receipt"]},
      "verification_plan" => ["unit_tests", "trial_invocation"]
    }

    for path <- ["~user/evil.ex", "~root/evil.ex", "dir/~evil.ex"] do
      assert {:error, why} = KeptTools.run("forge_run", %{"spec" => spec, "files" => %{path => "x"}})
      assert why =~ "relative paths"
    end

    assert {:error, why} =
             KeptTools.run("dispatch", %{"seat" => "ember", "task" => "work", "idempotency_key" => "k-empty-auth"},
               authenticated_caller: ""
             )

    assert why =~ "caller"
  end

  test "the dispatch bounds are the commissioned ones" do
    assert OmegaHost.Dispatch.max_in_flight() == 3
    assert OmegaHost.Dispatch.max_per_hour() == 10
    assert OmegaHost.Dispatch.roster_seats() == ["ember", "wonder", "haiku", "spark"]
    assert OmegaHost.Dispatch.in_flight_states() == ["QUEUED", "CLAIMED", "RUNNING", "WAITING_HITL"]
  end
end
