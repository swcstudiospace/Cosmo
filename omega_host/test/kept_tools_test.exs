defmodule OmegaHost.KeptToolsTest do
  use ExUnit.Case, async: true

  alias OmegaHost.KeptTools

  test "the kept surface is exactly K6 + K7 + K8 — nothing archived returns" do
    assert KeptTools.tools() == [
             "qua_gates_run",
             "qua_secret_scan",
             "qua_supply_chain_check",
             "lead_roster_status",
             "lead_doctor",
             "lead_brief",
             "lead_receipt_check",
             "omega_capacity",
             "durable_status",
             "cron_jobs_list",
             "ult_status",
             "ult_ship_assess",
             "ult_sessions_list",
             "ult_session_get",
             "skill_read",
             "forge_run",
             "dispatch"
           ]

    assert {:error, why} = KeptTools.run("mob_device_list")
    assert why =~ "archived"
    assert {:error, _} = KeptTools.run("harness_upsert")
    assert {:error, _} = KeptTools.run("qua_greptile_review")
  end

  test "secret scan names patterns and lines, never values" do
    content =
      Enum.join(
        [
          "defmodule Innocent do",
          "  @key \"AKIAIOSFODNN7EXAMPLE\"",
          "  # -----BEGIN RSA PRIVATE KEY-----",
          "  @moduledoc \"nothing here\"",
          "end"
        ],
        "\n"
      )

    findings = KeptTools.scan_content(content)
    assert {2, "aws-access-key-id"} in findings
    assert {3, "private-key-header"} in findings
    assert length(findings) == 2
    # the matched secret values are not in the findings
    refute inspect(findings) =~ "AKIAIOSFODNN7EXAMPLE"
  end

  test "deadline machinery: a slow leg is marked unreachable, the read returns (P15)" do
    legs = [
      {"fast", fn -> %{"ok" => true} end},
      {"slow", fn -> Process.sleep(5_000); %{"ok" => true} end},
      {"never-reached", fn -> %{"ok" => true} end}
    ]

    started = System.monotonic_time(:millisecond)
    results = KeptTools.run_legs(legs, 300)
    elapsed = System.monotonic_time(:millisecond) - started

    assert elapsed < 2_000
    assert [%{"leg" => "fast", "status" => "ok"}, slow, never] = results
    assert slow["status"] == "unreachable"
    assert never["status"] == "unreachable"
  end

  test "a failed forge verification never reports state=verified" do
    job = %{"kind" => "tool", "name" => "x"}
    written = %{"candidate_ref" => "abc"}
    outcome = %{"outcome_id" => "out-1"}

    failed =
      KeptTools.forge_verified_receipt("graph-1", job, written, outcome, %{
        "verdict" => "fail",
        "checks" => []
      })

    assert failed["state"] == "verify_failed"
    assert failed["verification_outcome"] == "fail"

    passed =
      KeptTools.forge_verified_receipt("graph-1", job, written, outcome, %{
        "verdict" => "pass",
        "checks" => []
      })

    assert passed["state"] == "verified"

    # F-80: tag AND verdict must both pass.
    inconsistent =
      KeptTools.forge_verified_receipt("graph-1", job, written, outcome, %{"verdict" => "pass", "checks" => []}, :verify_failed)

    assert inconsistent["state"] == "verify_failed"
  end

  test "omega_capacity reports the estate truth: no plan allowlisted (P-1 stands)" do
    {:ok, summary} = KeptTools.run("omega_capacity")
    assert summary["selected"] == nil
    assert Enum.all?(summary["plans"], &(&1["allowlisted"] == false))
  end

  test "cron_jobs_list names only the host's own scheduled job" do
    {:ok, summary} = KeptTools.run("cron_jobs_list")
    assert [%{"name" => "continuum-reconciler"}] = summary["jobs"]
  end
end
