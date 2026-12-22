"""Tool category gate (contract §7.4).

Fail-closed classification: a tool is executable through the
interface only if it is in the reviewed read/check set (the connector
allowlist's set, mirrored here as the service's own manifest) or is
the `omega_command` gateway. Everything else defaults to a blocked
category. `qua_greptile_review` is refused outright by standing
policy — it is not an approval category.
"""

READ_CHECK_TOOLS = {
    "omega_command", "read_file", "search_text", "skill_view", "todo_read",
    "session_search", "lsp_diagnostics", "x_mentions", "x_read_post",
    "telegram_updates", "discord_read", "lead_brief", "lead_docs_search",
    "lead_memory_recall", "lead_ownership_resolve", "lead_receipt_check",
    "lead_doctor", "lead_render_prompt", "lead_bus_wait", "lead_roster_status",
    "sys_index_query", "sys_events_query", "sys_lsp_diagnostics",
    "sys_design_artifact_get", "web_vercel_deployments", "web_preview_check",
    "web_bundle_secret_scan", "web_review_page", "mob_play_track_status",
    "mob_artifact_size_delta", "mob_lint_baseline_diff", "mob_testflight_status",
    "mob_entitlements_diff", "mob_review_risk_check", "mob_device_list",
    "mob_device_review", "infra_railway_status", "infra_railway_logs",
    "infra_railway_variable_names", "infra_tailscale_status", "infra_vps_units",
    "infra_db_health", "qua_gates_run", "qua_contract_ack_status",
    "qua_supply_chain_check", "qua_secret_scan", "app_api_smoke",
    "app_supabase_query", "app_feature_flags", "app_crash_reports",
    "app_scoreboard_get", "app_store_listing_get", "app_render_job_status",
    "ult_status", "ult_ship_assess", "ult_sessions_list", "ult_session_get",
    "substrate_docs_search", "swarm_status", "swarm_verify", "cron_jobs_list",
    "durable_status", "omega_capacity", "omega_jobs_status", "exec_job_poll",
    "exec_job_wait",
}

# Tools whose names make their blocked category unambiguous; anything
# else unknown is blocked as write-class by default (fail closed).
_SEND_HINTS = ("send", "post", "email", "message", "publish", "notify")
_DEPLOY_HINTS = ("deploy", "release", "promote")
_CLAIM_HINTS = ("claim", "approve", "approval", "merge", "kill", "stop",
                "start", "restart", "process")


def classify(tool: str) -> str:
    """Return the contract category for a tool name."""
    if tool == "qua_greptile_review":
        return "greptile-refused"
    if tool in READ_CHECK_TOOLS:
        return "read/check"
    low = tool.lower()
    if any(h in low for h in _SEND_HINTS):
        return "send"
    if any(h in low for h in _DEPLOY_HINTS):
        return "deploy"
    if any(h in low for h in _CLAIM_HINTS):
        return "claim/approval/process-control"
    return "write"


def category_allowed(tool: str) -> bool:
    return classify(tool) == "read/check"
