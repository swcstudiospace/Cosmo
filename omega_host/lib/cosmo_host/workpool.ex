defmodule CosmoHost.Workpool do
  @moduledoc """
  Swarm workpools (Wave 5) — keep-list K11, harness design §3,
  rebuilt in the host.

  Swarm has no pool object and this module does not invent one
  server-side. A **workpool** is a harness-side projection:

    * **identity:** one Swarm correlation id,
      `muse-harness-<pool-slug>-<yyyymmdd>`; all units live in the
      Task Store under that correlation;
    * **manifest:** versioned (this module speaks manifest
      **1.0.0**), filed with the programme record — pool id,
      correlation id, prefix, capability set, agent roster,
      risk-class ceiling, priority default, and the unit specs;
    * **continuum shape:** the pool is a graph (its id is the pool
      id); each work unit is a phase node on it, bound
      `node_id ↔ task_id` at dispatch time and recorded in a ledger
      receipt. A unit is dispatched exactly once — a re-dispatch is
      a new node.

  Unit lifecycle is driven on the admitted Swarm surface only
  (`CosmoHost.Connections.SwarmOps`: dispatch / transition /
  ingest + status / verify reads) and mapped onto the kernel
  vocabulary per design §3.4. **LAND of a unit requires all four**:
  (1) the unit's task reads `DONE` via `swarm_status`; (2) the
  correlation's X6 verdict is present via `swarm_verify`; (3) the
  harness writes its receipt citing task_id + correlation id;
  (4) the evidence ref resolves through the harness's two-layer
  LAND guard. Missing any one, the unit does not land — the
  shortfall is returned, never papered over.

  Swarm never spawns executors: the executing session does the work
  and returns its `task.result` v1 through ingest. This module is
  the record-keeping and steering half, exactly as in the design.
  """

  alias CosmoHost.Connections.SwarmOps
  alias CosmoHost.Continuum.Driver
  alias CosmoHost.Harness
  alias CosmoHost.Telemetry

  @manifest_version "1.0.0"
  @risk_order %{"low" => 0, "medium" => 1, "high" => 2}

  def manifest_version, do: @manifest_version

  # ------------------------------------------------------------------
  # The state mapping (design §3.4) — pure, exhaustively tested.

  @doc """
  Map a Swarm task state to `{kernel_state, via_event}` — the kernel
  state the unit's node must be in, and the event that takes it
  there (`nil` when the mapping is a position inside a state, not a
  transition). All fourteen Swarm states are mapped; an unmapped
  state raises — a shape this model does not know is a defect to
  surface, not a state to guess at.
  """
  def state_map("CREATED"), do: {"proposed", nil}
  def state_map("VALIDATED"), do: {"proposed", nil}
  def state_map("PLANNED"), do: {"proposed", nil}
  def state_map("CLAIMED"), do: {"active", "ACTIVATE"}
  def state_map("IN_PROGRESS"), do: {"active", "ACTIVATE"}
  def state_map("IN_REVIEW"), do: {"active", nil}
  def state_map("APPROVED"), do: {"active", nil}
  def state_map("DONE"), do: {"landed", "LAND"}
  def state_map("BLOCKED"), do: {"held", "BLOCK"}
  def state_map("CHANGES_REQUESTED"), do: {"held", "HOLD"}
  def state_map("ESCALATED"), do: {"gated", "GATE"}
  def state_map("FAILED"), do: {"held", "HOLD"}
  def state_map("RETRY"), do: {"held", nil}
  def state_map("CANCELLED"), do: {"held", nil}

  def state_map(other),
    do: raise(ArgumentError, "unmapped swarm state #{inspect(other)} — non-convergent shape")

  # ------------------------------------------------------------------
  # Manifest

  @doc """
  Validate a pool manifest (version 1.0.0): identity fields present,
  at least one unit, every unit inside the pool's risk ceiling and
  carrying the dispatch shape's required fields.
  """
  def validate_manifest(manifest) when is_map(manifest) do
    cond do
      manifest["manifest_version"] != @manifest_version ->
        {:error, "manifest_version must be #{@manifest_version}"}

      not present?(manifest["pool_id"]) ->
        {:error, "pool_id is required"}

      not present?(manifest["correlation_id"]) ->
        {:error, "correlation_id is required"}

      not present?(manifest["prefix"]) ->
        {:error, "prefix is required"}

      not (is_list(manifest["units"]) and manifest["units"] != []) ->
        {:error, "units must be a non-empty list"}

      true ->
        ceiling = manifest["risk_ceiling"] || "low"

        Enum.find_value(manifest["units"], :ok, fn unit ->
          cond do
            not present?(unit["suffix"]) ->
              {:error, "every unit needs a suffix"}

            not present?(unit["capability"]) ->
              {:error, "unit #{unit["suffix"]}: capability required"}

            not present?(unit["agent_id"]) ->
              {:error, "unit #{unit["suffix"]}: agent_id required"}

            not present?(unit["title"]) ->
              {:error, "unit #{unit["suffix"]}: title required"}

            @risk_order[unit["risk_class"] || "low"] > @risk_order[ceiling] ->
              {:error,
               "unit #{unit["suffix"]} risk #{unit["risk_class"]} exceeds pool ceiling #{ceiling}"}

            true ->
              nil
          end
        end)
        |> case do
          :ok -> {:ok, manifest}
          {:error, _} = error -> error
        end
    end
  end

  def validate_manifest(_), do: {:error, "manifest must be an object"}

  defp present?(value), do: is_binary(value) and value != ""

  # ------------------------------------------------------------------
  # Pool operations

  @doc "The continuum node id for a unit: `<pool_id>/<suffix>`."
  def node_id(manifest, unit), do: manifest["pool_id"] <> "/" <> unit["suffix"]

  @doc "The Task Store id for a unit: `<prefix>-<suffix>`."
  def task_id(manifest, unit), do: manifest["prefix"] <> "-" <> unit["suffix"]

  @doc """
  Open a pool: propose every unit's node on the pool graph, dispatch
  every unit into the Task Store exactly once, and record each
  `node_id ↔ task_id` binding in a ledger receipt. Returns the
  bindings the later legs steer by.
  """
  def open_pool(manifest) do
    with {:ok, manifest} <- validate_manifest(manifest) do
      bindings =
        Enum.map(manifest["units"], fn unit ->
          node = node_id(manifest, unit)

          with {:ok, _} <-
                 Harness.propose(manifest["pool_id"], unit["suffix"], unit["title"], "omega-host"),
               {:ok, dispatched} <-
                 SwarmOps.dispatch(unit, manifest["correlation_id"], manifest["prefix"]),
               :ok <- record_binding(manifest, unit, dispatched["task_id"]) do
            %{
              "unit" => unit["suffix"],
              "node_id" => node,
              "task_id" => dispatched["task_id"],
              "state" => "proposed"
            }
          else
            {:error, reason} ->
              %{"unit" => unit["suffix"], "node_id" => node, "error" => to_string(reason)}

            {:refused, why} ->
              %{"unit" => unit["suffix"], "node_id" => node, "error" => "refused: " <> why}
          end
        end)

      Telemetry.record(
        "workpool.open",
        "ok",
        "pool=#{manifest["pool_id"]} units=#{length(bindings)}",
        manifest["pool_id"]
      )

      {:ok,
       %{
         "pool_id" => manifest["pool_id"],
         "correlation_id" => manifest["correlation_id"],
         "bindings" => bindings
       }}
    end
  end

  @doc """
  Claim a unit: Swarm PLANNED → CLAIMED → IN_PROGRESS (each with a
  reason), and the unit's node proposed → active.
  """
  def claim(manifest, binding) do
    task = binding["task_id"]
    node = binding["node_id"]

    with {:ok, _} <- SwarmOps.transition(task, "CLAIMED", "workpool claim by omega-host (Wave 5)"),
         {:ok, _} <-
           SwarmOps.transition(task, "IN_PROGRESS", "workpool execution started (omega-host)"),
         {:ok, _} <- Harness.activate(node) do
      Telemetry.record("workpool.claim", "ok", "task=#{task}", manifest["pool_id"])
      {:ok, %{"task_id" => task, "node_id" => node, "state" => "active"}}
    end
  end

  @doc """
  Block a unit: Swarm → BLOCKED with the reason; the node is held
  via BLOCK (origin recorded by the machine).
  """
  def block(manifest, binding, reason) do
    task = binding["task_id"]
    node = binding["node_id"]

    with {:ok, _} <- SwarmOps.transition(task, "BLOCKED", reason),
         {:ok, _} <- Harness.block(node, reason) do
      Telemetry.record(
        "workpool.block",
        "ok",
        "task=#{task} reason=#{reason}",
        manifest["pool_id"]
      )

      {:ok, %{"task_id" => task, "node_id" => node, "state" => "held"}}
    end
  end

  @doc """
  Release a blocked unit and RESUME its node to the recorded
  origin. The store's legal path out of BLOCKED runs through
  CLAIMED (its LEGAL_TRANSITIONS: BLOCKED → {PLANNED, CLAIMED,
  CANCELLED, ESCALATED}, CLAIMED → IN_PROGRESS; BLOCKED →
  IN_PROGRESS and BLOCKED → RETRY are both illegal — measured live
  in this wave), so the release walks BLOCKED → CLAIMED →
  IN_PROGRESS, each with the reason, and the node RESUMEs.
  """
  def release(manifest, binding, reason) do
    task = binding["task_id"]
    node = binding["node_id"]
    correlation = manifest["correlation_id"]

    with {:ok, row} <- SwarmOps.task_status(correlation, task),
         :ok <- release_walk(task, row["state"] || row["status"], reason),
         {:ok, _} <- Harness.resume(node) do
      Telemetry.record("workpool.release", "ok", "task=#{task}", manifest["pool_id"])
      {:ok, %{"task_id" => task, "node_id" => node, "state" => "active"}}
    end
  end

  defp release_walk(task, "BLOCKED", reason) do
    with {:ok, _} <- SwarmOps.transition(task, "CLAIMED", reason),
         {:ok, _} <- SwarmOps.transition(task, "IN_PROGRESS", reason) do
      :ok
    end
  end

  defp release_walk(task, _state, reason) do
    case SwarmOps.transition(task, "IN_PROGRESS", reason) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc """
  Complete a unit and land it — the four-part evidence chain
  (design §3.5), all four required:

    1. ingest the executing session's `task.result` v1 (state
       IN_REVIEW; the store's reconcile moves it to DONE);
    2. the task reads DONE via `swarm_status`;
    3. the correlation's X6 verdict is present via `swarm_verify`;
    4. the harness writes its receipt and LANDs the node through
       the two-layer evidence guard with that receipt as the ref.
  """
  def complete(manifest, binding, result) do
    task = binding["task_id"]
    node = binding["node_id"]
    correlation = manifest["correlation_id"]

    with {:ok, _ingested} <- SwarmOps.ingest(task, result),
         {:ok, row} <- fetch_task(correlation, task),
         :ok <- require_done(task, row),
         {:ok, verdict} <- SwarmOps.verify(correlation),
         :ok <- require_verdict(correlation, verdict),
         {:ok, receipt_id} <- harness_receipt(manifest, binding, verdict),
         {:ok, landed} <- Harness.land(node, "ledger://receipts/" <> receipt_id) do
      Telemetry.record(
        "workpool.land",
        "ok",
        "task=#{task} receipt=#{receipt_id}",
        manifest["pool_id"]
      )

      {:ok,
       %{
         "task_id" => task,
         "node_id" => node,
         "task_state" => "DONE",
         "verify_present" => true,
         "evidence_ref" => "ledger://receipts/" <> receipt_id,
         "landed" => landed
       }}
    end
  end

  defp fetch_task(correlation, task) do
    case SwarmOps.task_status(correlation, task) do
      {:ok, row} -> {:ok, row}
      :none -> {:error, "task #{task} not found under correlation #{correlation}"}
      {:error, _} = error -> error
    end
  end

  defp require_done(task, row) do
    state = row["state"] || row["status"]

    if state == "DONE" do
      :ok
    else
      {:error, "task #{task} reads #{inspect(state)}, not DONE — the unit does not land"}
    end
  end

  defp require_verdict(correlation, verdict) do
    if is_binary(verdict) and String.contains?(verdict, "proof verdict for " <> correlation) do
      :ok
    else
      {:error, "no X6 proof verdict present for #{correlation} — the unit does not land"}
    end
  end

  # The harness's own receipt for the landing (chain part 3): cites
  # the task, the correlation, and the verdict's presence.
  defp harness_receipt(manifest, binding, verdict) do
    id =
      "rcpt-wp-" <>
        String.downcase(binding["unit"]) <>
        "-" <> (:crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower))

    first_line = verdict |> String.split("\n") |> hd()

    detail =
      "workpool unit landed: task_id=#{binding["task_id"]} correlation=#{manifest["correlation_id"]} " <>
        "swarm_state=DONE verify=#{first_line}"

    case Driver.seed_receipt(id, "workpool.land", "done", detail, manifest["correlation_id"]) do
      {:ok, _} -> {:ok, id}
      {:error, _} = error -> error
    end
  end

  defp record_binding(manifest, unit, task) do
    id =
      "wp-bind-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    detail =
      "node_id=#{node_id(manifest, unit)} task_id=#{task} correlation=#{manifest["correlation_id"]}"

    case Driver.seed_receipt(id, "workpool.dispatch", "dispatched", detail, manifest["pool_id"]) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end
end
