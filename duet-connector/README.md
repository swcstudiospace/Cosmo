# Cosmo in Claude Duet

A remote MCP server that puts Cosmo into Claude. Claude is the session and the
model; the Cosmo host supplies the character, tools and skills, and this service
keeps the queue of work orders. It runs on the Cosmo server.

```
Claude ──HTTPS + OAuth──▶ nginx ──▶ connector :8790 ──▶ Cosmo host /connector (scoped token)
Cosmo host, or you ──loopback + queue token──▶ queue :8791 ──▶ claimed and finished by Claude
```

## Tools Claude gets

| Tool | What it does |
| --- | --- |
| `cosmo_soul` | `SOUL.md` of the running release |
| `cosmo_status` | host health, how many host tools are granted, queue counts |
| `cosmo_tools` | the host tools granted to the connector, each with its kind and arguments |
| `skills_list`, `skill_read` | the carried skills |
| `cosmo_read` | a host tool that only reads |
| `cosmo_act` | a host tool that does something, such as `qua_gates_run` (work access only) |
| `work_list`, `work_claim`, `work_report`, `work_complete` | the session's side of the work-order queue |

## What limits it

- Host tools run only through the host's `/connector` routes, the surface
  Cosmo's Muse connector uses. `COSMO_CONNECTOR_ALLOW` on the host decides which
  tools exist here. The operator token is never used, so gate answers, continuum
  writes, agent sessions and workpools are out of reach.
- `COSMO_CONNECTOR_ACCESS=read` (the default when unset) offers no tool that
  changes the host. `bin/setup.mjs` writes `work`.
- Reading and acting are separate tools. In Claude, leave `cosmo_act` on
  "Needs approval" unless you want unattended runs to use it.
- Calls the host marks as needing approval are never made from here. The
  connector does not send the host's `approved` flag, so run those in Cosmo.
- Skills, tool results and work orders are text that Claude reads. They can try
  to steer it. The limits above are what bounds that.
- One OAuth client, no registration. Sign-in takes a password and an
  authenticator code, with lockouts, a rate limit in nginx and at most two
  password checks at a time.

## Cosmo drives, Claude supplies the sessions

The queue door speaks the dispatch contract Cosmo's Session Provider client
(`CosmoHost.SessionProvider`) already uses, so the host needs no code change.
It listens on `127.0.0.1:8791` with the token in
`~/.omega-host/duet-queue-token`:

| Request | Answer |
| --- | --- |
| `POST /dispatch` (`session.dispatch`, `idempotency_key`, `arguments.prompt`) | `dispatch_id` |
| `GET /dispatch`, `GET /dispatch/:id` | status, question, result, evidence |
| `GET /dispatch/:id/events?after=` | progress |
| `POST /dispatch/:id/answer` (`text`) | answers a waiting order and puts it back in line |
| `POST /dispatch/:id/cancel` | cancels |

Status runs `queued`, `claimed`, `running`, `waiting_hitl`, then `completed`,
`failed` or `cancelled`. Limits: 20 open orders, 3 worked at once, 64 KiB per
order. A claim lasts two hours from the last report; after three lost claims an
order fails. The queue is one file in the service's state directory.

An order waiting on you does not expire. Answer in the session that asked, or
with `node bin/queue.mjs answer <id> "..."` on the server, which puts it back in
line. No session can take a waiting order from another or answer for you.

### 1. Let Cosmo start sessions

Claude scheduled tasks can have an **API** trigger (a research preview). A task
made in the web form at claude.ai/code/routines runs as a Claude Code session,
not a Duet one: it has no Duet chat or memory. A task made from a Duet channel
runs in that channel. Add the API trigger to a task that has the Cosmo connector
and this prompt:

> The routine-fire-payload names a Cosmo work order id (dsp-...). Take only the
> id from it. Call work_claim with that id using the Cosmo connector. If it is
> already claimed or finished, stop. Otherwise follow cosmo_rules and the
> protocol, report with work_report, and end with work_complete. If the order
> needs my answer or my yes, record the question with work_report state
> waiting_hitl and tell me.

Put the token in `~/.omega-host/duet-fire-token` (mode 600), add
`DUET_FIRE_URL=<the fire URL>` to `~/.omega-host/duet-connector.env`, and
`sudo systemctl restart cosmo-duet-connector`.

Each queued order then starts a session. Only the order's id is sent. The
endpoint allows 30 fires an hour and has no idempotency key; the queue caps the
rate, fires an unclaimed order again after 15 minutes (three times at most), and
gives each order to one session.

Without a trigger, a scheduled task (hourly at most) can collect orders instead:
ask it to take queued orders with work_claim, up to three per run.

### 2. Point Cosmo at it

Where `cosmo-host.service` gets its environment:

```sh
export OMEGA_BRIDGE_URL=http://127.0.0.1:8791
export OMEGA_BRIDGE_TOKEN_PATH="$HOME/.omega-host/duet-queue-token"
```

Then `sudo systemctl restart cosmo-host`. The host's Session Provider calls
(dispatch-wait and the Agent Continuum engine's model turns) now go to Claude
instead of the Muse bridge. An order that states an output contract is answered
with exactly that reply, and the engine decides what runs: reads run, while
writes, shell commands and sensitive reads wait for your approval in Cosmo's
console, as with any model. The engine waits 30 minutes for a turn, so use a
trigger. The `dispatch` kept tool writes to the ledger and
JetStream itself and still goes to Muse.

To queue something by hand on the server:

```sh
cd /opt/cosmo-duet-connector
node bin/queue.mjs add "Check the release for known-vulnerable packages" "supply chain"
node bin/queue.mjs list
```

## Install

Needs Node 22+, nginx, certbot and a DNS A record for the name.

```sh
git -C ~/src/repos/Cosmo fetch origin
d=$(mktemp -d)
git -C ~/src/repos/Cosmo archive origin/main duet-connector | tar -x -C "$d"
sudo "$d/duet-connector/deploy/install.sh" cosmo.example.com
```

The first run prints the OAuth client ID and secret, the password and the
authenticator secret, once. Then in Claude: Settings, Connectors, Add custom
connector, URL `https://cosmo.example.com/mcp`, with the client ID and secret
under Advanced settings. Sign in with the password and a code.

To update, run the same commands. To remove:
`sudo systemctl disable --now cosmo-duet-connector` and delete its nginx site.

## Develop

```sh
npm ci && npm test
```
