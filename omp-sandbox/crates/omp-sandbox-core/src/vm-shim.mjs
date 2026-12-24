// vm-shim.mjs — the ONE wrapped-library seam left after the Rust port (see vm.rs for the full
// boundary decision). vm.ts wrapped the TypeScript-only @rivet-dev/agentos-* libraries; they have
// no Rust/native equivalent, so this single small Node shim hosts them and the Rust core drives it
// over newline-JSON on stdio. Everything else in the core is Rust.
//
// Protocol (one JSON object per line):
//   in : {"id":n,"op":"boot","baseUrl","token","sandboxRoot"}
//        {"id":n,"op":"write_file_text","path","data"} | {"id":n,"op":"write_file","path","data_b64"}
//        {"id":n,"op":"mkdir","path"} | {"id":n,"op":"readdir","path"}
//        {"id":n,"op":"exec","command"} | {"id":n,"op":"dispose"}
//   out: {"id":n,"ok":true,"result":...} | {"id":n,"ok":false,"error":"..."}
import { createInterface } from "node:readline";
import { AgentOs, createSandboxHostFunctions } from "@rivet-dev/agentos-core";
import { SandboxAgent } from "sandbox-agent";

export const SANDBOX_MOUNT = "/mnt/sandbox";
let vm = null;

async function handle(req) {
  switch (req.op) {
    case "boot": {
      const client = await SandboxAgent.connect({ baseUrl: req.baseUrl, token: req.token });
      const t0 = Date.now();
      vm = await AgentOs.create({
        permissions: { fs: "allow", network: "allow", childProcess: "allow", env: "allow", hostFunction: "allow" },
        sandbox: { client, sandboxRoot: req.sandboxRoot, mountPath: SANDBOX_MOUNT, dispose: true },
        // Workaround (agentOS 0.4.3): AgentOs.create() derives the guest shim commands from
        // options.hostFunctions *before* resolveSandboxOptions() injects the `sandbox` collection,
        // so `agentos-sandbox` is otherwise "command not found". Passing it explicitly fixes that.
        hostFunctions: { sandbox: createSandboxHostFunctions({ client, sandboxRoot: req.sandboxRoot }) },
      });
      return { bootMs: Date.now() - t0 };
    }
    case "write_file_text":
      await vm.filesystem.writeFile(req.path, req.data);
      return {};
    case "write_file":
      await vm.filesystem.writeFile(req.path, new Uint8Array(Buffer.from(req.data_b64, "base64")));
      return {};
    case "mkdir":
      await vm.filesystem.mkdir(req.path, { recursive: true });
      return {};
    case "readdir": {
      const entries = await vm.filesystem.readdir(req.path);
      return entries.map((e) => (typeof e === "string" ? e : e.name)).slice(0, 20);
    }
    case "exec": {
      const r = await vm.process.exec(req.command, { output: { capture: "all" } });
      return { exitCode: r.exitCode, stdout: String(r.stdout ?? ""), stderr: String(r.stderr ?? "") };
    }
    case "dispose":
      await vm?.dispose();
      vm = null;
      return {};
    default:
      throw new Error(`unknown vm-shim op ${req.op}`);
  }
}

const out = (o) => process.stdout.write(JSON.stringify(o) + "\n");
createInterface({ input: process.stdin }).on("line", async (line) => {
  if (!line.trim()) return;
  let req;
  try { req = JSON.parse(line); } catch { return; }
  try { out({ id: req.id, ok: true, result: await handle(req) }); }
  catch (e) { out({ id: req.id, ok: false, error: String(e?.message ?? e) }); }
  if (req.op === "dispose") process.exit(0);
});
