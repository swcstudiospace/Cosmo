// Authorization and write-safety tests for the action handlers, run against
// an in-memory SQLite database built from the real migrations.
import { Database } from "bun:sqlite";
import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import type { Ctx } from "@hatch/space-sdk";
import { drizzle } from "drizzle-orm/bun-sqlite";
import { Actions } from "./actions";

type Viewer = Ctx["viewer"];
type Handler = (ctx: Ctx, args: unknown) => Promise<unknown>;

const call = <R = unknown>(
  name: keyof typeof Actions,
  ctx: Ctx,
  args: unknown = {},
) => (Actions[name].handler as unknown as Handler)(ctx, args) as Promise<R>;

const local = {
  source: "local",
  authenticated: true,
  spaceSlug: "agent-tasks",
} as const;
const owner: Viewer = {
  ...local,
  userId: "o",
  ownerUserId: "o",
  isOwner: true,
};
const delegate: Viewer = {
  ...local,
  userId: "o",
  ownerUserId: "o",
  isOwner: true,
  delegate: "agent",
};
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
  for (const file of readdirSync(migrations)
    .filter((f) => f.endsWith(".sql"))
    .sort()) {
    sqlite.exec(readFileSync(new URL(file, migrations), "utf8"));
  }
  const db = Object.assign(drizzle(sqlite), {
    // bun-sqlite has no batch(); the Space runtime's is one transaction. The shim
    // models that contract: atomicity in the runtime itself is batch()'s promise,
    // which no unit test can observe.
    batch: async (statements: PromiseLike<unknown>[]) => {
      sqlite.run("BEGIN");
      try {
        const results: unknown[] = [];
        for (const statement of statements) results.push(await statement);
        sqlite.run("COMMIT");
        return results;
      } catch (e) {
        sqlite.run("ROLLBACK");
        throw e;
      }
    },
  });
  const as = (viewer: Viewer) =>
    ({ viewer, db: () => db, invalidateQueries: () => {} }) as unknown as Ctx;
  const counts = {
    tasks: sqlite.query("SELECT COUNT(*) AS n FROM tasks"),
    waves: sqlite.query("SELECT COUNT(*) AS n FROM waves"),
    decisions: sqlite.query("SELECT COUNT(*) AS n FROM decisions"),
    notes: sqlite.query(
      "SELECT COUNT(*) AS n FROM thread_entries WHERE kind = 'note'",
    ),
  };
  const count = (what: keyof typeof counts) =>
    (counts[what].get() as { n: number }).n;
  return { sqlite, as, count };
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
        await expect(call(name, ctx)).rejects.toThrow(
          `${name} requires the owner`,
        );
      }
    }
  });

  test("the owner and the owner's delegate can still write and read", async () => {
    const { as, count } = space();
    for (const viewer of [owner, delegate]) {
      const { id } = await newTask(as(viewer));
      await call("addWave", as(viewer), {
        taskId: id,
        title: "More",
        detail: "",
      });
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
    const page = JSON.stringify(
      await call("getStatusPage", as(peer), { taskId: id }),
    );
    for (const secret of secrets) expect(page).not.toContain(secret);
  });

  test("hides bearer values behind a key name and passwords in prose", async () => {
    const { as } = space();
    const { id } = await newTask(
      as(owner),
      "api_key: Bearer tok-fff, password is pw-7ggg",
    );
    const page = JSON.stringify(
      await call("getStatusPage", as(peer), { taskId: id }),
    );
    expect(page).not.toContain("tok-fff");
    expect(page).not.toContain("pw-7ggg");
  });

  test("redacts the subscription's label and task title", async () => {
    const { as } = space();
    const { id } = await newTask(as(owner), "password=hunter2");
    const { subscription } = await call<{ subscription: { id: number } }>(
      "subscribe",
      as(owner),
      {
        taskId: id,
        subscriber: "token=tok-sub",
        events: ["blocks"],
      },
    );
    const feed = JSON.stringify(
      await call("getSubscriptionFeed", as(peer), {
        subscriptionId: subscription.id,
      }),
    );
    expect(feed).not.toContain("hunter2");
    expect(feed).not.toContain("tok-sub");
  });

  test("redacts a block note before truncating it", async () => {
    const { as } = space();
    const { id } = await newTask(as(owner));
    await call("setTaskStatus", as(owner), {
      taskId: id,
      status: "blocked",
      note: `${"x".repeat(180)} https://admin:SuperSecretPassword123456@db.internal/x`,
    });
    const page = JSON.stringify(
      await call("getStatusPage", as(peer), { taskId: id }),
    );
    expect(page).not.toContain("SuperSecret");
  });
});

describe("write safety", () => {
  test("resolveApproval refuses a label that is not one of the options", async () => {
    const { as, count } = space();
    const { id } = await newTask(as(owner));
    const { approvalId } = await call<{ approvalId: number }>(
      "raiseApproval",
      as(owner),
      {
        taskId: id,
        question: "Ship?",
        options: [{ label: "Yes", consequence: "ships" }],
        context: "",
      },
    );
    await expect(
      call("resolveApproval", as(owner), {
        approvalId,
        chosenOptionLabel: "Maybe",
      }),
    ).rejects.toThrow("matches none of the options");
    expect(count("decisions")).toBe(0);
  });

  test("concurrent runConsumers writes each rule note once", async () => {
    const { as, count } = space();
    await call("createConsumerRule", as(owner), {
      name: "r",
      eventTypePattern: "task.created",
    });
    await newTask(as(owner));
    await Promise.all([
      call("runConsumers", as(owner)),
      call("runConsumers", as(owner)),
    ]);
    expect(count("notes")).toBe(1);
  });

  test("a rule note that fails to insert leaves the cursor for the next run", async () => {
    const { as, sqlite, count } = space();
    await call("createConsumerRule", as(owner), {
      name: "r",
      eventTypePattern: "task.created",
    });
    await newTask(as(owner));
    await newTask(as(owner));
    sqlite.exec(
      "CREATE TRIGGER boom BEFORE INSERT ON thread_entries WHEN NEW.kind = 'note' BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    await expect(call("runConsumers", as(owner))).rejects.toThrow();
    expect(sqlite.query("SELECT cursor FROM consumer_rules").get()).toEqual({
      cursor: 0,
    });

    sqlite.exec("DROP TRIGGER boom");
    await call("runConsumers", as(owner));
    expect(count("notes")).toBe(2);
  });

  test("another writer's identical entry does not pass for the rule note", async () => {
    const { as, count } = space();
    await call("createConsumerRule", as(owner), {
      name: "r",
      eventTypePattern: "task.created",
    });
    await newTask(as(owner));
    const db = as(owner).db() as unknown as {
      batch: (statements: PromiseLike<unknown>[]) => Promise<unknown[]>;
    };
    const batch = db.batch;
    db.batch = async (statements) => {
      db.batch = batch;
      // The note's own insert, committed first by someone else: same id, time
      // and body, so this batch's insert then writes nothing.
      await statements[0];
      return batch(statements);
    };
    await call("runConsumers", as(owner));
    expect(count("notes")).toBe(2);
  });

  test("a rule note on a chained task extends the audit chain", async () => {
    const { as, count } = space();
    const { id } = await newTask(as(owner));
    await call("initChain", as(owner), { taskId: id });
    await call("createConsumerRule", as(owner), {
      name: "r",
      eventTypePattern: "task.created",
    });
    await call("runConsumers", as(owner));
    expect(count("notes")).toBe(1);
    expect(await call("verifyChain", as(owner), { taskId: id })).toMatchObject({
      ok: true,
    });
  });

  test("a rule note that cannot be chained is not written and is retried", async () => {
    const { as, sqlite, count } = space();
    const { id } = await newTask(as(owner));
    await call("initChain", as(owner), { taskId: id });
    await call("createConsumerRule", as(owner), {
      name: "r",
      eventTypePattern: "task.created",
    });
    sqlite.exec(
      "CREATE TRIGGER boom BEFORE UPDATE OF chain_head_hash ON tasks BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    await expect(call("runConsumers", as(owner))).rejects.toThrow();
    expect(count("notes")).toBe(0);
    expect(sqlite.query("SELECT cursor FROM consumer_rules").get()).toEqual({
      cursor: 0,
    });

    sqlite.exec("DROP TRIGGER boom");
    await call("runConsumers", as(owner));
    expect(count("notes")).toBe(1);
    expect(await call("verifyChain", as(owner), { taskId: id })).toMatchObject({
      ok: true,
    });
  });

  test("a failed restore leaves no half-restored tasks and can be rerun", async () => {
    const { as, sqlite, count } = space();
    await newTask(as(owner));
    const { backup } = await call<{ backup: { id: number } }>(
      "backupSpaceData",
      as(owner),
      {
        name: "b",
      },
    );
    sqlite.exec(
      "DELETE FROM tasks; DELETE FROM waves; DELETE FROM thread_entries;",
    );
    sqlite.exec(
      "CREATE TRIGGER boom BEFORE INSERT ON waves BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    await expect(
      call("restoreBackup", as(owner), { backupId: backup.id }),
    ).rejects.toThrow();
    expect(count("tasks")).toBe(0);

    sqlite.exec("DROP TRIGGER boom");
    await call("restoreBackup", as(owner), { backupId: backup.id });
    expect([count("tasks"), count("waves")]).toEqual([1, 1]);
  });
});

describe("lane-action intent envelope (Wave 5, Space task 54)", () => {
  type Envelope = {
    owner: string;
    deadline: string;
    state: string;
    collectedBy: string | null;
    collectedAt: string | null;
    overdue: boolean;
  };
  type EntryRow = { id: number; kind: string; laneEnvelope: Envelope | null };
  type TaskDetail = { entries: EntryRow[] };

  test("dispatch stamps an envelope; collect closes it exactly once", async () => {
    const { as } = space();
    const ctx = as(owner);
    const { id } = await newTask(ctx);
    const dispatched = await call<{
      entryId: number;
      effect: string;
      envelope: Envelope;
    }>("dispatchLaneAction", ctx, {
      taskId: id,
      actionType: "nudge",
      note: "check the thing",
    });
    expect(dispatched.envelope.state).toBe("pending");
    expect(dispatched.envelope.owner).toBe("owning lane");
    expect(dispatched.envelope.collectedBy).toBeNull();
    const untilDeadline =
      new Date(dispatched.envelope.deadline).getTime() - Date.now();
    expect(untilDeadline).toBeGreaterThan(50 * 60 * 1000);
    expect(untilDeadline).toBeLessThanOrEqual(60 * 60 * 1000 + 5000);

    const before = await call<TaskDetail>("getTask", ctx, { taskId: id });
    const entry = before.entries.find((e) => e.id === dispatched.entryId);
    expect(entry?.kind).toBe("lane_action");
    expect(entry?.laneEnvelope?.state).toBe("pending");

    const collected = await call<{
      entryId: number;
      state: string;
      collectedBy: string;
    }>("collectLaneAction", ctx, {
      entryId: dispatched.entryId,
      collectedBy: "lane seat test",
      outcome: "collected",
    });
    expect(collected.state).toBe("collected");
    expect(collected.collectedBy).toBe("lane seat test");

    const after = await call<TaskDetail>("getTask", ctx, { taskId: id });
    const closed = after.entries.find((e) => e.id === dispatched.entryId);
    expect(closed?.laneEnvelope?.state).toBe("collected");
    expect(closed?.laneEnvelope?.collectedBy).toBe("lane seat test");
    expect(closed?.laneEnvelope?.collectedAt).not.toBeNull();

    await expect(
      call("collectLaneAction", ctx, {
        entryId: dispatched.entryId,
        collectedBy: "someone else",
      }),
    ).rejects.toThrow("already collected");
  });

  test("an uncollected envelope past its deadline reads overdue", async () => {
    const { as, sqlite } = space();
    const ctx = as(owner);
    const { id } = await newTask(ctx);
    const dispatched = await call<{ entryId: number }>(
      "dispatchLaneAction",
      ctx,
      { taskId: id, actionType: "nudge" },
    );
    sqlite
      .query("UPDATE lane_action_envelopes SET deadline = ? WHERE entry_id = ?")
      .run(Date.now() - 60_000, dispatched.entryId);
    const detail = await call<TaskDetail>("getTask", ctx, { taskId: id });
    const entry = detail.entries.find((e) => e.id === dispatched.entryId);
    expect(entry?.laneEnvelope?.state).toBe("pending");
    expect(entry?.laneEnvelope?.overdue).toBe(true);
  });

  test("collect refuses an entry that carries no envelope", async () => {
    const { as } = space();
    const ctx = as(owner);
    const { id } = await newTask(ctx);
    const detail = await call<TaskDetail>("getTask", ctx, { taskId: id });
    const first = detail.entries[0];
    expect(first).toBeDefined();
    await expect(
      call("collectLaneAction", ctx, {
        entryId: first!.id,
        collectedBy: "lane seat test",
      }),
    ).rejects.toThrow("no lane-action envelope");
  });
});
