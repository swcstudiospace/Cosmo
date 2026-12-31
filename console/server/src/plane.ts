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
  { plane: "live"; value: T } | { plane: "down"; error: string };

const databendUrl = () =>
  process.env.DATABEND_HTTP_URL ?? "http://127.0.0.1:8000";
const databendUser = () => process.env.DATABEND_USER ?? "root";
const databendPassword = () => process.env.DATABEND_PASSWORD ?? "";

async function bendsql(sqlText: string): Promise<PlaneResult<unknown[][]>> {
  try {
    const res = await fetch(`${databendUrl()}/v1/query`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization:
          "Basic " +
          Buffer.from(`${databendUser()}:${databendPassword()}`).toString(
            "base64",
          ),
      },
      body: JSON.stringify({
        sql: sqlText,
        pagination: { wait_time_secs: 10 },
      }),
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) return { plane: "down", error: `databend HTTP ${res.status}` };
    const body = (await res.json()) as {
      data?: unknown[][];
      state?: string;
      error?: { message?: string } | string;
    };
    if (body.error)
      return {
        plane: "down",
        error:
          typeof body.error === "string"
            ? body.error
            : (body.error.message ?? "databend error"),
      };
    if (body.state && body.state !== "Succeeded")
      return { plane: "down", error: `databend state ${body.state}` };
    return { plane: "live", value: body.data ?? [] };
  } catch (e) {
    return { plane: "down", error: e instanceof Error ? e.message : String(e) };
  }
}

// Databend reads backslash as an escape inside string literals, so it must be
// escaped first or a trailing one swallows the closing quote.
const esc = (v: string) => v.replace(/\\/g, "\\\\").replace(/'/g, "''");

export async function planeGetShellPrefs(
  actor: string,
): Promise<PlaneResult<ShellPrefsRecord | null>> {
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
      navCollapsed:
        row[1] === true || row[1] === 1 || row[1] === "1" || row[1] === "true",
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
  const del = await bendsql(
    `DELETE FROM omega_console.shell_prefs WHERE actor = '${esc(actor)}'`,
  );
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

// Bounds what a PubAck exchange may make us buffer.
const MAX_NATS_BYTES = 64 * 1024;

// Minimal JetStream publish over the core NATS protocol (no new runtime
// dependency): the message is published with a reply inbox and counts as
// live only when JetStream answers on that inbox with a PubAck naming the
// HARNESS stream and a sequence. Fails closed: a socket or protocol error, a
// close, any other reply or no ack within the deadline is plane "down".
export async function planePublish(
  subject: string,
  payload: unknown,
): Promise<PlaneResult<true>> {
  const { connect } = await import("net");
  const url = new URL(process.env.NATS_URL ?? "nats://127.0.0.1:4222");
  const host = url.hostname;
  const port = Number(url.port || 4222);
  const token = process.env.NATS_TOKEN;
  const inbox = `_INBOX.${crypto.randomUUID()}`;
  return await new Promise<PlaneResult<true>>((resolve) => {
    const socket = connect(port, host);
    let buf = Buffer.alloc(0);
    let published = false;
    // Byte length of the reply payload announced by the last MSG line.
    let replyBytes: number | null = null;
    const finish = (result: PlaneResult<true>) => {
      clearTimeout(deadline);
      socket.destroy();
      resolve(result);
    };
    const fail = (error: string) => finish({ plane: "down", error });
    // Absolute, not idle: a server that keeps talking cannot extend it.
    const deadline = setTimeout(() => fail("nats timeout"), 5000);
    socket.on("error", (e) => fail(e.message));
    socket.on("close", () =>
      fail("nats connection closed before the publish was acknowledged"),
    );
    socket.on("data", (chunk: Buffer) => {
      buf = Buffer.concat([buf, chunk]);
      for (;;) {
        if (replyBytes !== null) {
          if (buf.length < replyBytes + 2) return;
          const reply = buf.subarray(0, replyBytes).toString();
          try {
            const ack = JSON.parse(reply) as {
              stream?: string;
              seq?: number;
              error?: unknown;
            };
            if (
              ack.stream === "HARNESS" &&
              Number.isInteger(ack.seq) &&
              !ack.error
            )
              finish({ plane: "live", value: true });
            else fail(`jetstream refused the publish: ${reply}`);
          } catch {
            fail("jetstream sent an unreadable publish ack");
          }
          return;
        }
        const idx = buf.indexOf("\r\n");
        if (idx < 0) {
          if (buf.length > MAX_NATS_BYTES)
            fail("nats protocol error: unterminated line");
          return;
        }
        const line = buf.subarray(0, idx).toString();
        buf = buf.subarray(idx + 2);
        if (line.startsWith("INFO")) {
          const auth = token ? `, "auth_token": ${JSON.stringify(token)}` : "";
          socket.write(
            `CONNECT {"verbose": false, "pedantic": false, "name": "omega-console-plane"${auth}}\r\nPING\r\n`,
          );
        } else if (line === "PONG" && !published) {
          published = true;
          const body = Buffer.from(JSON.stringify(payload));
          socket.write(
            `SUB ${inbox} 1\r\nPUB ${subject} ${inbox} ${body.length}\r\n`,
          );
          socket.write(body);
          socket.write("\r\n");
        } else if (line === "PING") {
          socket.write("PONG\r\n");
        } else if (line.startsWith("MSG ")) {
          // MSG <subject> <sid> <bytes>
          const [, to, sid, size = ""] = line.split(" ");
          if (
            to !== inbox ||
            sid !== "1" ||
            !/^\d+$/.test(size) ||
            Number(size) > MAX_NATS_BYTES
          ) {
            fail(`nats protocol error: unexpected ${line}`);
            return;
          }
          replyBytes = Number(size);
        } else if (line !== "PONG" && line !== "+OK") {
          fail(
            line.startsWith("-ERR")
              ? line
              : `nats protocol error: unexpected ${line}`,
          );
          return;
        }
      }
    });
  });
}
