# 219-01 summary: a Nomad/Kata guest for each session

## Changed
- `agent/guests/` (new; Wanda port): `guests.ex` (pool, config, `ensure`, `discard`), `keeper.ex`, `nomad.ex`
  (`:httpc`, as Wanda), `client.ex` (executor protocol v1), `runner.ex` (a shell or job call as an executor job),
  `files.ex` (the workspace's file operations on a guest), `reaper.ex` (discard after a child or review turn; finds guests
  with no keeper).
- `agent/jobs.ex`: with guests configured, commands run in the session's guest under the same limits and answers.
- `agent/workspace.ex`, `agent/tools/{shell,workspace}.ex` (owner approved): file tools act on the guest tree, so
  the shell and the file tools see the same files. Hash and shown-line rules are unchanged.
- `deploy/guests/`: `Dockerfile` (+ dockerignore), `cosmo-guest.nomad.hcl`, `host-policy.hcl`, `install.sh`.
- Tests: `test/agent/guests_test.exs`, `test/agent/guests_live_test.exs` (tag `guests_live`, excluded in
  `test/test_helper.exs`), `test/support/fake_guest_nomad.ex`.
- By lane Recovery216 on request: the `CosmoHost.Agent.Guests` child in `supervisor.ex` and
  `COSMO_GUESTS_ENV` in `config/runtime.exs`.

## Behaviour
- Off unless `:agent_guests` is set; bwrap and the host workspace are then unchanged.
- On: no fallback to the host. A guest's tree (`/alloc/data`) starts empty; `:agent_workspace` is not used by tools.
- Discard: child and review sessions when their turn ends; any other guest after `idle_timeout` without tool use
  (`:agent_guests`, default 30 minutes, `:infinity` never). A running job counts as use. The next tool use makes a
  new guest, so files left in an idle guest's tree are lost. After a host restart the reaper finds the guests in
  Nomad and their idle time starts over. One pool drives the namespace: a second one (the live test) would also
  discard the host's guests if it ran idle that long.
- A delegated child has its own guest and does not see its parent's files.

## Commands and results
- `mix test` of guests, jobs, workspace, delegate, builtin tools, engine and agent API tests: 98 passed
  (before the idle timeout).
- With the idle timeout: guests, jobs and workspace tests 50 of 51 passed; the failure was the bwrap jail's
  eight-job kill test (guests off, load average about 26), and `jobs_test.exs` then passed 6 runs of 6.
- `mix compile --warnings-as-errors --force`, `mix format --check-formatted`, sobelow: exit 0.
- `mix credo --only warning`: one warning, in `agent/recovery.ex` (lane 216).
- `nomad job validate -var image=cosmo-guest:x deploy/guests/cosmo-guest.nomad.hcl`: successful (driver config not
  validated: no agent connection without credentials). `bash -n install.sh`: ok; shellcheck is not installed.

## Live (219.4)
On the installed guests (`/etc/cosmo-guest`): `mix test --only guests_live test/agent/guests_live_test.exs`, 2 passed
(linux and asterinas), covering isolation, discard, the token absent from logs, and workspace write, edit, list,
search and a relative link on the guest tree.

## Deviations
- `install.sh` builds on the Kata runtimes and Nomad of Wanda's installer (running on this server) and refuses
  without them; it does not install Nomad or Kata itself. `--uninstall` removes only Cosmo's part.
- Jobs run as executor jobs for `shell` too; output arrives in the runner at most one second late.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-45 Credo warning in `agent/recovery.ex`; Nomad driver config not validated: **fixed** — credo passed on merged main 92359bcc; driver config proven by the live guest run (219.4).
- CQ227-46 shellcheck never run on `deploy/*.sh`: **open** — not installed on the host and no CI step. Holder: a directed PR adding the step; recommended default: register in 230.
- CQ227-47 Eight-job cap/kill test (`jobs_test.exs`) failed once under load: **open** — passed 6/6 on rerun; distinct from the two tests 228.2 names. Holder: the 228.2 test-stability work or 230 register.
