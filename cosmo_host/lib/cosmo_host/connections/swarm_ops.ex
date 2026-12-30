defmodule CosmoHost.Connections.SwarmOps do
  @moduledoc """
  The Swarm write surface (Wave 5) — the workpool legs of the Swarm
  connection, on the admitted surface only (harness design §3.1):
  writes `swarm_dispatch`, `swarm_transition`, `swarm_ingest`;
  reads `swarm_live` (Wave 4), `swarm_status`, `swarm_verify`.

  The transport is the estate's own, exactly as the `custom.swarm`
  connector reaches it: the agent-swarm repo's scripts on this host
  (`scripts/orch_plan.py`, `scripts/orch_status.py`), with the
  extension bridge's file convention — plan and result payloads are
  written to `.swarm/results/<kind>-<id>.json` in the repo and passed
  by path. Signed assignment and gate verdicts
  (`swarm_assignment` / `swarm_gate`) are **not** in this surface and
  are never assumed (design §3.1/§3.6).

  Ingest normalises `outputs[]` entries to objects before writing
  the result file: `task.result` v1 requires object entries, and a
  path string left as a string fails ingest (the §C harness
  programme's Wave 4 incident, fixed there in its client and here
  in this one).
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @states [
    "CREATED",
    "VALIDATED",
    "PLANNED",
    "CLAIMED",
    "IN_PROGRESS",
    "IN_REVIEW",
    "CHANGES_REQUESTED",
    "APPROVED",
    "DONE",
    "BLOCKED",
    "FAILED",
    "RETRY",
    "ESCALATED",
    "CANCELLED"
  ]

  @result_states ["IN_PROGRESS", "IN_REVIEW", "FAILED", "BLOCKED"]

  def states, do: @states
  def result_states, do: @result_states

  @doc """
  Record one work unit in the Task Store (`swarm_dispatch`): one
  task per call, `gates: []`, the design §3.3 shape. Returns
  `{:ok, %{"task_id" => ..., "raw" => ...}}` — the task id is
  `<prefix>-<suffix>` by the store's own naming, verified against
  the returned plan output when it names it.
  """
  def dispatch(unit, correlation_id, prefix) do
    plan = %{
      "tasks" => [
        %{
          "id" => unit["suffix"],
          "capability" => unit["capability"],
          "agent" => unit["agent_id"],
          "title" => unit["title"],
          "depends_on" => [],
          "gates" => [],
          "risk_class" => unit["risk_class"] || "low",
          "acceptance" => unit["acceptance"] || []
        }
      ]
    }

    with {:ok, plan_path} <- write_bridge_file("dispatch", correlation_id, plan),
         {:ok, out} <-
           Exec.cmd(
             "python3",
             [
               "scripts/orch_plan.py",
               "--plan",
               plan_path,
               "--correlation-id=#{correlation_id}",
               "--prefix=#{prefix}",
               "--risk-class=#{unit["risk_class"] || "low"}",
               "--json"
             ],
             60,
             exec_opts()
           ) do
      {:ok, %{"task_id" => prefix <> "-" <> unit["suffix"], "raw" => summarise_raw(out)}}
    else
      {:error, e} -> {:error, "swarm_dispatch exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc """
  Move one task along the legal state machine (`swarm_transition`).
  A reason is mandatory — a transition without a reason is not a
  harness transition (design §3.4); Swarm's own enforcement audits
  actor + reason on every move.
  """
  def transition(task_id, state, reason)
      when state in @states and is_binary(reason) and reason != "" do
    case Exec.cmd(
           "python3",
           [
             "scripts/orch_status.py",
             "--transition",
             task_id,
             state,
             "--reason=#{reason}",
             "--json"
           ],
           60,
           exec_opts()
         ) do
      {:ok, out} -> {:ok, %{"task_id" => task_id, "state" => state, "raw" => summarise_raw(out)}}
      {:error, e} -> {:error, "swarm_transition exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc """
  Ingest a `task.result` v1 object for a task (`swarm_ingest`).
  `result["state"]` must be one of the result states; `outputs[]`
  entries are normalised to objects (strings become
  `%{"kind" => "file", "uri" => s}`).
  """
  def ingest(task_id, result) when is_map(result) do
    result =
      result
      |> Map.put("task_id", task_id)
      |> normalise_outputs()

    if result["state"] not in @result_states do
      {:error, "task.result state must be one of #{inspect(@result_states)}"}
    else
      with {:ok, result_path} <- write_bridge_file("ingest", task_id, result),
           {:ok, out} <-
             Exec.cmd(
               "python3",
               [
                 "scripts/orch_status.py",
                 "--task-id=#{task_id}",
                 "--ingest=#{result_path}",
                 "--json"
               ],
               60,
               exec_opts()
             ) do
        {:ok, %{"task_id" => task_id, "raw" => summarise_raw(out)}}
      else
        {:error, e} -> {:error, "swarm_ingest exec exit #{e.exit}: #{e.output}"}
      end
    end
  end

  @doc "Per-task status table for one correlation (`swarm_status`)."
  def status(correlation_id) do
    case Exec.cmd(
           "python3",
           ["scripts/orch_status.py", "--json", "--correlation-id", correlation_id],
           60,
           exec_opts()
         ) do
      {:ok, out} -> parse_status(out)
      {:error, e} -> {:error, "swarm_status exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc "One task's row from `status/1`: `{:ok, row} | :none | {:error, _}`."
  def task_status(correlation_id, task_id) do
    case status(correlation_id) do
      {:ok, %{"tasks" => tasks}} ->
        case Enum.find(tasks, &(&1["task_id"] == task_id or &1["id"] == task_id)) do
          nil -> :none
          row -> {:ok, row}
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  The X6 proof verdict for a correlation (`swarm_verify`) — read-only;
  the harness reads verdicts, it never states one (design §3.5).
  Returns `{:ok, text}` with the verdict output verbatim.
  """
  def verify(correlation_id) do
    case Exec.cmd(
           "python3",
           ["scripts/orch_status.py", "--verify", correlation_id],
           60,
           exec_opts()
         ) do
      {:ok, out} -> {:ok, String.trim(out)}
      {:error, e} -> {:error, "swarm_verify exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc "Parse `orch_status.py --json` output (pure; fixture-tested in shape only)."
  def parse_status(out) do
    case Jason.decode(out) do
      {:ok, decoded} -> {:ok, normalise_status(decoded)}
      {:error, _} -> {:error, "swarm_status: undecodable output: #{String.slice(out, 0, 200)}"}
    end
  end

  defp normalise_status(%{"tasks" => tasks}) when is_list(tasks), do: %{"tasks" => tasks}

  defp normalise_status(%{"status" => %{"tasks" => tasks}}) when is_list(tasks),
    do: %{"tasks" => tasks}

  defp normalise_status(list) when is_list(list), do: %{"tasks" => list}
  defp normalise_status(other), do: %{"tasks" => [], "raw" => other}

  defp normalise_outputs(result) do
    outputs =
      Enum.map(result["outputs"] || [], fn
        entry when is_binary(entry) -> %{"kind" => "file", "uri" => entry}
        entry when is_map(entry) -> entry
        entry -> %{"kind" => "value", "uri" => to_string(entry)}
      end)

    Map.put(result, "outputs", outputs)
  end

  # The extension bridge's writeInputFile convention: payloads ride
  # files under .swarm/results/ in the repo, passed by repo-relative
  # path (the consuming script runs after cd into the repo).
  defp write_bridge_file(kind, id, payload) do
    safe = id |> String.replace(~r/[^A-Za-z0-9._-]/, "_") |> String.slice(0, 100)
    rel = ".swarm/results/#{kind}-#{safe}.json"
    abs = Path.join(repo(), rel)

    with :ok <- File.mkdir_p(Path.dirname(abs)),
         :ok <- File.write(abs, Jason.encode!(payload)) do
      {:ok, rel}
    else
      {:error, reason} ->
        {:error, %{exit: -1, output: "bridge file write failed: #{inspect(reason)}"}}
    end
  end

  defp summarise_raw(out) do
    case Jason.decode(out) do
      {:ok, decoded} -> decoded
      {:error, _} -> %{"text" => String.slice(String.trim(out), 0, 500)}
    end
  end

  # The scripts take their signing keys and engine from the environment.
  defp exec_opts, do: [cd: repo(), keep: ["SWARM_", "GSD_"]]

  defp repo, do: Connections.repo(:swarm_repo)
end
