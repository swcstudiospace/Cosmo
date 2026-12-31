// Data-plane smoke for Console Unit 1: applies the recorded DDL, then
// proves a BendSQL write/read round-trip for shell prefs and a JetStream
// publish, using the same module the server actions use
// (server/src/plane.ts). Run: bun run scripts/plane-smoke.ts
// Exit 0 only when BOTH plane resources answer; a down resource exits 1
// with the failure named — this script never fakes a pass.
import {
  planeGetShellPrefs,
  planeSaveShellPrefs,
  planePublish,
} from "../server/src/plane";

const ddl = await Bun.file(
  new URL("../drizzle-plane/0001_shell_prefs.sql", import.meta.url),
).text();
const url = process.env.DATABEND_HTTP_URL ?? "http://127.0.0.1:8000";
const user = process.env.DATABEND_USER ?? "root";
const pass = process.env.DATABEND_PASSWORD ?? "";
let databendLive = false;
for (const stmt of ddl
  .split("\n")
  .filter((l) => !l.trim().startsWith("--"))
  .join("\n")
  .split(";")
  .map((x) => x.trim())
  .filter(Boolean)) {
  try {
    const res = await fetch(`${url}/v1/query`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization:
          "Basic " + Buffer.from(`${user}:${pass}`).toString("base64"),
      },
      body: JSON.stringify({ sql: stmt, pagination: { wait_time_secs: 10 } }),
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const body = (await res.json()) as { state?: string; error?: unknown };
    if (body.error || (body.state && body.state !== "Succeeded"))
      throw new Error(
        `DDL failed: ${JSON.stringify(body.error ?? body.state)}`,
      );
    databendLive = true;
  } catch (e) {
    console.log(`DATABEND DOWN: ${e instanceof Error ? e.message : String(e)}`);
    break;
  }
}
if (databendLive) {
  const w = await planeSaveShellPrefs("smoke", {
    navWidth: 232,
    navCollapsed: false,
    lastView: "programmes",
  });
  console.log("bendsql write:", JSON.stringify(w));
  const r = await planeGetShellPrefs("smoke");
  console.log("bendsql read:", JSON.stringify(r));
  if (w.plane !== "live" || r.plane !== "live" || r.value?.navWidth !== 232)
    process.exit(1);
} else {
  process.exit(1);
}
const pub = await planePublish("harness.events.console.shell.session.started", {
  actor: "smoke",
  at: new Date().toISOString(),
});
console.log("jetstream publish:", JSON.stringify(pub));
if (pub.plane !== "live") process.exit(1);
console.log("PLANE SMOKE PASS");
