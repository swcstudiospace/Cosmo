// Authorization and write-safety tests for the action handlers, run against
// an in-memory SQLite database built from the real migrations.
import { Database } from "bun:sqlite";
import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import type { Ctx } from "@hatch/space-sdk";
import { drizzle } from "drizzle-orm/bun-sqlite";
import { Actions } from "./actions";
import * as schema from "./schema";

type Viewer = Ctx["viewer"];
type Handler = (ctx: Ctx, args: unknown) => Promise<unknown>;

const call = <R = unknown>(name: keyof typeof Actions, ctx: Ctx, args: unknown = {}) =>
  (Actions[name].handler as unknown as Handler)(ctx, args) as Promise<R>;

const local = { source: "local", authenticated: true, spaceSlug: "agent-tasks" } as const;
const owner: Viewer = { ...local, userId: "o", ownerUserId: "o", isOwner: true };
const delegate: Viewer = { ...local, userId: "o", ownerUserId: "o", isOwner: true, delegate: "agent" };
const peer: Viewer = {
  source: "peer",
  authenticated: true,
  spaceSlug: "agent-tasks",
  museId: "p",
  role: "edit",
  isOwner: false,
};

function space() {
  const sqlite = new Database(":memory:");
  const migrations = new URL("../../drizzle/", import.meta.url);
  for (const file of readdirSync(migrations).filter((f) => f.endsWith(".sql")).sort()) {
    sqlite.exec(readFileSync(new URL(file, migrations), "utf8"));
  }
  const db = Object.assign(drizzle(sqlite), {
    // bun-sqlite has no batch(); the Space runtime's is one transaction. The shim
    // models that contract: atomicity in the runtime itself is batch()'s promise,
    // which no unit test can observe.
    batch: async (statements: PromiseLike<unknown>[]) => {
      sqlite.run("BEGIN");
      try {
        for (const statement of statements) await statement;
        sqlite.run("COMMIT");
      } catch (e) {
        sqlite.run("ROLLBACK");
        throw e;
      }
    },
  });
  const as = (viewer: Viewer) =>
    ({ viewer, db: () => db, invalidateQueries: () => {} }) as unknown as Ctx;
  const count = (table: string) =>
    (sqlite.query(`SELECT COUNT(*) AS n FROM ${table}`).get() as { n: number }).n;
  return { sqlite, db, as, count };
}

const newTask = (ctx: Ctx, title = "Task") =>
  call<{ id: number }>("createTask", ctx, {
    title,
    prompt: "Do the thing",
    waves: [{ title: "Wave", detail: "", status: "running" }],
  });

describe("default-deny authorization", () => {
  // Written out on purpose: importing PEER_READABLE would make this test agree
  // with any widening of it, so opening another action must edit both.
  const peerReadable = new Set([
    "getStatusPage",
    "getSubscriptionFeed",
    "getApiSurface",
    "getEventSchema",
    "getVendoredRegistries",
    "getBridgeStatus",
  ]);

  test("every other action refuses peers and unverified callers before touching data", async () => {
    for (const viewer of [peer, undefined]) {
      const ctx = {
        viewer,
        db: () => {
          throw new Error("database touched");
        },
      } as unknown as Ctx;
      for (const name of Object.keys(Actions) as (keyof typeof Actions)[]) {
        if (peerReadable.has(name)) continue;
        await expect(call(name, ctx)).rejects.toThrow(`${name} requires the owner`);
      }
    }
  });

  test("the owner and the owner's delegate can still write and read", async () => {
    const { as, count } = space();
    for (const viewer of [owner, delegate]) {
      const { id } = await newTask(as(viewer));
      await call("addWave", as(viewer), { taskId: id, title: "More", detail: "" });
      await call("getTask", as(viewer), { taskId: id });
    }
    expect(count("tasks")).toBe(2);
  });
});

describe("redaction on peer-readable views", () => {
  test("hides prefixed and quoted secrets", async () => {
    const { as } = space();
    const secrets = ["tok-aaa", "pw-bbb", "key-ccc", "sec-ddd", "tok-eee"];
    const { id } = await newTask(
      as(owner),
      `NATS_TOKEN=${secrets[0]} DATABEND_PASSWORD=${secrets[1]} OPENAI_API_KEY=${secrets[2]} client_secret=${secrets[3]} {"token": "${secrets[4]}"}`,
    );
    const page = JSON.stringify(await call("getStatusPage", as(peer), { taskId: id }));
    for (const secret of secrets) expect(page).not.toContain(secret);
  });

  test("hides bearer values behind a key name and passwords in prose", async () => {
    const { as } = space();
    const { id } = await newTask(as(owner), "api_key: Bearer tok-fff, password is pw-ggg");
    const page = JSON.stringify(await call("getStatusPage", as(peer), { taskId: id }));
    expect(page).not.toContain("tok-fff");
    expect(page).not.toContain("pw-ggg");
  });

  test("redacts a block note before truncating it", async () => {
    const { as } = space();
    const { id } = await newTask(as(owner));
    await call("setTaskStatus", as(owner), {
      taskId: id,
      status: "blocked",
      note: `${"x".repeat(180)} https://admin:SuperSecretPassword123456@db.internal/x`,
    });
    const page = JSON.stringify(await call("getStatusPage", as(peer), { taskId: id }));
    expect(page).not.toContain("SuperSecret");
  });
});

describe("write safety", () => {
  test("resolveApproval refuses a label that is not one of the options", async () => {
    const { as, count } = space();
    const { id } = await newTask(as(owner));
    const { approvalId } = await call<{ approvalId: number }>("raiseApproval", as(owner), {
      taskId: id,
      question: "Ship?",
      options: [{ label: "Yes", consequence: "ships" }],
      context: "",
    });
    await expect(
      call("resolveApproval", as(owner), { approvalId, chosenOptionLabel: "Maybe" }),
    ).rejects.toThrow("matches none of the options");
    expect(count("decisions")).toBe(0);
  });

  test("concurrent runConsumers writes each rule note once", async () => {
    const { as, sqlite } = space();
    await call("createConsumerRule", as(owner), { name: "r", eventTypePattern: "task.created" });
    await newTask(as(owner));
    await Promise.all([
      call("runConsumers", as(owner)),
      call("runConsumers", as(owner)),
    ]);
    const notes = sqlite.query("SELECT COUNT(*) AS n FROM thread_entries WHERE kind = 'note'").get();
    expect(notes).toEqual({ n: 1 });
  });

  test("a rule note that fails while another run is active is not lost", async () => {
    const { as, db, sqlite } = space();
    await call("createConsumerRule", as(owner), { name: "r", eventTypePattern: "task.created" });
    await newTask(as(owner));
    await newTask(as(owner));
    // The first note insert fails, but only after a second run has started.
    const insert = db.insert.bind(db);
    const reached = Promise.withResolvers<void>();
    db.insert = ((table: Parameters<typeof insert>[0]) => {
      // runConsumers also inserts its seeded consumer rows.
      if (table !== schema.threadEntries) return insert(table);
      db.insert = insert;
      return {
        values: () => ({
          returning: async () => {
            reached.resolve();
            await Bun.sleep(20);
            throw new Error("boom");
          },
        }),
      };
    }) as unknown as typeof insert;
    const first = call("runConsumers", as(owner));
    await reached.promise;
    await Promise.all([
      expect(first).rejects.toThrow("boom"),
      call("runConsumers", as(owner)),
    ]);
    await call("runConsumers", as(owner));
    const notes = sqlite.query("SELECT COUNT(*) AS n FROM thread_entries WHERE kind = 'note'").get();
    expect(notes).toEqual({ n: 2 });
  });

  test("a failed restore leaves no half-restored tasks and can be rerun", async () => {
    const { as, sqlite, count } = space();
    await newTask(as(owner));
    const { backup } = await call<{ backup: { id: number } }>("backupSpaceData", as(owner), {
      name: "b",
    });
    sqlite.exec("DELETE FROM tasks; DELETE FROM waves; DELETE FROM thread_entries;");
    sqlite.exec(
      "CREATE TRIGGER boom BEFORE INSERT ON waves BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    await expect(call("restoreBackup", as(owner), { backupId: backup.id })).rejects.toThrow();
    expect(count("tasks")).toBe(0);

    sqlite.exec("DROP TRIGGER boom");
    await call("restoreBackup", as(owner), { backupId: backup.id });
    expect([count("tasks"), count("waves")]).toEqual([1, 1]);
  });
});
