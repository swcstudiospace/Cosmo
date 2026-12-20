// — Data plane (Console Unit 1, data-plane-first reference build) ————————
// Omega Prime's own local plane is exactly two resources (owner doctrine,
// 2026-12-19): NATS JetStream for events/lifecycle and Databend as the
// data warehouse, reached over SQL via its HTTP query API (the BendSQL
// wire interface). Unit 1's own data — the shell preferences — lives in
// Databend from the ground up; it was never in the Space's SQLite store
// and this module never falls back to it, or to any local file.
//
// Failure behaviour is honest degradation: every function returns a
// discriminated result with plane: "live" | "down". A down plane is
// reported to the caller (the client renders it in the shell footer);
// nothing is silently written anywhere else.
//
// Configuration (server environment only):
//   DATABEND_HTTP_URL  default http://127.0.0.1:8000
//   DATABEND_USER      default "root"
//   DATABEND_PASSWORD  default "" (local dev instance, no password)
//   NATS_URL           default nats://127.0.0.1:4222
//   NATS_TOKEN         JetStream auth token, when the server requires one
//
// JetStream taxonomy for Unit 1 (stream HARNESS, provisioned host-side):
//   harness.events.console.shell.prefs.updated  {actor, navWidth, navCollapsed, lastView, at}
//   harness.events.console.shell.session.started {actor, at}  (published by the smoke script)
// BendSQL schema (DDL recorded in console/drizzle-plane/0001_shell_prefs.sql):
//   database omega_console; table shell_prefs(actor, nav_width,
//   nav_collapsed, last_view, updated_at) — one row per actor, replaced
//   on write (the warehouse keeps the current record; lifecycle history
//   is the JetStream event log, not row history).

export type ShellPrefsRecord = {
  navWidth: number;
  navCollapsed: boolean;
  lastView: string;
};

export type PlaneResult<T> =
  | { plane: "live"; value: T }
  | { plane: "down"; error: string };

const databendUrl = () => process.env.DATABEND_HTTP_URL ?? "http://127.0.0.1:8000";
const databendUser = () => process.env.DATABEND_USER ?? "root";
const databendPassword = () => process.env.DATABEND_PASSWORD ?? "";

async function bendsql(sqlText: string): Promise<PlaneResult<unknown[][]>> {
  try {
    const res = await fetch(`${databendUrl()}/v1/query`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization:
          "Basic " + Buffer.from(`${databendUser()}:${databendPassword()}`).toString("base64"),
      },
      body: JSON.stringify({ sql: sqlText, pagination: { wait_time_secs: 10 } }),
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) return { plane: "down", error: `databend HTTP ${res.status}` };
    const body = (await res.json()) as { data?: unknown[][]; state?: string; error?: { message?: string } | string };
    if (body.error) return { plane: "down", error: typeof body.error === "string" ? body.error : body.error.message ?? "databend error" };
    if (body.state && body.state !== "Succeeded") return { plane: "down", error: `databend state ${body.state}` };
    return { plane: "live", value: body.data ?? [] };
  } catch (e) {
    return { plane: "down", error: e instanceof Error ? e.message : String(e) };
  }
}

const esc = (v: string) => v.replace(/'/g, "''");

export async function planeGetShellPrefs(actor: string): Promise<PlaneResult<ShellPrefsRecord | null>> {
  const r = await bendsql(
    `SELECT nav_width, nav_collapsed, last_view FROM omega_console.shell_prefs WHERE actor = '${esc(actor)}'`,
  );
  if (r.plane === "down") return r;
  const row = r.value[0];
  if (!row) return { plane: "live", value: null };
  return {
    plane: "live",
    value: {
      navWidth: Number(row[0]),
      navCollapsed: row[1] === true || row[1] === 1 || row[1] === "1" || row[1] === "true",
      lastView: String(row[2]),
    },
  };
}

export async function planeSaveShellPrefs(
  actor: string,
  prefs: ShellPrefsRecord,
): Promise<PlaneResult<true>> {
  // One row per actor: DELETE + INSERT in place of an upsert — Databend's
  // REPLACE INTO requires an ON (conflict) clause; the two-statement form
  // is the verified round-trip on the local engine (2026-12-19).
  const del = await bendsql(`DELETE FROM omega_console.shell_prefs WHERE actor = '${esc(actor)}'`);
  if (del.plane === "down") return del;
  const w = await bendsql(
    `INSERT INTO omega_console.shell_prefs (actor, nav_width, nav_collapsed, last_view, updated_at) VALUES ('${esc(actor)}', ${Math.trunc(prefs.navWidth)}, ${prefs.navCollapsed ? "true" : "false"}, '${esc(prefs.lastView)}', now())`,
  );
  if (w.plane === "down") return w;
  const pub = await planePublish("harness.events.console.shell.prefs.updated", {
    actor,
    navWidth: prefs.navWidth,
    navCollapsed: prefs.navCollapsed,
    lastView: prefs.lastView,
    at: new Date().toISOString(),
  });
  // The warehouse write is the record; a failed event publish is reported
  // as a degraded (down) result so the caller never claims the lifecycle
  // flowed when it did not.
  if (pub.plane === "down") return pub;
  return { plane: "live", value: true };
}

// Minimal JetStream publish over the core NATS protocol (no new runtime
// dependency): CONNECT, PUB with a JetStream API ack wait via an inbox
// subscription on $JS.API.PUBLISH is not part of core PUB, so this uses a
// plain core publish and then confirms stream storage by requesting
// stream info is out of scope here — the smoke script
// (console/scripts/plane-smoke.ts) proves storage with a real consumer.
// This function fails closed: any socket/protocol error is plane "down".
export async function planePublish(subject: string, payload: unknown): Promise<PlaneResult<true>> {
  const { connect } = await import("net");
  const url = new URL(process.env.NATS_URL ?? "nats://127.0.0.1:4222");
  const host = url.hostname;
  const port = Number(url.port || 4222);
  const token = process.env.NATS_TOKEN;
  return await new Promise<PlaneResult<true>>((resolve) => {
    const socket = connect(port, host);
    let buf = Buffer.alloc(0);
    let stage = 0;
    const fail = (error: string) => {
      socket.destroy();
      resolve({ plane: "down", error });
    };
    socket.setTimeout(5000, () => fail("nats timeout"));
    socket.on("error", (e) => fail(e.message));
    socket.on("data", (chunk: Buffer) => {
      buf = Buffer.concat([buf, chunk]);
      for (;;) {
        const idx = buf.indexOf("\r\n");
        if (idx < 0) return;
        const line = buf.subarray(0, idx).toString();
        buf = buf.subarray(idx + 2);
        if (stage === 0 && line.startsWith("INFO")) {
          const auth = token ? `, "auth_token": ${JSON.stringify(token)}` : "";
          socket.write(`CONNECT {"verbose": false, "pedantic": false, "name": "omega-console-plane"${auth}}\r\nPING\r\n`);
          stage = 1;
        } else if (stage === 1 && line === "PONG") {
          const body = Buffer.from(JSON.stringify(payload));
          socket.write(`PUB ${subject} ${body.length}\r\n`);
          socket.write(body);
          socket.write("\r\nPING\r\n");
          stage = 2;
        } else if (stage === 2 && line === "PONG") {
          socket.end();
          resolve({ plane: "live", value: true });
          return;
        } else if (line.startsWith("-ERR")) {
          fail(line);
          return;
        }
      }
    });
  });
}
