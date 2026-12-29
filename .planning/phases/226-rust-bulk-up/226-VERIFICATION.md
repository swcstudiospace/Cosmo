# Phase 226 verification (226.4)

Requirement BULK-03. **Not complete:** 226.4.3 (release and checklist run) is owner-gated and has not run, so nothing here verifies a release.

## Tree under test

2026-12-28, 22:47–22:49 UTC: branch `feat/reported-w2-state-writes`, HEAD `56642e77`, plus the uncommitted v26 changes. The working tree also held another session's uncommitted tool re-port files (`state_writes.ex`, `connections/{substrate,ultrathink}.ex`, `kept_tools.ex`), so the scratch host compiled them too. This is not a merged commit. 226.4.1 asks for one, so it stays open until the checks run there.

## 226.4.1 Pre-release verification

| Check | Result | Exit |
|---|---|---|
| `bash -n cosmo_host/deploy/release.sh` | syntax ok | 0 |
| Scratch host (below) | passed | 0 (after SIGTERM) |
| `mix test` | not run in this pass (orchestrator) | |
| `cargo test` for cosmo_native, cosmo_kernel, cosmo_executor, cosmo_redact | not run in this pass (orchestrator) | |
| Release build of `cosmo_turn_port` and `cosmo_verify_port` with `--target-dir` under /tmp | not run in this pass. The orchestrator's gate script built both with `--target-dir native/cosmo_kernel/target` (the form `release.sh` uses) | 0, 0 |

### Gate failures in the orchestrator's log (22:44 UTC), both run by CI

- `mix sobelow --threshold medium --skip --exit medium`: exit 1. `.sobelow-skips` pins the finding at `config/config.exs:43`; the added `CosmoHost.Agent.Redact` line moved `password_path` to line 44. Fix: move the new `config` line below `password_path`, or mark the skip again.
- `mix dialyzer`: exit 2, four warnings in v26 files. The `Board.Logic.liveness/5` spec types the task as the closed map `%{sla_limit_minutes: ...}` while `board.ex:200` passes the whole task; add `optional(atom()) => any()`. The two warnings in `board_detail_live.ex` follow from it. `usage/0` in `board.latency.ex` needs a `no_return()` spec.

### Scratch host

Differences from the plan's launch:

- The scratch directory was `/data/administrator/scratch/cosmo-v26/scratch-host-226` (mode 700, tokens mode 600), not under /tmp.
- `TMPDIR` pointed inside it.
- `boot.exs` also redirects `:desk_root` (the desk store defaults to `cosmo_host/desk_state`) and halts before starting unless ledger, flow, reconciler and connections are off and the operator token is the scratch one.

`:cosmo_host` is already loaded when the script runs, so `Application.put_env` survives `ensure_all_started`.

```sh
cd cosmo_host && source /data/dev/env.sh
S=/data/administrator/scratch/cosmo-v26/scratch-host-226
TMPDIR=$S/tmp env -u OMEGA_DATABEND_URL -u OMEGA_DATABEND_PASSWORD_PATH -u COSMO_AGENT_WORKSPACE \
  -u COSMO_GUESTS_ENV -u COSMO_CONNECTOR_ALLOW OMEGA_FORGE_ROOT=$S/forge PHX_SERVER=true PORT=4747 \
  mix run --no-start --no-halt $S/boot.exs
# fixture (3 tasks, 4 waves, 4 entries), made before the launch
mix run --no-start -e "Code.require_file(\"test/support/board_fixture.ex\"); File.write!(\"$S/export.json\", Jason.encode!(CosmoHost.BoardFixture.payload()))"
```

| Request | Result |
|---|---|
| Boot | ready; `ledger=false connections=false board_ledger=false canonical=space`, memory journal and graph |
| `GET /health` | 200, `"status":"ok"`, `"native":"loaded"` |
| `GET /ready` | 200, `"ready":true`; ledger, nats_flow, connections `disabled`; agent_supervisor `ok` |
| `GET /tools`, no credentials | 401 |
| `GET /console/board`, no credentials | 401, `www-authenticate: Basic realm="cosmo"` |
| `GET /console/board`, wrong password | 401 |
| `GET /connector/tools`, no token | 401 |
| Connector token on `/tools`; operator token on `/connector/tools` | 401, 401 |
| Operator token on `/tools` | 200 |
| `POST /connector/board/tasks` without `board_write` | 403 |
| `POST /connector/board/mirror` without token | 401 |
| Agent session: create, input, read | 201, 202; assistant `ok`, `turn_end` `text_response`, state `idle` |
| Mirror POST of the fixture | 200; 3 tasks, 4 waves, 4 entries inserted |
| Same POST again | 200; all unchanged, nothing inserted, updated or deleted |
| `GET /console/board`, operator | 200; #1 blocked, #2 done, #3 waiting; `Last mirrored 2026-12-28T22:48:18.719Z (0m ago)`; no "Board unavailable" |
| `GET /console/board/1`, operator | 200; `Chain verified (2 entries)` |
| `parity_check.md` import step 4 on the fixture (memory store, ledger forced off) | tasks export=3 board=3, no `MISMATCH`, chain task 1 `true`; exit 0 |

The only warnings in the host log were two `board flow: publish of continuum.board.mirror.imported failed: :flow_unavailable` (NATS is disabled). Neither token appears in the log or the saved pages. No file under `~/.omega-host`, `~/.omega-forge` or `~/.omega-bridge` changed during the run. The host was stopped with SIGTERM, the port closed, and the scratch directory removed.

Not covered: the board on the plane (including creating `board_mirror` on the live database), NATS live updates, the connections and a real model provider. The post-release run covers them.

`boot.exs`, for the rerun on the merged commit (create `connector-token` and `operator-token` in `scratch` with `umask 077` first):

```elixir
scratch = "/data/administrator/scratch/cosmo-v26/scratch-host-226"

for key <- [CosmoHost.Continuum.Ledger, CosmoHost.Continuum.Flow,
            CosmoHost.Continuum.Reconciler, CosmoHost.Connections] do
  current = Application.get_env(:cosmo_host, key, [])
  Application.put_env(:cosmo_host, key, Keyword.merge(current, enabled: false))
end

for {key, value} <- [
      agent_provider: CosmoHost.Agent.Provider.Scripted,
      agent_journal: CosmoHost.Agent.Journal.Memory,
      agent_graph: CosmoHost.Agent.Graph.Memory,
      agent_journal_dir: Path.join(scratch, "journal"),
      agent_recover_every_ms: 0,
      agent_learning: false,
      agent_verify: false,
      desk_root: Path.join(scratch, "desk")
    ],
    do: Application.put_env(:cosmo_host, key, value)

Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
  token_path: Path.join(scratch, "connector-token"), allow_tools: ["board_mirror"])
Application.put_env(:cosmo_host, CosmoHost.OperatorSurface,
  token_path: Path.join(scratch, "operator-token"))

safe? = fn ->
  Application.spec(:cosmo_host, :vsn) != nil and
    not CosmoHost.Continuum.Ledger.enabled?() and
    not CosmoHost.Connections.enabled?() and
    Application.get_env(:cosmo_host, CosmoHost.Continuum.Flow)[:enabled] == false and
    Application.get_env(:cosmo_host, CosmoHost.Continuum.Reconciler)[:enabled] == false and
    CosmoHostWeb.Plugs.OperatorAuth.token_path() == Path.join(scratch, "operator-token")
end

safe?.() || System.halt(3)
{:ok, _} = Application.ensure_all_started(:cosmo_host)
safe?.() || System.halt(3)

reply = {:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}
{:ok, _} = CosmoHost.Agent.Provider.Scripted.start_link(List.duplicate(reply, 5))
IO.puts("SCRATCH-HOST READY")
```

## 226.4.2 Post-release checklist

Preconditions (owner):

- 226-01..03 merged with green gates (the two failures above fixed).
- 228.1 model bridge serving: `curl -sS http://127.0.0.1:18743/health` answers `"health": "READY"`. On 2026-12-28 `harness-kanbanos-bridge` is inactive, so a turn would end `provider_failed`.
- For the mirror: `board_mirror` added to `COSMO_CONNECTOR_ALLOW` in `/data/dev/env.sh`. It is absent today, so the POST answers 403. The unit sources `env.sh`, which overrides `~/.omega-host/env`. The grant can delete every mirrored row; leave `board_write` out.

Run on Texas, in one shell. `EXPORT` is an `exportSpaceData` response saved outside the repo (DP3 consent).

```sh
H=http://127.0.0.1:4000
export EXPORT=$HOME/export.json
op()   { printf 'Authorization: Bearer %s' "$(cat ~/.omega-host/operator-token)"; }
conn() { printf 'Authorization: Bearer %s' "$(cat ~/.omega-host/connector-token)"; }
```

1. Rollback target, then release (restarts `cosmo-host`; rolls back by itself if `/health` fails):

   ```sh
   prev=$(readlink -f /data/opt/cosmo-host/current); echo "$prev"
   cd ~/src/repos/Cosmo && cosmo_host/deploy/release.sh main
   ```

2. Released SHA (the two must match):

   ```sh
   git -C /data/opt/cosmo-host/current rev-parse HEAD
   gh api repos/swcstudiospace/Cosmo/commits/main --jq .sha
   ```

3. `/health` and `/ready` (200 each; `"native":"loaded"`; `"ready":true` with ledger, nats_flow and connections `ok`):

   ```sh
   curl -sS -w '\n%{http_code}\n' $H/health
   curl -sS -w '\n%{http_code}\n' $H/ready
   ```

4. The three refusals (401 each; 404 means the token file is missing):

   ```sh
   for p in /tools /console/board /connector/tools; do curl -sS -o /dev/null -w "$p %{http_code}\n" $H$p; done
   ```

5. One agent turn with a provider reply (pass: an `assistant` entry, and `turn_end.reason` is `text_response`):

   ```sh
   ID=$(curl -sS -H @<(op) -H 'Content-Type: application/json' -d '{"title":"release check"}' $H/agent/sessions | jq -r .session_id)
   curl -sS -w '\n%{http_code}\n' -H @<(op) -H 'Content-Type: application/json' -d '{"content":"Reply with the word ok."}' $H/agent/sessions/$ID/input   # 202
   curl -sS -H @<(op) $H/agent/sessions/$ID | jq '.session | {state, last_reason}'   # repeat until idle
   curl -sS -H @<(op) $H/agent/sessions/$ID/transcript | jq '.entries[] | select(.kind == "assistant" or .kind == "turn_end")'
   ```

6. `/console/board` capture (200, no "Board unavailable"). For the PR screenshot, open the page in a browser: any user name, the operator token as password.

   ```sh
   curl -sS -K <(printf 'user = "op:%s"\n' "$(cat ~/.omega-host/operator-token)") -o ~/board.html -w '%{http_code}\n' $H/console/board
   grep -c 'Board unavailable' ~/board.html      # 0
   grep -A2 'id="mirror-stamp"' ~/board.html
   ```

7. Mirror POST and live update. Keep `/console/board` open in the browser, POST, and capture the page changing without a reload. A second POST reports 0 inserted, updated and deleted.

   ```sh
   curl -sS -w '\n%{http_code}\n' -H @<(conn) -H 'Content-Type: application/octet-stream' \
     --data-binary @"$EXPORT" $H/connector/board/mirror    # 200, "ok":true
   ```

8. Parity run (pass criteria: `priv/board/parity_check.md`, import step 5; run its step 2 `verifyChain` in the Space first; record the result there; delete the export and `~/board.html` afterwards):

   ```sh
   cd /data/opt/cosmo-host/current/cosmo_host && source /data/dev/env.sh
   mix board.import "$EXPORT"    # run twice; the second: 0 inserted, 0 updated, 0 deleted
   mix run --no-start -e "$(awk '/-e \x27$/{f=1;next} f&&/^ *\x27$/{exit} f' priv/board/parity_check.md)"
   ```

9. Write latency, same directory (record p50, p95, max in `parity_check.md`):

   ```sh
   mix board.latency
   ```

10. Rollback:

    ```sh
    ln -sfn "$prev" /data/opt/cosmo-host/current && sudo systemctl restart cosmo-host && curl -fsS $H/health
    ```

    If the mirror was enabled, also remove `board_mirror` from `env.sh`, disable the sync hook's mirror leg and restart. The board tables are additive; keep them.

## 226.4.3 Release and checklist run

Owner-gated (O5). Not run.
