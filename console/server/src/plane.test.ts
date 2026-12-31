// Data-plane client tests: SQL literal escaping and JetStream publish
// acknowledgement, against stubs (no Databend or NATS needed).
import { afterEach, describe, expect, test } from "bun:test";
import { createServer, type AddressInfo, type Socket } from "node:net";
import { planePublish, planeSaveShellPrefs } from "./plane";

const realFetch = globalThis.fetch;
const realNatsUrl = process.env.NATS_URL;
let server: ReturnType<typeof createServer> | undefined;

afterEach(() => {
  globalThis.fetch = realFetch;
  if (realNatsUrl === undefined) delete process.env.NATS_URL;
  else process.env.NATS_URL = realNatsUrl;
  server?.close();
  server = undefined;
});

// A NATS server that answers PING, and hands each PUB's reply subject to
// onPublish.
async function fakeNats(onPublish: (socket: Socket, reply: string) => void) {
  server = createServer((socket) => {
    socket.write("INFO {}\r\n");
    socket.on("data", (chunk) => {
      const text = chunk.toString();
      if (text.includes("PING\r\n")) socket.write("PONG\r\n");
      const pub = /PUB \S+ (\S+) \d+\r\n/.exec(text);
      if (pub?.[1]) onPublish(socket, pub[1]);
    });
  });
  await new Promise<void>((resolve) => server!.listen(0, "127.0.0.1", resolve));
  process.env.NATS_URL = `nats://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

const answer = (body: string) => (socket: Socket, reply: string) => {
  socket.write(`MSG ${reply} 1 ${Buffer.byteLength(body)}\r\n${body}\r\n`);
};

describe("planePublish", () => {
  test("is live only on a JetStream PubAck", async () => {
    await fakeNats(answer('{"stream":"HARNESS","seq":1}'));
    expect(await planePublish("harness.events.x", {})).toEqual({
      plane: "live",
      value: true,
    });
  });

  test("is down when JetStream refuses the message", async () => {
    await fakeNats(answer('{"error":{"code":503,"description":"no stream"}}'));
    expect((await planePublish("harness.events.x", {})).plane).toBe("down");
  });

  test.each<[string, (reply: string) => string]>([
    ["another subject", () => "MSG other.subject 1"],
    ["another subscription", (reply) => `MSG ${reply} 2`],
  ])("is down on a PubAck for %s", async (_name, head) => {
    const body = '{"stream":"HARNESS","seq":1}';
    await fakeNats((socket, reply) => {
      socket.write(`${head(reply)} ${body.length}\r\n${body}\r\n`);
    });
    expect((await planePublish("harness.events.x", {})).plane).toBe("down");
  });

  test("is down when another stream acknowledges", async () => {
    await fakeNats(answer('{"stream":"OTHER","seq":1}'));
    expect((await planePublish("harness.events.x", {})).plane).toBe("down");
  });

  test("settles as down when the server closes without acknowledging", async () => {
    await fakeNats((socket) => socket.end());
    expect((await planePublish("harness.events.x", {})).plane).toBe("down");
  });
});

describe("SQL literals", () => {
  test("a backslash cannot terminate the string literal", async () => {
    const statements: string[] = [];
    globalThis.fetch = (async (_url: unknown, init?: RequestInit) => {
      const { sql } = JSON.parse(String(init?.body)) as { sql: string };
      statements.push(sql);
      // Fail the INSERT so the test stops before the publish.
      return new Response("{}", {
        status: sql.startsWith("INSERT") ? 500 : 200,
      });
    }) as unknown as typeof fetch;
    await planeSaveShellPrefs("owner", {
      navWidth: 200,
      navCollapsed: false,
      lastView: "\\'),(1",
    });
    expect(statements[1]).toContain("'\\\\''),(1'");
  });
});
