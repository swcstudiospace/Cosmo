# W0-E — Tempest Gateway Presence Check (Wave 0(e), Cosmo tool re-port build)

- **Type:** READ-ONLY verification. No code edited, nothing started/stopped on Texas. Only file written is this record.
- **When:** Tue 2026-12-29 ~07:34–07:40 AEDT (Sydney) = Mon 2026-12-28 ~20:35 UTC on Texas.
- **Host checked:** Texas — `baremetal-jxyc`, tailnet `100.93.222.46`, via `~/workspace/vps-ssh/texas-ssh.sh` (user `administrator`).
- **Question:** Do the 11 Python-era `tempest_*` tools (TRIAGE §5.15, all DEFER) have a live backend — the separate loopback "Tempest / T3MP3ST gateway" service — in the current estate?

## Verdict: PRESENT-NOT-RUNNING — residual traces only; no gateway service exists or runs

Nothing named tempest/t3mp3st is running, listening, containerised, or registered as a service on Texas, and nothing answers on the documented gateway port. What does exist is **stale per-user residue of the upstream T3MP3ST application having been run interactively on this host in Oct 2026** (user-data dirs + a cached packaged-Node runtime, newest file 2026-10-21) — no startable gateway binary, unit, or container was found. For tool-restoration purposes this is functionally **no backend**: restoring the 11 thin clients today would restore clients to nothing.

---

## 1. Documented expectation (what the tools expected)

Source A — scoping record `~/workspace/programmes/cosmo-tool-report-scoping-2026-12-29/TRIAGE.md` §5.15 (and §5.17, redteam runtime row):

> Every one of the 11 `tempest_*` tools "is a thin client to a separate loopback Tempest gateway (fact, catalog: all are GET/POST against `/api/...`). Blocker: the gateway service is not part of the current host estate and its present state is **unverified**". §5.17: "Redteam runtime (`redteam.py` + `redteam/` + 17 commands) — DEFER — with the `tempest_*` family: backend/service decision first. Skills data survives."

Source B — `INVENTORY.md` in the same folder, lines 308–318: each tool maps to one gateway route, all implemented in `omega_prime/tools/redteam.py` (~978 LOC, shared file). Routes include `GET /api/mission/status`, `POST /api/mission/start`, `POST /api/mission/stop`, `GET /api/mission/report`, `GET /api/operators/list`, `POST /api/operators/:id/task`, `GET /api/findings`, `GET /api/llm/status`, `GET /api/oauth/status`, `POST /api/teams/purple/synthesize`, `GET /api/teams/tool-grants`, `GET /api/operators/prompts`, `POST /api/operators/spawn`.

Source C — shelved Python source, Cosmo repo on Texas, git tag `python-build-final-2026-12-23`, inspected read-only via `git show` (tag NOT checked out). File `omega_prime/tools/redteam.py`:

- Module docstring: *"Red team pack: T3MP3ST loopback gateway tools as an Omega Prime family. Mirrors the upstream T3MP3ST MCP proxy (`redteam/src/mcp-server.ts`): every tool is one canonical call over the loopback HTTP API — no shells, no child processes, and an unreachable gateway degrades to a `gateway_unreachable` error row instead of raising… A non-loopback gateway URL is refused unless a bearer token is configured, per the upstream bearer contract (`T3MP3ST_BEARER_TOKEN` / `_FILE`)."*
- Line 77 (verbatim from `git show … | grep`):

  ```
  DEFAULT_GATEWAY_URL = "http://127.0.0.1:3333"
  ```

- Line 333: `gateway_url: str = DEFAULT_GATEWAY_URL`; lines 395–433: a saved "redteam" gateway URL from `omega_prime.integrations.gateways.ready_gateway_url("redteam")` could override the default at runtime.

**Documented expectation, settled:** protocol = plain HTTP on loopback; location = `127.0.0.1`; **port = 3333**; path prefix `/api/…`; optional bearer token (`T3MP3ST_BEARER_TOKEN` / `T3MP3ST_BEARER_TOKEN_FILE`) required only for non-loopback URLs.

---

## 2. Checks performed on Texas, with actual outputs

All commands run over `texas-ssh.sh`. Texas clock at check time: `2026-12-28T20:35:01+00:00`, hostname `baremetal-jxyc`.

### 2.1 systemd (system + user)

```
$ systemctl list-units --all --no-legend | grep -i -E "tempest|t3mp3st"
(no matches)
$ systemctl list-unit-files --no-legend | grep -i -E "tempest|t3mp3st"
(no matches)
$ systemctl --user list-units --all --no-legend | grep -i -E "tempest|t3mp3st"
(no user-unit matches)
$ systemctl --user list-unit-files --no-legend | grep -i -E "tempest|t3mp3st"
(no user unit-file matches)
$ crontab -l | grep -i -E "tempest|t3mp3st"
(no crontab matches)
```

### 2.2 Docker

```
$ docker ps -a --format "{{.Names}}|{{.Image}}|{{.Status}}|{{.Ports}}" | grep -i -E "tempest|t3mp3st"
(no tempest docker matches)
docker total containers: 34
```

The 34 containers present are the known estate set (substrate-prod-*, continuum-*, soon-testnet-*, iceberg-*, langfuse, etc.) — none tempest/t3mp3st-named, none publishing port 3333.

### 2.3 Processes

`pgrep -af tempest` / `pgrep -af t3mp3st` and `ps aux | grep -i "[t]empest"` / `"[t]3mp3st"` returned **only the checking shell itself** (its own command line contains the search strings — a self-match artefact, verified by PID/command identity in the output). No other process matched.

### 2.4 Listening ports

```
$ ss -ltnp | grep ":3333"
(nothing listening on 3333)
```

Full `ss -ltn` listing was captured: listeners include 22, 80, 443, 3000, 3010, 3013, 3300, 4000, 6379, 8080, 8422, 18000, 18181, 18333 (SeaweedFS S3), 19000–19002, 24000–24001, 25432–25436, 28123 and assorted ephemeral loopback ports — **no 3333 anywhere**. (18333 is SeaweedFS, unrelated.)

### 2.5 Direct probe of the documented gateway port

```
$ curl -sS -m 5 -i http://127.0.0.1:3333/api/mission/status
curl: (7) Failed to connect to 127.0.0.1 port 3333 after 0 ms: Could not connect to server
curl exit: 7
```

Connection refused / nothing listening — consistent with §2.4. This is the one light probe permitted by the brief; no other endpoint was probed because nothing is listening.

### 2.6 On-disk presence

```
$ ls ~/src/repos/ | grep -i -E "tempest|t3mp3st"     → (no tempest repo dir)
$ ls /opt | grep -i -E "tempest|t3mp3st"             → (no tempest in /opt)
$ ls /data | grep -i -E "tempest|t3mp3st"            → (no tempest in /data top)
$ which t3mp3st tempest                              → (no bin match; nothing in ~/bin or ~/.local/bin)
$ ls ~/.local/share/applications/ /usr/share/applications/ | grep -i -E "t3mp|tempest"
                                                     → (no desktop entries)
$ find /usr/local/bin /usr/bin /opt -maxdepth 2 -iname "*t3mp*" -o -iname "*tempest*"
                                                     → (no results)
```

**Residual traces found** (`find ~ /opt /data -maxdepth 3 -iname "*tempest*" -o -iname "*t3mp3st*"`, plus a depth-4 pass over `/data/administrator` and `~/src`):

| Path | What it is | Last modified (Texas `stat`) |
|---|---|---|
| `/home/administrator/.t3mp3st/` | App user-data dir: `conversations.json` (14,203 B), `github-oauth.json`, `oauth.json` — **contents not read** (credential-bearing filenames) | dir 2026-10-21 15:15 UTC; newest file `conversations.json` 2026-10-21 |
| `/home/administrator/.config/t3mp3st-nodejs/config.json` | Node-app config. Keys only were listed (no values read): `anthropic, apiKeys, chatgpt, codex, deepseek, defaultModel, defaultProvider, gemini, huggingface, litellm, maxTokens, nanogpt, novita, openai, openrouter, opsec, proxyUrl, temperature, timeout, ui, venice, xai, zai` — a multi-provider chat-app config, not a gateway service config | 2026-10-19 18:26 UTC |
| `/home/administrator/.local/share/com.t3mp3st.app/` | Desktop (WebKit/Tauri-style) app data: `CacheStorage`, `WebKitCache`, `hsts-storage.sqlite`, `mediakeys`, `storage` | 2026-10-19 09:04 UTC |
| `/home/administrator/.pkg-cache/t3mp3st-node-v22.23.2-linux-x64` | 74,213,912-byte executable — the cached Node 22 runtime of a `pkg`-packaged `t3mp3st` binary (evidence a packaged T3MP3ST executable was run on this host at some point; the main executable itself was not found) | 2026-10-10 01:17 UTC |
| `/home/administrator/src/repos/purpleteam/docsite/t3mp3st-docs/` | Documentation site content inside the `purpleteam` repo (`config.json`, `content`, `manifest.json`) — docs, not a service | — |

(`/home/administrator` is a bind of `/data/administrator`, so the same four dot-paths appear under both roots — one set of files, not two installs.)

No T3MP3ST/gateway source checkout, install tree, service definition, or executable was found in `~/src/repos`, `/opt`, `/data` (top levels and depth-3/4 name search), PATH dirs, or desktop entries.

---

## 3. Reading of the evidence

- The gateway the 11 tools expect — an HTTP service on `127.0.0.1:3333` serving `/api/…` — **is not running** (no listener, curl exit 7) and **is not installed as a service** (no systemd system/user unit, no container, no cron entry, no binary on PATH).
- T3MP3ST-the-application **was present/run on this host in Oct 2026** as an interactive user application (desktop-app data 2026-10-19, Node-app config 2026-10-19, conversations to 2026-10-21, pkg runtime cached 2026-10-10). Nothing in that residue is a startable gateway, and nothing has touched it in ~2 months (host date 2026-12-28).
- Therefore the TRIAGE §5.15 blocker stands confirmed and sharpened: the DEFER is not "state unverified" any more — the backend is **not running and not service-installed**; only stale user-app residue remains. Any revival is a fresh service-install decision (the owner/runtime decision TRIAGE names), not a restart.

**Verdict: PRESENT-NOT-RUNNING** (present only as Oct-2026 user-app residue; the gateway service itself is absent — no unit, container, process, listener, or binary found, and port 3333 refuses connections).
