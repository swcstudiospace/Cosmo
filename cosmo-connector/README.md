# Cosmo connector

A remote MCP server that lets Claude use the Cosmo host: its rules, the phase
continuum, the evidence ledger, the skill library and its read tools. Add it in
Claude as a custom connector. The host still holds no model credentials; Claude
is the session.

```
Claude ── HTTPS ──> reverse proxy ──> cosmo-connector (127.0.0.1:8790) ──> Cosmo host (127.0.0.1:4000)
          OAuth sign-in                                operator token, read from its file
```

## Tools

| Tool | What it does | Access |
| --- | --- | --- |
| `cosmo_soul` | Cosmo's rules (`SOUL.md`) | read |
| `cosmo_status` | Host, ledger and connection health | read |
| `continuum_graphs`, `continuum_board`, `continuum_node`, `continuum_receipts` | Read the continuum and its evidence | read |
| `skills_list`, `skill_read` | Find and load skills | read |
| `cosmo_report` | Desk reads, Ultrathink reads, secret scan, supply-chain check | read |
| `continuum_propose`, `continuum_transition` | Create and move nodes | work |
| `cosmo_gates_run` | `mix test` and `cargo test` on the server | work |

`COSMO_CONNECTOR_ACCESS` is `read` unless you set it to `work`. Read calls to
`cosmo_report` still leave the host's usual invocation telemetry in the ledger.

Never exposed, in any mode: answering a gate, `dispatch`, `forge_run`, agent
sessions and approvals, workpools, connection probe or kill, and the raw
continuum drive and seed-receipt routes. Agent-engine nodes show up in the
continuum reads but cannot be changed. The connector refuses `repropose` while a
gate question is unanswered; the host alone would allow hold then repropose.

## Security

- In `work` mode, landing a node needs a successful receipt recorded for that
  node. The host records a test-gate run as `ok` even when tests fail, so a gate
  receipt counts only if this connector saw that run pass (restarting it forgets
  them).
- There is one OAuth client, made by the setup script; nothing can register
  itself. Without its secret, a sign-in someone else starts goes nowhere.
- Sign-in is OAuth 2.1 with PKCE. Approving needs the owner password **and** an
  authenticator code. Five wrong tries from one address lock that address out for
  15 minutes; ten wrong authenticator codes after a right password pause all
  sign-ins for an hour. Each sign-in code gets one exchange attempt.
- Never approve a sign-in page you did not open yourself from Claude just now,
  even if the address is right.
- It answers only to its own name or a loopback address, and takes at most 120
  MCP requests a minute.
- In `work` mode, text Claude reads from Cosmo (skills, node titles, receipts)
  could try to steer it into moving nodes or running the test gate. Leave it on
  `read` unless you need changes, and let Claude ask before each write.
- Codes are only sent to `https://claude.ai/api/mcp/auth_callback`.
- Access tokens last an hour. Refresh tokens rotate; using one twice ends the
  session. Only hashes are stored. Changing the password ends every session.
- The server listens on loopback, and only sends the operator token to loopback.
  Programs on the server can reach it without the proxy's address limit; they
  still need the password and a code.
- The proxy lets only Anthropic's addresses past the sign-in page.
- The connector process holds the operator token, which can do more than the
  tools above. The limit is the tool list, so keep the code installed where
  other processes cannot change it (`/opt`, owned by root).
- Continuum changes made through it are recorded as `operator`, like any other
  use of that token.

## Install

You need the Cosmo host running with an operator token
(`docs/operations.md`), Node 22, nginx, certbot and a DNS name that points at
the server. Below, replace `cosmo.example.com` with your name and run the
commands from a checkout of this repository.

1. Copy the connector out of `main` and install its three dependencies:

   ```bash
   git fetch origin
   sudo rm -rf /opt/cosmo-connector
   git archive origin/main cosmo-connector | sudo tar -x -C /opt
   cd /opt/cosmo-connector && sudo npm ci --omit=dev
   ```

2. As the service user (not root), make your sign-in secrets. Save the client ID,
   client secret and password, and add the authenticator secret to your
   authenticator app.

   ```bash
   node /opt/cosmo-connector/bin/setup.mjs https://cosmo.example.com
   ```

3. Start the service. The unit file assumes the user `administrator`, Node at
   `/usr/bin/node` and this repository at `~/src/repos/Cosmo`; edit it first if
   yours differ:

   ```bash
   sudo cp /opt/cosmo-connector/deploy/cosmo-connector.service /etc/systemd/system/
   sudo systemctl daemon-reload && sudo systemctl enable --now cosmo-connector
   curl -s http://127.0.0.1:8790/health
   ```

4. Put HTTPS in front of it:

   ```bash
   sudo certbot certonly --nginx -d cosmo.example.com
   sed 's/cosmo\.example\.com/YOUR.NAME/g' /opt/cosmo-connector/deploy/nginx.conf |
     sudo tee /etc/nginx/sites-available/cosmo-connector >/dev/null
   sudo ln -sf /etc/nginx/sites-available/cosmo-connector /etc/nginx/sites-enabled/
   sudo nginx -t && sudo systemctl reload nginx
   ```

5. In Claude: **Settings > Connectors > Add custom connector**, with the URL
   `https://cosmo.example.com/mcp`. Under **Advanced settings** enter the OAuth
   client ID and secret, then sign in on the page that opens.

To allow changes, set `COSMO_CONNECTOR_ACCESS=work` in
`~/.omega-host/claude-connector.env`, then
`sudo systemctl restart cosmo-connector`.

To remove it: `sudo systemctl disable --now cosmo-connector`, delete the nginx
site, and remove the connector in Claude.

## Test

```bash
cd cosmo-connector
npm ci
npm test
```
