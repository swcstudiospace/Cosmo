defmodule CosmoHost.KeptToolsTest do
  use ExUnit.Case, async: true

  alias CosmoHost.KeptTools

  test "the kept surface is exactly K6 + K7 + K8, waves 1 to 3, the LSP reads, the Books engine and the Storefront toolset — nothing archived returns" do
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
             "dispatch",
             "lead_docs_search",
             "lead_ownership_resolve",
             "lead_event_emit",
             "lead_render_prompt",
             "lead_intake_next",
             "lead_intake_ack",
             "lead_graph_register",
             "lead_graph_state",
             "lead_bus_start",
             "lead_bus_wait",
             "sys_index_query",
             "sys_events_query",
             "sys_cache",
             "sys_contract_propose",
             "sys_design_artifact_get",
             "qua_receipt_approve",
             "qua_contract_ack",
             "qua_contract_ack_status",
             "cron_job_create",
             "cron_job_remove",
             "ult_track_complete",
             "ult_session_mark",
             "substrate_graph_claim",
             "substrate_graph_release",
             "substrate_graph_complete",
             "substrate_graph_heartbeat",
             "infra_db_health",
             "ast_grep",
             "ast_edit",
             "checkpoint",
             "substrate_solana_anchor_construct",
             "substrate_solana_anchor_verify",
             "mob_artifact_size_delta",
             "mob_lint_baseline_diff",
             "mob_entitlements_diff",
             "mob_review_risk_check",
             "lsp_diagnostics",
             "lsp_definition",
             "lsp_references",
             "lsp_hover",
             "lsp_symbols",
             "lsp_status",
             "sys_lsp_diagnostics",
             "book_title_register",
             "book_title_get",
             "book_asset_ingest",
             "book_asset_list",
             "book_profile_list",
             "book_render_personalised",
             "book_render_catalogue",
             "book_preflight_get",
             "book_colouring_assemble",
             "book_order_intake",
             "book_order_get",
             "book_fulfil_plan",
             "book_fulfil_submit",
             "book_catalogue_sync",
             "book_status",
             "store_candidate_add",
             "store_candidate_list",
             "store_candidate_get",
             "store_margin_evaluate",
             "store_margin_get",
             "store_provenance_record",
             "store_provenance_get",
             "store_gate_check",
             "store_compliance_check",
             "store_listing_draft",
             "store_listing_validate",
             "store_listing_submit",
             "store_tags_set",
             "store_tags_query",
             "store_upsell_plan",
             "store_upsell_get",
             "store_keepa_get",
             "store_fees_estimate",
             "store_status",
             "agentos_fs_list",
             "agentos_fs_read",
             "agentos_fs_stat",
             "agentos_fs_write",
             "agentos_fs_move",
             "agentos_fs_remove",
             "agentos_exec",
             "actor_state_get",
             "actor_state_list",
             "actor_state_put",
             "actor_state_delete",
             "web_fetch",
             "web_extract",
             "web_search",
             "mcp_call",
             "mcp_tools",
             "dap_stop",
             "web_preview_check",
             "web_vercel_deployments",
             "infra_railway_status",
             "infra_railway_logs",
             "infra_railway_variable_names",
             "infra_tailscale_status",
             "infra_vps_units",
             "web_vercel_promote",
             "web_vercel_rollback",
             "infra_railway_redeploy",
             "skill_view",
             "harness_get",
             "harness_list",
             "skill_manage",
             "manage_skill",
             "harness_upsert",
             "harness_delete",
             "harness_refine",
             "harness_rollback",
             "a2a_discover",
             "a2a_task",
             "a2a_send",
             "app_tools_load",
             "tool_search",
             "tool_describe",
             "tool_call"
           ]

    assert {:error, why} = KeptTools.run("mob_device_list")
    assert why =~ "archived"
    assert {:error, _} = KeptTools.run("harness_promote")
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
      {"slow",
       fn ->
         Process.sleep(5_000)
         %{"ok" => true}
       end},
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

  test "omega_capacity reports the estate truth: no plan allowlisted (P-1 stands)" do
    {:ok, summary} = KeptTools.run("omega_capacity")
    assert summary["result"]["selected"] == nil
    # envelope contract: result fields never leak to the top level
    refute Map.has_key?(summary, "selected")
    refute Map.has_key?(summary, "plans")
    assert is_list(summary["result"]["plans"])
    assert Enum.all?(summary["result"]["plans"], &(&1["allowlisted"] == false))
  end

  test "non-map args are refused enveloped, not silently coerced (F-5)" do
    assert {:error, envelope} = KeptTools.run("skill_read", "bogus")
    assert KeptTools.error_envelope?(envelope)
    assert envelope["error"] =~ "must be a map"
    assert {:error, cron} = KeptTools.run("cron_jobs_list", "bogus")
    assert KeptTools.error_envelope?(cron)
    assert {:error, why} = KeptTools.run("mob_device_list", ["bogus"])
    assert why =~ "archived"
  end

  test "cron_jobs_list names the host's own timers" do
    {:ok, summary} = KeptTools.run("cron_jobs_list")
    names = Enum.map(summary["result"]["jobs"], & &1["name"])
    assert "continuum-reconciler" in names
    assert "agent-curator" in names
  end
end
