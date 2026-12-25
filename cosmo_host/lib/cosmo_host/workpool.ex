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
  alias CosmoHost.Continuum.{Driver, Ledger}
  alias CosmoHost.Harness
  alias CosmoHost.SafeText
  alias CosmoHost.Telemetry

  require Logger

  @manifest_version "1.0.0"
  @risk_order %{"low" => 0, "medium" => 1, "high" => 2}
  # Ids become flow subjects, node ids, task ids and script arguments: no
  # whitespace, dots or slashes.
  @id_pattern ~r/\A[A-Za-z0-9_-]+\z/
  @dispatch_tool "workpool.dispatch"
  @bindings_limit 10_000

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
  `pool_id`, `correlation_id`, `prefix` and unit suffixes made of
  letters, digits, `_` and `-`,
  at least one unit, suffixes unique, a known risk ceiling, every unit
  inside it and carrying the dispatch shape's required fields.
  """
  def validate_manifest(manifest) when is_map(manifest) do
    ceiling = manifest["risk_ceiling"] || "low"

    cond do
      manifest["manifest_version"] != @manifest_version ->
        {:error, "manifest_version must be #{@manifest_version}"}

      not present?(manifest["pool_id"]) ->
        {:error, "pool_id is required"}

      not id?(manifest["pool_id"]) ->
        {:error, "pool_id may hold only letters, digits, _ and -"}

      not present?(manifest["correlation_id"]) ->
        {:error, "correlation_id is required"}

      not id?(manifest["correlation_id"]) ->
        {:error, "correlation_id may hold only letters, digits, _ and -"}

      not present?(manifest["prefix"]) ->
        {:error, "prefix is required"}

      not id?(manifest["prefix"]) ->
        {:error, "prefix may hold only letters, digits, _ and -"}

      not (is_list(manifest["units"]) and manifest["units"] != [] and
               Enum.all?(manifest["units"], &is_map/1)) ->
        {:error, "units must be a non-empty list of objects"}

      not Map.has_key?(@risk_order, ceiling) ->
        {:error, "risk_ceiling must be low, medium or high"}

      true ->
        units = manifest["units"]

        case Enum.find_value(units, &unit_error(&1, ceiling)) || repeated_suffix(units) do
          nil -> {:ok, manifest}
          why -> {:error, why}
        end
    end
  end

  def validate_manifest(_), do: {:error, "manifest must be an object"}

  defp repeated_suffix(units) do
    if length(Enum.uniq_by(units, & &1["suffix"])) != length(units),
      do: "unit suffixes must be unique"
  end

  defp unit_error(unit, ceiling) do
    cond do
      not present?(unit["suffix"]) ->
        "every unit needs a suffix"

      not id?(unit["suffix"]) ->
        "unit suffix may hold only letters, digits, _ and -"

      not present?(unit["capability"]) ->
        "unit #{unit["suffix"]}: capability required"

      not present?(unit["agent_id"]) ->
        "unit #{unit["suffix"]}: agent_id required"

      not present?(unit["title"]) ->
        "unit #{unit["suffix"]}: title required"

      @risk_order[unit["risk_class"] || "low"] > @risk_order[ceiling] ->
        "unit #{unit["suffix"]} risk #{unit["risk_class"]} exceeds pool ceiling #{ceiling}"

      true ->
        nil
    end
  end

  defp id?(value), do: is_binary(value) and Regex.match?(@id_pattern, value)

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

  A unit already bound by an earlier call is not dispatched again
  (`"already_dispatched"`). Units that failed carry `"error"` in their
  binding and are named in `"failed"`; a unit whose binding receipt is
  unreadable fails that way and is not dispatched. When every unit
  failed, or the receipts cannot be fetched, the call returns
  `{:error, reason}`.

  `deps` replaces the collaborator modules `harness`, `swarm`, `driver`
  and `ledger`.
  """
  def open_pool(manifest, deps \\ []) do
    with {:ok, manifest} <- validate_manifest(manifest),
         {:ok, bound} <- existing_bindings(manifest, deps) do
      bindings =
        Enum.map(manifest["units"], fn unit ->
          case Map.fetch(bound, node_id(manifest, unit)) do
            {:ok, :unreadable} ->
              %{
                "unit" => unit["suffix"],
                "node_id" => node_id(manifest, unit),
                "error" => "its binding receipt is unreadable, so it was not dispatched again"
              }

            {:ok, task} ->
              %{
                "unit" => unit["suffix"],
                "node_id" => node_id(manifest, unit),
                "task_id" => task,
                "already_dispatched" => true
              }

            :error ->
              open_unit(manifest, unit, deps)
          end
        end)

      errors = Enum.filter(bindings, &Map.has_key?(&1, "error"))

      outcome =
        cond do
          errors == [] -> "ok"
          length(errors) == length(bindings) -> "failed"
          true -> "partial"
        end

      Telemetry.record(
        "workpool.open",
        outcome,
        "pool=#{manifest["pool_id"]} units=#{length(bindings)} failed=#{length(errors)}",
        manifest["pool_id"]
      )

      if outcome == "failed" do
        why = Enum.map_join(errors, "; ", &"unit #{&1["unit"]}: #{&1["error"]}")
        {:error, "workpool open: no unit was opened — " <> why}
      else
        {:ok,
         %{
           "pool_id" => manifest["pool_id"],
           "correlation_id" => manifest["correlation_id"],
           "bindings" => bindings,
           "failed" => Enum.map(errors, & &1["unit"])
         }}
      end
    end
  end

  # `%{node_id => task_id | :unreadable}` from the pool's binding receipts.
  defp existing_bindings(manifest, deps) do
    ledger = Keyword.get(deps, :ledger, Ledger)

    case ledger.receipts_for_correlation(manifest["pool_id"], @bindings_limit) do
      {:ok, receipts} ->
        {:ok, Enum.reduce(receipts, %{}, &add_binding/2)}

      {:error, reason} ->
        {:error, "workpool open: cannot read existing bindings: " <> SafeText.reason(reason)}
    end
  end

  # A readable receipt wins over an unreadable one for the same node.
  defp add_binding(%{"tool" => @dispatch_tool, "detail" => detail}, bound) do
    case read_binding(detail) do
      {node, :unreadable} ->
        warn_unreadable(detail)
        Map.put_new(bound, node, :unreadable)

      {node, task} ->
        Map.put(bound, node, task)

      # It names no unit to hold back; the store reuses an identical plan.
      nil ->
        warn_unreadable(detail)
        bound
    end
  end

  defp add_binding(_receipt, bound), do: bound

  defp warn_unreadable(detail) do
    Logger.warning(
      "workpool open: unreadable binding receipt: " <>
        inspect(detail, limit: 20, printable_limit: 200)
    )
  end

  defp read_binding("{" <> _ = detail) do
    case Jason.decode(detail) do
      {:ok, %{"node_id" => node} = saved} when is_binary(node) ->
        {node, readable_task(saved["task_id"])}

      _ ->
        nil
    end
  end

  # The earlier text form. The task id is taken up to the last ` correlation=`,
  # so one carrying that text itself reads as unreadable, not as a shorter id.
  defp read_binding(detail) do
    case Regex.run(~r/\Anode_id=(\S+)(?: task_id=(.*) correlation=)?/s, detail) do
      [_, node, task] -> {node, readable_task(task)}
      [_, node] -> {node, :unreadable}
      nil -> nil
    end
  end

  defp readable_task(task), do: if(id?(task), do: task, else: :unreadable)

  # A unit dispatched but left unbound is safe to dispatch again: the store keys
  # its task `<prefix>-<suffix>` and reuses an identical plan, refusing a changed
  # one, so the retry only records the missing binding.
  defp open_unit(manifest, unit, deps) do
    harness = Keyword.get(deps, :harness, Harness)
    swarm = Keyword.get(deps, :swarm, SwarmOps)
    failed = %{"unit" => unit["suffix"], "node_id" => node_id(manifest, unit)}

    with {:ok, _} <-
           harness.propose(manifest["pool_id"], unit["suffix"], unit["title"], "omega-host"),
         {:ok, %{"task_id" => task}} <-
           swarm.dispatch(unit, manifest["correlation_id"], manifest["prefix"]) do
      case record_binding(manifest, unit, task, deps) do
        :ok ->
          %{
            "unit" => unit["suffix"],
            "node_id" => node_id(manifest, unit),
            "task_id" => task,
            "state" => "proposed"
          }

        {:error, reason} ->
          Map.merge(failed, %{
            "task_id" => task,
            "error" => "dispatched, but the binding was not recorded: " <> SafeText.reason(reason)
          })
      end
    else
      {:error, reason} -> Map.put(failed, "error", SafeText.reason(reason))
      {:refused, why} -> Map.put(failed, "error", "refused: " <> SafeText.reason(why))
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
  def release(manifest, binding, reason, deps \\ []) do
    task = binding["task_id"]
    node = binding["node_id"]
    correlation = manifest["correlation_id"]
    harness = Keyword.get(deps, :harness, Harness)
    swarm = Keyword.get(deps, :swarm, SwarmOps)

    with {:ok, row} <- fetch_task(swarm, correlation, task),
         :ok <- release_walk(swarm, task, row["state"] || row["status"], reason),
         {:ok, _} <- harness.resume(node) do
      Telemetry.record("workpool.release", "ok", "task=#{task}", manifest["pool_id"])
      {:ok, %{"task_id" => task, "node_id" => node, "state" => "active"}}
    end
  end

  defp release_walk(swarm, task, "BLOCKED", reason) do
    with {:ok, _} <- swarm.transition(task, "CLAIMED", reason),
         {:ok, _} <- swarm.transition(task, "IN_PROGRESS", reason) do
      :ok
    end
  end

  defp release_walk(swarm, task, _state, reason) do
    case swarm.transition(task, "IN_PROGRESS", reason) do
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
         {:ok, row} <- fetch_task(SwarmOps, correlation, task),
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

  defp fetch_task(swarm, correlation, task) do
    case swarm.task_status(correlation, task) do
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
    if String.contains?(verdict, "proof verdict for " <> correlation) do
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

  defp record_binding(manifest, unit, task, deps) do
    driver = Keyword.get(deps, :driver, Driver)

    id =
      "wp-bind-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    detail =
      Jason.encode!(%{
        "node_id" => node_id(manifest, unit),
        "task_id" => task,
        "correlation_id" => manifest["correlation_id"]
      })

    case driver.seed_receipt(id, @dispatch_tool, "dispatched", detail, manifest["pool_id"]) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end
end
