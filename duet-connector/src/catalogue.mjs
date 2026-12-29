// What each kept tool of the Cosmo host does, so that Claude is offered it the
// right way. The host decides what this connector may run (COSMO_CONNECTOR_ALLOW);
// this file never widens that. A tool that is not listed here is treated as one
// that changes things.

const entry = (kind, args = '') => ({ kind, args });

/** kind: 'read' changes nothing, 'act' does something, 'approval' needs the owner and is not run from here. */
export const CATALOGUE = Object.freeze({
  qua_gates_run: entry('act', 'correlation? (runs the test suites, up to 15 minutes)'),
  qua_secret_scan: entry('read'),
  qua_supply_chain_check: entry('read'),
  lead_roster_status: entry('read'),
  lead_doctor: entry('read', 'deadline_ms?'),
  lead_brief: entry('read', 'deadline_ms?'),
  lead_receipt_check: entry('read', 'ref'),
  omega_capacity: entry('read'),
  durable_status: entry('read'),
  cron_jobs_list: entry('read'),
  ult_status: entry('read', 'session_id?'),
  ult_ship_assess: entry('read'),
  ult_sessions_list: entry('read'),
  ult_session_get: entry('read', 'session_id, key?'),
  skill_read: entry('read', 'id'),
  lead_docs_search: entry('read', 'query, limit?'),
  lead_ownership_resolve: entry('read', 'paths'),
  lead_render_prompt: entry('read'),
  lead_bus_wait: entry('read', 'job_id, timeout_sec?'),
  sys_index_query: entry('read', 'sql'),
  sys_events_query: entry('read', 'kind?, surface?, session_id?, limit?'),
  sys_design_artifact_get: entry('read', 'path, ref?'),
  qua_contract_ack_status: entry('read', 'change_id'),
  infra_db_health: entry('read'),
  substrate_graph_heartbeat: entry('act', 'graph_id, node_id, lease_id, ttl_seconds?'),
  lead_event_emit: entry('approval', 'kind, payload?'),
  lead_intake_next: entry('approval'),
  lead_intake_ack: entry('approval', 'intake_id, graph_id?, message?, links?'),
  lead_graph_register: entry('approval', 'graph_id, nodes'),
  lead_graph_state: entry('approval', 'graph_id, node_id, action, surface?, lease_id?, note?'),
  lead_bus_start: entry('approval', 'runtime, goal, idempotency_key?, provider?'),
  sys_cache: entry('approval', 'action, key, value?, ttl_sec?'),
  sys_contract_propose: entry('approval', 'surface, version, breaking, change_id?, migration_note?, consumers_required?'),
  qua_receipt_approve: entry('approval', 'receipt_id, approver, note?'),
  qua_contract_ack: entry('approval', 'change_id, consumer, ack, note?'),
  cron_job_create: entry('approval', 'kind?, prompt, due_at or interval_seconds, session?'),
  cron_job_remove: entry('approval', 'job_id'),
  ult_track_complete: entry('approval', 'state'),
  ult_session_mark: entry('approval', 'mark, state'),
  substrate_graph_claim: entry('approval', 'graph_id, node_id, session_id'),
  substrate_graph_release: entry('approval', 'graph_id, node_id, lease_id'),
  substrate_graph_complete: entry('approval', 'graph_id, node_id, lease_id'),
  // Served by the host, and reachable only if its owner adds them to the allowlist.
  dispatch: entry('approval', 'seat, task, idempotency_key'),
  forge_run: entry('approval', 'spec, files?'),
});

export const describe = (name) => CATALOGUE[name] ?? entry('act', 'unknown; read the error message');
