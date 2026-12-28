defmodule CosmoHost.StateWrites do
  @moduledoc """
  The session/state writes behind the Wave 2 restored tools
  (Cosmo tool re-port, Wave 2 — ELIXIR session/state writes): the
  write surfaces beside reads the host already kept. The behaviour
  contract is the shelved Python build's documented catalogue (git
  tag `python-build-final-2026-12-23`, `docs/tool-catalog.md`) and,
  where the catalogue is ambiguous, its implementations
  (`tools/cron_admin.py`, `tools/ultrathink.py`,
  `tools/substrate_tools.py`, `tools/infra.py`).

    * `cron_job_create` / `cron_job_remove` — the model-facing
      write surface over the host's existing `Agent.Scheduler` +
      `Scheduler.Store` (the kept read is `cron_jobs_list`, which
      lists the same schedules). The Python kinds map as follows:
      `session_heartbeat` is exactly a scheduler schedule (named
      session + prompt + interval); `prompt` is a one-shot or
      recurring schedule — this host's scheduler delivers prompts
      into a named session, so a `prompt` job names one too (the
      Python prompt tick had no session; the difference is stated
      in the error when `session` is omitted); `desk_lead_pass`
      has no driver in this host's scheduler and is refused, not
      faked. Schedules are tagged `cron:<kind>` so removal can
      report the kind, as the Python store row did.
    * `ult_track_complete` / `ult_session_mark` — the gateway
      writes. They exist only as verbs of the gateway's own CLI
      (`bin/ultrathink-mcp track complete` / `session mark`), not
      on the Ultrathink MCP surface (the connector serves only the
      9 planning-loop tools), so they ride
      `CosmoHost.Connections.Ultrathink.cli/1` — the same CLI the
      Python tools exec'd, from the served release. The CLI's own
      gate outcomes (tracking off, tracker not configured) arrive
      in its output, unaltered.
    * `substrate_graph_claim` / `release` / `complete` /
      `heartbeat` — Graph-of-Thought lease operations against
      Substrate via the host's existing Substrate connection, in
      its authenticated direction for the first time
      (`CosmoHost.Connections.Substrate.call_tool/2`). The
      server's answers — leases, fences, refusals — pass through
      as served; nothing is synthesised host-side.
    * `infra_db_health` — the Python shape (`summary` + `checks`)
      over the host's own data plane: the continuum ledger
      (Databend) probed with a real query plus its table counts,
      and the JetStream flow binding's connection state.

  Approval semantics are the caller's gate (KeptTools refuses
  approval-required tools before dispatch); this module performs
  the work. Every function takes the tool's args map and returns
  `{:ok, result_map}` or `{:error, reason}` in the kept-tool
  shape: structured errors, never silent drops, bounded outputs.
  """

  alias CosmoHost.Agent.Scheduler
  alias CosmoHost.Connections.{Substrate, Ultrathink}
  alias CosmoHost.Continuum.{Flow, Ledger}
  alias CosmoHost.KeptTools

  @output_limit 2_000
  @cron_kinds ["prompt", "desk_lead_pass", "session_heartbeat"]
  @marks ["kicked-off", "synced"]

  # ------------------------------------------------------------------
  # Cron — the scheduler write surface

  @doc """
  Create one schedule in the host scheduler's own store (the
  Python `cron_job_create`). Required: `prompt`. Kinds:
  `prompt` (default; one-shot without `interval_seconds`, at
  `due_at` unix seconds or now) and `session_heartbeat`
  (recurring; needs `session` and a positive `interval_seconds`).
  """
  def cron_create(args) do
    kind = args["kind"] || "prompt"

    with :ok <- check_kind(kind),
         :ok <- check_desk_driver(kind),
         {:ok, prompt} <- take_prompt(args),
         :ok <- no_secret("prompt", prompt),
         {:ok, due_at} <- take_due_at(args),
         {:ok, interval} <- take_interval(args, kind),
         :ok <- check_due_with_interval(due_at, interval),
         {:ok, session} <- take_session(args, kind),
         :ok <- check_kind_args(args, kind) do
      spec =
        if interval,
          do: {:every, round(interval * 1_000)},
          else: {:at, due_at || DateTime.utc_now()}

      case Scheduler.add(session, spec, prompt, tag: "cron:" <> kind) do
        {:ok, schedule} ->
          {:ok,
           %{
             "created" => schedule["id"],
             "kind" => kind,
             "due_at" => due_at && DateTime.to_unix(due_at),
             "interval_seconds" => interval,
             "session_id" => session,
             "state" => schedule["state"],
             "next_at" => schedule["next_at"]
           }}

        {:error, reason} ->
          {:error, "cron_job_create: " <> describe(reason)}
      end
    end
  end

  @doc """
  Remove one schedule by id from the scheduler's store (the
  Python `cron_job_remove`). An unknown id is a structured error,
  never a silent success.
  """
  def cron_remove(args) do
    case take_id(args, "job_id") do
      {:ok, job_id} -> remove_cron(job_id)
      {:error, _} = error -> error
    end
  end

  # Removal is scoped to this surface's own jobs (review F-2):
  # the scheduler store is shared with the engine (goal reminders
  # and other internal schedules live there too), and the Python
  # store this tool administered held only cron jobs. A schedule
  # without the `cron:` tag is not this tool's to remove \u2014 the
  # operator schedule surface manages those.
  defp remove_cron(job_id) do
    case Scheduler.list() do
      {:ok, schedules} ->
        case Enum.find(schedules, &(&1["id"] == job_id)) do
          nil ->
            {:error, "no cron job: '#{job_id}'"}

          %{"tag" => "cron:" <> kind} ->
            case Scheduler.remove(job_id) do
              :ok -> {:ok, %{"removed" => job_id, "kind" => kind}}
              {:error, :not_found} -> {:error, "no cron job: '#{job_id}'"}
              {:error, reason} -> {:error, "cron_job_remove: " <> describe(reason)}
            end

          _internal ->
            {:error,
             "cron_job_remove: schedule '#{job_id}' is not a cron job (it carries no cron: tag); the operator schedule surface manages internal schedules"}
        end

      {:error, reason} ->
        {:error, "cron_job_remove: " <> describe(reason)}
    end
  end

  defp check_kind(kind) when kind in @cron_kinds, do: :ok

  defp check_kind(kind),
    do:
      {:error,
       "unsupported cron kind #{inspect(kind)}; supported kinds: #{Enum.join(@cron_kinds, ", ")}"}

  # The Python desk-pass driver has no counterpart in this host's
  # scheduler; the kind is named and refused rather than silently
  # re-interpreted as another kind.
  defp check_desk_driver("desk_lead_pass"),
    do:
      {:error,
       "cron_job_create: the desk_lead_pass kind has no driver in this host's scheduler (Agent.Scheduler runs session prompts only); nothing was created"}

  defp check_desk_driver(_kind), do: :ok

  defp take_prompt(args) do
    case args["prompt"] do
      prompt when is_binary(prompt) ->
        if String.trim(prompt) == "",
          do: {:error, "prompt must be a non-empty string"},
          else: {:ok, prompt}

      _other ->
        {:error, "prompt must be a non-empty string"}
    end
  end

  defp take_due_at(args) do
    case args["due_at"] do
      nil ->
        {:ok, nil}

      due when is_number(due) and not is_boolean(due) ->
        case DateTime.from_unix(round(due)) do
          {:ok, at} -> {:ok, at}
          {:error, _} -> {:error, "due_at must be a number (unix seconds)"}
        end

      _other ->
        {:error, "due_at must be a number (unix seconds)"}
    end
  end

  # This host's scheduler has no "first fire at due_at, then
  # every interval" spec ({:every, ms} first fires one interval
  # out), so the combination is refused rather than reported with
  # a due_at that was never scheduled (review F-3). The Python
  # store carried both because its tick honoured due_at as the
  # first fire.
  defp check_due_with_interval(nil, _interval), do: :ok
  defp check_due_with_interval(_due_at, nil), do: :ok

  defp check_due_with_interval(_due_at, _interval),
    do:
      {:error,
       "cron_job_create: due_at cannot be combined with interval_seconds in this host's scheduler \u2014 a recurring job first fires one interval out; omit due_at"}

  defp take_interval(args, kind) do
    case args["interval_seconds"] do
      nil ->
        if kind == "session_heartbeat" do
          {:error, "a session_heartbeat job needs a positive interval_seconds"}
        else
          {:ok, nil}
        end

      seconds when is_number(seconds) and not is_boolean(seconds) ->
        if seconds > 0,
          do: {:ok, seconds},
          else: {:error, "interval_seconds must be a positive number or omitted"}

      _other ->
        {:error, "interval_seconds must be a positive number or omitted"}
    end
  end

  # This host's scheduler delivers every prompt into a named,
  # existing session (Agent.Scheduler.add/4 refuses an unknown
  # one), so both surviving kinds name their session.
  defp take_session(args, _kind) do
    case args["session"] do
      session when is_binary(session) ->
        if String.trim(session) == "",
          do: {:error, missing_session()},
          else: {:ok, session}

      _other ->
        {:error, missing_session()}
    end
  end

  defp missing_session,
    do:
      "cron_job_create: this host's scheduler delivers prompts into a named agent session — pass \"session\" with the session id"

  defp check_kind_args(args, "session_heartbeat") do
    cond do
      args["intake_path"] != nil ->
        {:error, "a session_heartbeat job does not take intake_path"}

      args["limit"] != nil ->
        {:error, "a session_heartbeat job does not take limit"}

      true ->
        :ok
    end
  end

  defp check_kind_args(args, "prompt") do
    cond do
      args["intake_path"] != nil ->
        {:error, "a prompt job does not take intake_path"}

      args["limit"] != nil ->
        {:error, "a prompt job does not take limit"}

      true ->
        :ok
    end
  end

  defp check_kind_args(_args, _kind), do: :ok

  # ------------------------------------------------------------------
  # Ultrathink — the gateway CLI writes

  @doc """
  Finish tracker rows for one session (the Python
  `ult_track_complete`): runs the gateway CLI's
  `track complete --state <state>`. The CLI's own gates (tracking
  off in the state dir's control file; tracker not configured)
  answer in its output with exit 0, exactly as the Python tool
  surfaced them.
  """
  def ult_track_complete(args) do
    case take_state(args) do
      {:ok, state} ->
        case Ultrathink.cli(["track", "complete", "--state", state]) do
          {:ok, output} ->
            {:ok, %{"state" => state, "output" => bound(output)}}

          {:error, e} ->
            {:error, "ult_track_complete: gateway CLI exit #{e.exit}: #{bound(e.output)}"}
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Mark one session `kicked-off` or `synced` (the Python
  `ult_session_mark`): runs the gateway CLI's
  `session mark --state <state> <mark>`, which sets the record's
  `kickedOff` / `synced` field. The mark is visible afterwards in
  the record the kept Ultrathink reads serve.
  """
  def ult_session_mark(args) do
    mark = args["mark"]

    with {:ok, state} <- take_state(args),
         :ok <- check_mark(mark) do
      case Ultrathink.cli(["session", "mark", "--state", state, mark]) do
        {:ok, output} ->
          {:ok, %{"state" => state, "mark" => mark, "output" => bound(output)}}

        {:error, e} ->
          {:error, "ult_session_mark: gateway CLI exit #{e.exit}: #{bound(e.output)}"}
      end
    end
  end

  # The state path reaches the gateway CLI's argv, so its shape
  # is pinned (review F-7): a `.json` session-record path, never
  # option-shaped (a leading dash) and free of control characters.
  # Confinement to one directory is deliberately not imposed \u2014
  # the Python tool and the CLI both address records by path.
  defp take_state(args) do
    case args["state"] do
      state when is_binary(state) ->
        cond do
          String.trim(state) == "" ->
            {:error, "state must be a session state path"}

          String.starts_with?(state, "-") or not String.ends_with?(state, ".json") or
              String.contains?(state, ["\n", "\r", <<0>>]) ->
            {:error, "state must be a session state path (a .json record path)"}

          true ->
            {:ok, state}
        end

      _other ->
        {:error, "state must be a session state path"}
    end
  end

  defp check_mark(mark) when mark in @marks, do: :ok
  defp check_mark(_mark), do: {:error, "mark must be kicked-off or synced"}

  # ------------------------------------------------------------------
  # Substrate — graph lease operations

  @doc """
  Claim a Graph-of-Thought node for this surface (the Python
  `substrate_graph_claim`). Returns the server's lease (expiry +
  token) or the existing claim, as served.
  """
  def graph_claim(args) do
    with {:ok, graph_id} <- take_id(args, "graph_id"),
         {:ok, node_id} <- take_id(args, "node_id"),
         {:ok, session_id} <- take_id(args, "session_id"),
         {:ok, ttl} <- take_ttl(args) do
      call =
        %{"graph_id" => graph_id, "node_id" => node_id, "session_id" => session_id}
        |> maybe_put("ttl_seconds", ttl)

      substrate("substrate_graph_claim", "graph_claim", call)
    end
  end

  @doc "Release this surface's claim on a node without completing it."
  def graph_release(args), do: graph_lease_op("substrate_graph_release", "graph_release", args)

  @doc "Mark a node completed and drop its claim."
  def graph_complete(args), do: graph_lease_op("substrate_graph_complete", "graph_complete", args)

  @doc "Refresh the lease TTL for an active claim using its lease_id."
  def graph_heartbeat(args),
    do: graph_lease_op("substrate_graph_heartbeat", "graph_heartbeat", args)

  defp graph_lease_op(tool, name, args) do
    with {:ok, graph_id} <- take_id(args, "graph_id"),
         {:ok, node_id} <- take_id(args, "node_id"),
         {:ok, lease_id} <- take_id(args, "lease_id") do
      substrate(tool, name, %{
        "graph_id" => graph_id,
        "node_id" => node_id,
        "lease_id" => lease_id
      })
    end
  end

  # The Python tools returned the client's answer directly for
  # claim/heartbeat and under "result" for release/complete; the
  # host form is uniform: the server's decoded answer is the
  # result, and a transport or server error is a structured error
  # naming the tool.
  defp substrate(tool, name, call) do
    case Substrate.call_tool(name, call) do
      {:ok, result} -> {:ok, result}
      {:error, reason} -> {:error, "#{tool}: #{reason}"}
    end
  end

  defp take_ttl(args) do
    case args["ttl_seconds"] do
      nil -> {:ok, nil}
      ttl when is_integer(ttl) -> {:ok, ttl}
      _other -> {:error, "ttl_seconds must be an integer"}
    end
  end

  # ------------------------------------------------------------------
  # Infra — data-plane health

  @doc """
  Data-plane health summary (the Python `infra_db_health`):
  each configured check runs and the result is `summary`
  (name → "ok" or the error) plus the per-check `checks`. This
  host's checks are its own data plane: Databend (the continuum
  ledger) and JetStream (the continuum flow binding).
  """
  def db_health(_args) do
    checks = %{"databend" => databend_check(), "jetstream" => jetstream_check()}

    summary =
      Map.new(checks, fn {name, check} ->
        {name, if(check["ok"], do: "ok", else: check["error"] || "down")}
      end)

    {:ok, %{"summary" => summary, "checks" => checks}}
  end

  defp databend_check do
    if Ledger.enabled?() do
      with {:ok, _rows} <- Ledger.query("SELECT 1"),
           {:ok, counts} <- Ledger.counts() do
        %{"ok" => true, "counts" => counts}
      else
        {:error, reason} -> %{"ok" => false, "error" => "ledger: " <> describe(reason)}
      end
    else
      %{"ok" => false, "error" => "ledger disabled"}
    end
  end

  defp jetstream_check do
    if Process.whereis(Flow) == nil do
      %{"ok" => false, "error" => "flow binding not running"}
    else
      connected = Flow.connected?()

      base = %{"ok" => connected, "stream" => "CONTINUUM_MACHINES", "connected" => connected}

      if connected do
        case subject_count() do
          {:ok, n} -> Map.put(base, "continuum_events", n)
          :unavailable -> base
        end
      else
        Map.put(base, "error", "flow binding not connected")
      end
    end
  end

  defp subject_count do
    case Flow.subject_count("continuum.>") do
      {:ok, n} when is_integer(n) -> {:ok, n}
      _other -> :unavailable
    end
  catch
    :exit, _reason -> :unavailable
  end

  # ------------------------------------------------------------------
  # Shared

  defp take_id(args, field) do
    case args[field] do
      value when is_binary(value) ->
        if String.trim(value) == "",
          do: {:error, "#{field} must be a non-empty string"},
          else: {:ok, value}

      _other ->
        {:error, "#{field} must be a non-empty string"}
    end
  end

  defp no_secret(field, text) do
    if KeptTools.scan_content(text) == [] do
      :ok
    else
      {:error, "#{field} looks like it carries a credential; refusing to store it"}
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp bound(text) when is_binary(text),
    do: text |> String.trim() |> String.slice(0, @output_limit)

  defp bound(_other), do: ""

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp describe(reason), do: inspect(reason) |> String.slice(0, 300)
end
