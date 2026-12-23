/**
 * Continuum bridge for Omega Prime (GPSL + interface + harness seam) —
 * Wave 5 adapter driver, in the Core (Wave 3) / Swarm (Wave 4) shape.
 *
 * Node bridge implementing the kernel driver discipline (SPEC §6):
 *   (1) send the event to the node's XState actor;
 *   (2) if history did not grow -> refusal, recorded locally, never mirrored;
 *   (3) for LAND, resolve the evidence ref BEFORE touching the actor;
 *   (4) insert one row into continuum_transitions (seq = history length);
 *   (5) publish the transition JSON to JetStream subject
 *       continuum.machine.<node_id> on stream CONTINUUM_MACHINES;
 *   (6) persist the snapshot (DELETE + INSERT into continuum_snapshots).
 *
 * Modes:
 *   ensure-schema                          apply continuum_schema.sql (idempotent)
 *   seed-receipt <id> <tool> <outcome> <detail> [correlation]
 *   create <node_id> <title> <owner>       register graph + node at proposed (idempotent)
 *   step <node_id> <title> <owner> <event-json-file>
 *                                          one transition; on refusal prints
 *                                          {"refused":true,"why":...} and exits 3;
 *                                          on success prints {"state","history","record"}
 *   state <node_id>                        current snapshot summary or {"exists":false}
 *   board <prefix>                         held + gated nodes under the prefix
 *
 * Seam-client modes (thin SQL/publish wrappers taking JSON args, used by
 * omega_prime/harness/kernel_client.py for the harness seam's
 * KernelLedgerBinding):
 *   seam-tables                            {"all":bool,"tables":{...}}
 *   seam-insert-graph <json-file>          one continuum_graphs row per graph_id
 *   seam-insert-transition <json-file>     one continuum_transitions row (seq as given)
 *   seam-upsert-snapshot <json-file>       DELETE + INSERT one continuum_snapshots row
 *   seam-get-receipt <receipt_id>          the continuum_receipts row or {"exists":false}
 *   seam-publish <subject> <json-file>     publish payload JSON to the flow
 *
 * Plane parameters come from the environment, with LOCAL defaults (this
 * machine's plane, per the kernel reference driver continuum.mjs):
 *   CONTINUUM_BENDSQL        (~/workspace/harness/databend/bendsql)
 *   CONTINUUM_PASS_FILE      (~/workspace/harness/kanbanos-bridge/run/databend-omega.pass)
 *                            — read at runtime, never printed or logged
 *   CONTINUUM_KERNEL_PACKAGE (~/workspace/programmes/graph-phase-continuum-upgrade/kernel/package)
 *   CONTINUUM_PYTHON         (~/workspace/programmes/delta-forge-data-continuum/wave6/.venv/bin/python)
 *   CONTINUUM_PUBLISH_PY     (kernel/driver/lib/publish.py)
 *   CONTINUUM_LEDGER_DB      (kanbanos_bridge)
 */
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const HOME = process.env.HOME;
const KERNEL_HOME = `${HOME}/workspace/programmes/graph-phase-continuum-upgrade/kernel`;
const PKG = process.env.CONTINUUM_KERNEL_PACKAGE || `${KERNEL_HOME}/package`;
const { createActor } = await import(`${PKG}/node_modules/xstate/dist/xstate.esm.js`);
const { phaseStateMachine, KERNEL_VERSION, PHASE_MACHINE_VERSION } = await import(`${PKG}/dist/src/index.js`);

const BENDSQL = process.env.CONTINUUM_BENDSQL || `${HOME}/workspace/harness/databend/bendsql`;
const PASS_FILE = process.env.CONTINUUM_PASS_FILE || `${HOME}/workspace/harness/kanbanos-bridge/run/databend-omega.pass`;
const PW = readFileSync(PASS_FILE, 'utf8').trim();
const DSN = `databend://omega_prime:${PW}@127.0.0.1:18000/default?sslmode=disable`;
const DB = process.env.CONTINUUM_LEDGER_DB || 'kanbanos_bridge';
const PY = process.env.CONTINUUM_PYTHON || `${HOME}/workspace/programmes/delta-forge-data-continuum/wave6/.venv/bin/python`;
const PUBLISH = process.env.CONTINUUM_PUBLISH_PY || `${KERNEL_HOME}/driver/lib/publish.py`;
const PUBLISH_LIB = `${KERNEL_HOME}/driver/lib`;

function sql(q) {
  return execFileSync(BENDSQL, ['--dsn', DSN, `--query=SET ROLE omega_plane; USE ${DB}; ${q}`], { encoding: 'utf8' });
}
function sqlRows(q) {
  const out = sql(q).trim();
  return out ? out.split('\n').map((l) => l.split('\t')) : [];
}
function publish(subject, obj) {
  const f = `/tmp/omega-continuum-pub-${process.pid}.json`;
  writeFileSync(f, JSON.stringify(obj));
  return execFileSync(PY, [PUBLISH, subject, f], { encoding: 'utf8', env: { ...process.env, PYTHONPATH: PUBLISH_LIB } }).trim();
}
const esc = (s) => String(s ?? '').replace(/\\/g, '\\\\').replace(/'/g, "\\'");
const now = () => new Date().toISOString();
const graphOf = (nodeId) => nodeId.split('/')[0];

function validateNodeId(nodeId) {
  if (!nodeId || /[\s.]/.test(nodeId) || !nodeId.includes('/')) {
    throw new Error(`invalid node_id '${nodeId}': must be '<graph>/<node>' with no dots or whitespace`);
  }
}

// ---- mirror machinery (SPEC §6, as the reference driver) ----
function mirrorTransition(actor, nodeId, ev) {
  const before = actor.getSnapshot().context.history.length;
  actor.send(ev);
  const h = actor.getSnapshot().context.history;
  if (h.length === before) return null;
  const rec = h[h.length - 1];
  const origin = rec.origin ?? '';
  const evidenceRef = rec.event === 'LAND' ? (ev.evidenceRef ?? '') : '';
  sql(`INSERT INTO continuum_transitions (node_id, graph_id, seq, from_state, to_state, event, origin_state, evidence_ref, at, note) VALUES ('${nodeId}', '${graphOf(nodeId)}', ${h.length}, '${rec.from}', '${rec.to}', '${rec.event}', ${origin ? `'${origin}'` : 'NULL'}, ${evidenceRef ? `'${esc(evidenceRef)}'` : 'NULL'}, '${rec.at}', '${esc(rec.note ?? ev.note ?? '')}')`);
  publish(`continuum.machine.${nodeId}`, { node_id: nodeId, seq: h.length, ...rec });
  return rec;
}
function persistSnapshot(actor, nodeId) {
  const snap = actor.getSnapshot();
  const ctx = snap.context;
  sql(`DELETE FROM continuum_snapshots WHERE node_id = '${nodeId}'`);
  sql(`INSERT INTO continuum_snapshots (node_id, graph_id, state, gate_question, hold_reason, hold_origin, snapshot, kernel_version, saved_at) VALUES ('${nodeId}', '${graphOf(nodeId)}', '${String(snap.value)}', '${esc(ctx.gateQuestion ?? '')}', '${esc(ctx.holdReason ?? '')}', '${esc(ctx.holdOrigin ?? '')}', '${esc(JSON.stringify(actor.getPersistedSnapshot()))}', '${KERNEL_VERSION}/${PHASE_MACHINE_VERSION}', '${now()}')`);
}
function snapshotRow(nodeId) {
  const rows = sqlRows(`SELECT snapshot FROM continuum_snapshots WHERE node_id = '${nodeId}'`);
  return rows.length ? rows[0] : null;
}
function restoreActor(nodeId) {
  const row = snapshotRow(nodeId);
  if (!row) return null;
  let raw = row.join('\t');
  if (raw.startsWith('"')) raw = raw.slice(1, -1).replaceAll('""', '"'); // bendsql CSV-quoting (DF-064)
  return createActor(phaseStateMachine, { snapshot: JSON.parse(raw) }).start();
}
// Guard §4.1: a LAND ref must resolve to a real continuum_receipts row.
function resolveEvidence(ref) {
  if (!ref) return null;
  const m = /^ledger:\/\/receipts\/(.+)$/.exec(ref);
  if (!m) return null;
  const rows = sqlRows(`SELECT receipt_id FROM continuum_receipts WHERE receipt_id = '${esc(m[1])}'`);
  return rows.length ? rows[0][0] : null;
}
function seedReceipt(receiptId, tool, outcome, detail, correlation = '') {
  sql(`DELETE FROM continuum_receipts WHERE receipt_id = '${esc(receiptId)}'`);
  sql(`INSERT INTO continuum_receipts (receipt_id, ts, correlation_id, caller, tool, outcome, detail) VALUES ('${esc(receiptId)}', '${now()}', '${esc(correlation)}', 'omega-continuum-adapter', '${esc(tool)}', '${esc(outcome)}', '${esc(detail)}')`);
}
function ensureGraph(graphId, title, owner) {
  const existing = sqlRows(`SELECT graph_id FROM continuum_graphs WHERE graph_id = '${esc(graphId)}'`);
  if (!existing.length) {
    sql(`INSERT INTO continuum_graphs (graph_id, title, owner, kernel_version, machine_version, created_at) VALUES ('${esc(graphId)}', '${esc(title ?? '')}', '${esc(owner ?? '')}', '${KERNEL_VERSION}', '${PHASE_MACHINE_VERSION}', '${now()}')`);
  }
}

const mode = process.argv[2];
const out = { mode, kernel: KERNEL_VERSION, phase_machine: PHASE_MACHINE_VERSION, results: [] };

if (mode === 'ensure-schema') {
  const raw = readFileSync(`${HERE}/continuum_schema.sql`, 'utf8');
  const stmts = raw.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n').split(/;\s*\n/).map((s) => s.trim()).filter((s) => s.startsWith('CREATE TABLE'));
  for (const s of stmts) sql(s);
  const tables = sqlRows(`SHOW TABLES`).map((r) => r[0]).filter((t) => t.startsWith('continuum_'));
  out.results.push({ applied: stmts.length, continuum_tables: tables });
  console.log(JSON.stringify(out, null, 1));
} else if (mode === 'seed-receipt') {
  const [, , , id, tool, outcome, detail, correlation] = process.argv;
  seedReceipt(id, tool, outcome, detail, correlation ?? '');
  out.results.push({ receipt: id, resolves: Boolean(resolveEvidence(`ledger://receipts/${id}`)) });
  console.log(JSON.stringify(out, null, 1));
} else if (mode === 'create') {
  const [, , , nodeId, title, owner] = process.argv;
  validateNodeId(nodeId);
  ensureGraph(graphOf(nodeId), title ?? nodeId, owner ?? '');
  const existing = restoreActor(nodeId);
  if (existing) {
    console.log(JSON.stringify({ node_id: nodeId, state: String(existing.getSnapshot().value), history: existing.getSnapshot().context.history.length, created: false }));
  } else {
    const actor = createActor(phaseStateMachine, { input: { nodeId, title: title ?? nodeId, owner: owner ?? '' } }).start();
    persistSnapshot(actor, nodeId);
    console.log(JSON.stringify({ node_id: nodeId, state: String(actor.getSnapshot().value), history: 0, created: true }));
  }
} else if (mode === 'step') {
  const [, , , nodeId, title, owner, eventFile] = process.argv;
  validateNodeId(nodeId);
  ensureGraph(graphOf(nodeId), title ?? nodeId, owner ?? '');
  const ev = { ...JSON.parse(readFileSync(eventFile, 'utf8')) };
  ev.at = ev.at ?? now();
  // Guard §4.1 / discipline step (3): LAND resolves evidence BEFORE the actor.
  if (ev.type === 'LAND' && !resolveEvidence(ev.evidenceRef)) {
    console.log(JSON.stringify({ refused: true, why: `evidence ref does not resolve: ${ev.evidenceRef ?? '(empty)'}` }));
    process.exit(3);
  }
  const actor = restoreActor(nodeId)
    ?? createActor(phaseStateMachine, { input: { nodeId, title: title ?? nodeId, owner: owner ?? '' } }).start();
  const stateBefore = String(actor.getSnapshot().value);
  const rec = mirrorTransition(actor, nodeId, ev);
  if (!rec) {
    console.log(JSON.stringify({ refused: true, why: `machine refused ${ev.type} in state ${stateBefore} (illegal transition or empty-evidence guard)` }));
    process.exit(3);
  }
  persistSnapshot(actor, nodeId);
  console.log(JSON.stringify({ state: String(actor.getSnapshot().value), history: actor.getSnapshot().context.history.length, record: rec }));
} else if (mode === 'state') {
  const nodeId = process.argv[3];
  const rows = sqlRows(`SELECT state, gate_question, hold_reason, hold_origin, kernel_version, saved_at FROM continuum_snapshots WHERE node_id = '${esc(nodeId)}'`);
  if (!rows.length) {
    console.log(JSON.stringify({ exists: false, node_id: nodeId }));
  } else {
    const [state, gate_question, hold_reason, hold_origin, kernel_version, saved_at] = rows[0];
    const count = Number(sqlRows(`SELECT count() FROM continuum_transitions WHERE node_id = '${esc(nodeId)}'`)[0][0]);
    console.log(JSON.stringify({ exists: true, node_id: nodeId, state, gate_question, hold_reason, hold_origin, kernel_version, saved_at, transitions: count }));
  }
} else if (mode === 'board') {
  const prefix = process.argv[3] ?? '';
  const board = sqlRows(`SELECT node_id, state, gate_question, hold_reason, hold_origin FROM continuum_snapshots WHERE node_id LIKE '${esc(prefix)}%' AND state IN ('held', 'gated') ORDER BY node_id`);
  out.results = board.map(([node_id, state, gate_question, hold_reason, hold_origin]) => ({ node_id, state, gate_question, hold_reason, hold_origin }));
  console.log(JSON.stringify(out, null, 1));
} else if (mode === 'seam-tables') {
  const want = ['continuum_graphs', 'continuum_transitions', 'continuum_snapshots', 'continuum_receipts'];
  const have = new Set(sqlRows(`SHOW TABLES`).map((r) => r[0]));
  const tables = Object.fromEntries(want.map((t) => [t, have.has(t)]));
  console.log(JSON.stringify({ all: want.every((t) => tables[t]), tables }));
} else if (mode === 'seam-insert-graph') {
  // Contract translation (b): one continuum_graphs row per graph_id
  // (insert if absent); title/owner empty — the seam row carries none.
  const row = JSON.parse(readFileSync(process.argv[3], 'utf8'));
  const existing = sqlRows(`SELECT graph_id FROM continuum_graphs WHERE graph_id = '${esc(row.graph_id)}'`);
  if (!existing.length) {
    sql(`INSERT INTO continuum_graphs (graph_id, title, owner, kernel_version, machine_version, created_at) VALUES ('${esc(row.graph_id)}', '', '', '${esc(row.kernel_version ?? '')}', '${esc(row.machine_version ?? '')}', '${now()}')`);
    console.log(JSON.stringify({ inserted: true, graph_id: row.graph_id }));
  } else {
    console.log(JSON.stringify({ inserted: false, graph_id: row.graph_id }));
  }
} else if (mode === 'seam-insert-transition') {
  // Row arrives with the LEDGER seq already translated by the client
  // (contract translation (a): seam 0-based seq + 1).
  const row = JSON.parse(readFileSync(process.argv[3], 'utf8'));
  const payload = row.payload ?? {};
  const atIso = typeof row.at === 'number' ? new Date(row.at * 1000).toISOString() : String(row.at ?? now());
  // origin_state: an explicit payload origin wins; for the hold-family
  // events the origin is the state the node was held FROM (SPEC S4.2) —
  // the seam record's payload carries no origin key, so derive it from
  // from_state, as every other continuum writer does. (Harness W5 fix:
  // as first shipped, this mode left origin_state NULL on every
  // HOLD/BLOCK/GATE_REJECT row and the kit's K4/K6 failed on it.)
  const origin = payload.origin_state ?? payload.origin
    ?? (['HOLD', 'BLOCK', 'GATE_REJECT'].includes(row.event) ? row.from_state : null);
  const evidenceRef = payload.evidence_ref ?? payload.evidenceRef ?? null;
  // note is the PLAIN note (the ledger's established semantics — the
  // kit's replay maps note -> question/reason/evidenceRef): question
  // for GATE, reason for the hold family, the ref for LAND.
  const note = row.event === 'GATE' ? (payload.question ?? '')
    : ['HOLD', 'BLOCK', 'GATE_REJECT'].includes(row.event) ? (payload.reason ?? '')
    : row.event === 'LAND' ? (evidenceRef ?? '')
    : (payload.note ?? '');
  sql(`INSERT INTO continuum_transitions (node_id, graph_id, seq, from_state, to_state, event, origin_state, evidence_ref, at, note) VALUES ('${esc(row.node_id)}', '${esc(row.graph_id ?? graphOf(row.node_id))}', ${Number(row.seq)}, '${esc(row.from_state)}', '${esc(row.to_state)}', '${esc(row.event)}', ${origin ? `'${esc(origin)}'` : 'NULL'}, ${evidenceRef ? `'${esc(evidenceRef)}'` : 'NULL'}, '${esc(atIso)}', '${esc(note)}')`);
  console.log(JSON.stringify({ inserted: true, node_id: row.node_id, seq: Number(row.seq) }));
} else if (mode === 'seam-upsert-snapshot') {
  // Contract translation (c): graph_id is the node id's first segment.
  // When the client supplies the node's recorded transitions, the
  // stored snapshot is the KERNEL persisted snapshot derived by
  // replaying them through the XState phase machine — the artefact
  // every other continuum writer stores (SPEC S4.4) and the shape
  // restore/reconcile read. (Harness W5 fix: as first shipped, this
  // mode stored the seam's own cache dict, which has no
  // context.history — the kit's K2/K8/K9 failed on it.) Without
  // transitions, the caller's dict is stored as given (legacy path).
  const snap = JSON.parse(readFileSync(process.argv[3], 'utf8'));
  const nodeId = snap.node_id;
  validateNodeId(nodeId);
  let state = snap.state, gateQuestion = snap.gate_question ?? '',
      holdReason = snap.hold_reason ?? '', holdOrigin = snap.hold_origin ?? '',
      stored = JSON.stringify(snap),
      kernelVersion = snap.seam_version ?? KERNEL_VERSION;
  if (Array.isArray(snap.transitions)) {
    const actor = createActor(phaseStateMachine, {
      input: { nodeId, title: nodeId, owner: 'harness-seam' } }).start();
    for (const t of snap.transitions) {
      const ev = { type: t.event, at: t.at };
      if (t.event === 'GATE') ev.question = t.note;
      if (t.event === 'GATE_APPROVE' && t.note) ev.note = t.note;
      if (t.event === 'GATE_REJECT' || t.event === 'HOLD' || t.event === 'BLOCK') ev.reason = t.note;
      if (t.event === 'REPROPOSE' && t.note) ev.note = t.note;
      if (t.event === 'LAND') ev.evidenceRef = t.note;
      actor.send(ev);
    }
    const s = actor.getSnapshot();
    state = String(s.value);
    gateQuestion = s.context.gateQuestion ?? '';
    holdReason = s.context.holdReason ?? '';
    holdOrigin = s.context.holdOrigin ?? '';
    stored = JSON.stringify(actor.getPersistedSnapshot());
    kernelVersion = `${KERNEL_VERSION}/${PHASE_MACHINE_VERSION}`;
  }
  sql(`DELETE FROM continuum_snapshots WHERE node_id = '${esc(nodeId)}'`);
  sql(`INSERT INTO continuum_snapshots (node_id, graph_id, state, gate_question, hold_reason, hold_origin, snapshot, kernel_version, saved_at) VALUES ('${esc(nodeId)}', '${esc(graphOf(nodeId))}', '${esc(state)}', '${esc(gateQuestion)}', '${esc(holdReason)}', '${esc(holdOrigin)}', '${esc(stored)}', '${esc(kernelVersion)}', '${now()}')`);
  console.log(JSON.stringify({ upserted: true, node_id: nodeId, state }));
} else if (mode === 'seam-get-receipt') {
  const id = process.argv[3];
  const rows = sqlRows(`SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail FROM continuum_receipts WHERE receipt_id = '${esc(id)}'`);
  if (!rows.length) {
    console.log(JSON.stringify({ exists: false, receipt_id: id }));
  } else {
    const [receipt_id, ts, correlation_id, caller, tool, outcome, ...rest] = rows[0];
    console.log(JSON.stringify({ exists: true, receipt_id, ts, correlation_id, caller, tool, outcome, detail: rest.join('\t') }));
  }
} else if (mode === 'seam-publish') {
  // Contract translation (e): publish to the subject exactly as given
  // (CONTINUUM_MACHINES subject continuum.machine.<node_id>).
  const subject = process.argv[3];
  const payload = JSON.parse(readFileSync(process.argv[4], 'utf8'));
  const ack = publish(subject, payload);
  console.log(JSON.stringify({ published: true, subject, ack }));
} else {
  throw new Error(`unknown mode ${mode}`);
}
