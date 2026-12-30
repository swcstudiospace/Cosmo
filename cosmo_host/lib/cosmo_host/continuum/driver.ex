defmodule CosmoHost.Continuum.Driver do
  @moduledoc """
  The host driver (kernel SPEC §6): the discipline that turns machine
  transitions into continuum record. For each transition, in order:

    1. for `LAND`, resolve the evidence ref in the ledger and apply
       the graph's evidence policy (`CosmoHost.Learning.LandGuard`)
       *before* touching the node process — refuse without sending if
       either fails;
    2. inside the node's process (one transition at a time per node),
       compute the next machine;
    3. if the machine refused, stop: a refusal, named in the run
       record, never mirrored as a transition — but recorded as a
       receipt (50-upgrades W3, L-06: the Phases model's refusal
       recording), so a node's boundary pressure is visible in the
       ledger, not only in the caller's result;
    4. insert the transition row into the ledger, with `seq` taken
       from the next machine — if this fails the node does not move;
    5. publish the transition to the flow;
    6. persist the node's snapshot.

  Once the row is in the ledger the transition has happened: a failed
  publish is queued for republish and a failed snapshot is retried by
  the node, and the record says so (`"publish_pending"`,
  `"snapshot_pending"`).

  `drive/1` runs a whole scenario (the reference driver's shape:
  `{graph_id, title, owner, nodes: [{id, title, events: [...]}]}`),
  idempotent by ledger check — a node that already has transitions in
  the ledger is skipped, never double-driven. Events marked
  `expect_refusal` are attempted, verified refused, and recorded as
  refusals (the conformance kit's contract); one that lands is a
  conformance violation and fails the drive loudly.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Attempts, Dormancy, Flow, Lease, Ledger, Machine, Node}
  alias CosmoHost.Learning.LandGuard

  require Logger

  @default_mirror %{
    insert: &Ledger.insert_transition/5,
    publish: &Flow.publish_transition/3,
    republish: &Flow.republish_later/3,
    snapshot: &Ledger.upsert_snapshot/3
  }

  # ------------------------------------------------------------------
  # Receipts + graph registry

  def seed_receipt(receipt_id, tool, outcome, detail, correlation \\ "") do
    with :ok <- Ledger.seed_receipt(receipt_id, tool, outcome, detail, correlation) do
      {:ok,
       %{
         "receipt" => receipt_id,
         "resolves" =>
           Ledger.resolve_evidence("ledger://receipts/" <> receipt_id) != :unresolvable
       }}
    end
  end

  # ------------------------------------------------------------------
  # One transition (SPEC §6)

  @doc """
  Drive one event on one node under the §6 discipline.

  Returns `{:ok, record}`, `{:refused, why}` (evidence unresolved, or
  the machine refused — nothing was mirrored either way), or
  `{:error, reason}`. `{:error, :invalid_node_id}` when `node_id` is
  not a `CosmoHost.Continuum.valid_id?/1` id.
  `{:error, {:snapshot_stale, node_id}}` means the ledger is ahead of
  the node's snapshot and its rows do not replay, so no seq can safely
  be assigned. `{:error, {:mirror_failed, event, reason}}` is loud,
  never silent: the ledger insert failed and the node did not move. A
  publish or snapshot failure after the insert returns `{:ok, record}`
  with `"publish_pending"` / `"snapshot_pending"` set.

  `opts[:mirror]` replaces any of the `:insert`, `:publish`,
  `:republish` and `:snapshot` functions (test seam).
  """
  @spec transition(String.t(), map(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def transition(node_id, event, opts \\ []) do
    case transition_with_seq(node_id, event, opts) do
      {:ok, record, _seq} -> {:ok, record}
      other -> other
    end
  end

  @doc """
  `transition/3`, also returning the ledger `seq` assigned to this
  very transition (reading the node afterwards could observe a later
  one). Refusals and errors are those of `transition/3`.
  """
  @spec transition_with_seq(String.t(), map(), keyword()) ::
          {:ok, map(), pos_integer()} | {:refused, String.t()} | {:error, term()}
  def transition_with_seq(node_id, event, opts \\ []) do
    event = normalize_event(event)
    mirror = Map.merge(@default_mirror, Keyword.get(opts, :mirror, %{}))

    result =
      with :ok <- check_node_id(node_id),
           :ok <- land_precheck(event, node_id),
           {:ok, _pid} <- Node.ensure_node(node_id),
           :ok <- close_legality(event, node_id),
           :ok <- close_precheck(event, node_id, opts, mirror),
           :ok <- future_at_check(event),
           :ok <- lease_precheck(event, node_id),
           :ok <- dormant_precheck(event, node_id),
           :ok <- budget_precheck(event, node_id) do
        case Node.transition(node_id, event, &mirror(mirror, node_id, event, &1, &2)) do
          {:refused, state} ->
            {:refused, "machine refused #{event["type"]} in state #{state}", state}

          {:error, {:snapshot_unavailable, _} = reason} ->
            {:error, {:mirror_failed, event["type"], reason}}

          result ->
            result
        end
      end

    case result do
      {:refused, why, state} ->
        record_refusal(node_id, event, state, why)
        {:refused, why}

      {:refused, why} ->
        record_refusal(node_id, event, nil, why)
        {:refused, why}

      {:error, {:mirror_failed, type, reason}} = error ->
        record_failed_attempt(node_id, type, reason, opts)
        error

      other ->
        other
    end
  end

  # EC-2 (edge-case fixes W2): a transition step that failed at the
  # mirror was attempted and the node did not move — that is a
  # failed attempt of a step, and it is counted
  # (CosmoHost.Continuum.Attempts). Identical failures at the
  # budget force the node into a budget HOLD, so a step whose
  # mirror keeps failing identically stops spinning instead of
  # retrying forever. Best-effort, like refusal recording: the
  # attempt record never changes the step's own result, and its
  # failure is logged, never silent. The caller's mirror seam is
  # dropped from the attempt's options, so a budget HOLD the
  # attempt forces commits through the real mirror — never through
  # the seam that just failed.
  defp record_failed_attempt(node_id, type, reason, opts) do
    if Ledger.enabled?() and Keyword.get(opts, :attempts, true) do
      # The record's outcome is not the step's result — but it is
      # never silent either (review F-9 on PR #423): a budget
      # exhaustion, and above all a forced HOLD that itself failed
      # to land, is logged with its result, as is a failure to
      # record at all.
      case Attempts.record(node_id, "transition:" <> type, reason, Keyword.drop(opts, [:mirror])) do
        {:budget_exhausted, fp, n, {:ok, _record}} ->
          Logger.warning(
            "continuum driver: attempt budget exhausted for #{node_id} " <>
              "(fingerprint #{fp}, attempt #{n}) — node budget-held (EC-2)"
          )

        {:budget_exhausted, fp, n, hold_result} ->
          Logger.warning(
            "continuum driver: attempt budget exhausted for #{node_id} " <>
              "(fingerprint #{fp}, attempt #{n}) but the forced HOLD did not land: " <>
              "#{inspect(hold_result)} (EC-2)"
          )

        {:error, record_error} ->
          Logger.warning(
            "continuum driver: attempt record failed for #{node_id}: #{inspect(record_error)}"
          )

        _other ->
          :ok
      end
    end

    :ok
  rescue
    error ->
      Logger.warning(
        "continuum driver: attempt record raised for #{node_id}: #{Exception.message(error)}"
      )

      :ok
  catch
    :exit, reason ->
      Logger.warning("continuum driver: attempt record exit for #{node_id}: #{inspect(reason)}")
      :ok
  end

  # EC-2: a budget hold returns only via REPROPOSE with a changed
  # approach — RESUME would return the node to the very step that
  # exhausted its budget, unchanged. The refusal names the recorded
  # reason so the holder of the node can see the fingerprint it
  # must change away from.
  defp budget_precheck(%{"type" => "RESUME"}, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      if Attempts.budget_hold?(machine) do
        {:refused,
         "node #{node_id} is held by the attempt budget " <>
           "(#{Machine.context(machine)["holdReason"]}); return is only via REPROPOSE " <>
           "with a changed approach"}
      else
        :ok
      end
    end
  end

  defp budget_precheck(_event, _node_id), do: :ok

  # L-06: record a refusal as a receipt (Ledger.record_refusal/5) —
  # a first-class crossing-attempt, never a transition. Best-effort
  # by design, like the post-commit repairs below: the refusal's own
  # result never changes because its record could not be written;
  # the failure is logged, never silent.
  defp record_refusal(node_id, event, state, why) do
    case Ledger.record_refusal(node_id, event["type"], state, why, event["at"]) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "continuum driver: refusal record failed for #{node_id}: #{inspect(reason)}"
        )

        :ok
    end
  rescue
    error ->
      Logger.warning(
        "continuum driver: refusal record raised for #{node_id}: #{Exception.message(error)}"
      )

      :ok
  catch
    :exit, reason ->
      Logger.warning("continuum driver: refusal record exit for #{node_id}: #{inspect(reason)}")
      :ok
  end

  defp check_node_id(node_id),
    do: if(Continuum.valid_id?(node_id), do: :ok, else: {:error, :invalid_node_id})

  # The parent-close rule (edge-case fixes W1, EC-8): a node with live
  # children cannot be closed over them — the census specimen was a
  # zombie left as the parent of a live lane. The rule binds both
  # closing verbs, LAND and STOP (the reaper's close included: the
  # reaper names `reparentTo` itself). The event must name
  # `reparentTo` (a node id, or "" for no parent); each live child is
  # REPARENTed first, recorded, and only then does the close proceed.
  # Without the key the close is refused with the children named.
  # `reparentTo` may not be the closing node itself, nor one of the
  # live children being reparented (that would leave the children
  # parented into the closing subtree). The LAND evidence check runs
  # before this precheck, so a LAND refused on evidence grounds has
  # reparented nothing (review F-2/F-3/F-7 on PR #418).
  # Before any child is reparented, the close itself must be legal
  # for the node's current state: a dry run of the pure machine on a
  # copy. A LAND from proposed or a STOP from held refuses here, with
  # nothing reparented — a refused transition changes nothing,
  # children included (review F-26/F-34 on PR #418).
  defp close_legality(%{"type" => type} = event, node_id) when type in ["LAND", "STOP"] do
    with {:ok, machine} <- Node.read(node_id) do
      case Machine.send(machine, event) do
        {:ok, _next, _record} -> :ok
        :refused -> {:refused, "machine refused #{type} in state #{Machine.state(machine)}"}
      end
    end
  end

  defp close_legality(_event, _node_id), do: :ok

  defp close_precheck(%{"type" => type} = event, node_id, opts, mirror)
       when type in ["LAND", "STOP"] do
    case Lease.live_children(node_id, opts) do
      {:ok, []} ->
        :ok

      {:ok, children} ->
        target = event["reparentTo"]

        cond do
          not Map.has_key?(event, "reparentTo") ->
            {:refused,
             "node #{node_id} has live children (#{Enum.join(children, ", ")}): " <>
               "reparent them first or name reparentTo on the #{type}"}

          target == node_id or target in children ->
            {:refused,
             "reparentTo #{inspect(target)} cannot receive the live children of " <>
               "#{node_id}: it is the closing node or one of those children"}

          true ->
            case reparent_target_check(target, node_id) do
              :ok -> reparent_children(children, target || "", node_id, opts, mirror)
              refused -> refused
            end
        end

      {:error, reason} ->
        {:error, {:children_unreadable, reason}}
    end
  end

  defp close_precheck(_event, _node_id, _opts, _mirror), do: :ok

  # The lease prechecks (edge-case fixes W1; review F-9/F-11 on
  # PR #418): the generic Driver path enforces the same holder rules
  # as the Lease surface, so a direct Driver caller cannot bypass
  # them. HEARTBEAT renews only for the recorded holder; EXPIRE fires
  # only when the lease has actually lapsed at the event's `at`;
  # TRANSFER, when it names its caller in `holder`, must name the
  # recorded holder. Other events pass.
  # Lease-issuing events may not carry a timestamp more than two
  # minutes in the future: a forged future `at` would push the lease
  # expiry (and the record's last activity, for the reaper) beyond
  # every sweeper's reach (review F-42/F-50 on PR #418).
  defp future_at_check(%{"type" => type} = event)
       when type in [
              "ACTIVATE",
              "ADOPT",
              "TRANSFER",
              "HEARTBEAT",
              "GATE_APPROVE",
              "RESUME",
              "DORMANT",
              "WAKE",
              "CHECKIN"
            ] do
    case DateTime.from_iso8601(event["at"] || "") do
      {:ok, at, _offset} ->
        if DateTime.compare(at, DateTime.add(DateTime.utc_now(), 120, :second)) == :gt do
          {:refused, "event timestamp #{event["at"]} is in the future; refused"}
        else
          :ok
        end

      _ ->
        :ok
    end
  end

  defp future_at_check(_event), do: :ok

  defp lease_precheck(%{"type" => "HEARTBEAT"} = event, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      cond do
        Machine.state(machine) != "active" ->
          {:refused, "heartbeat on a #{Machine.state(machine)} node (#{node_id})"}

        Lease.holder(machine) != event["holder"] ->
          {:refused,
           "heartbeat from #{inspect(event["holder"])} refused: #{node_id} is held by " <>
             "#{inspect(Lease.holder(machine))}"}

        true ->
          :ok
      end
    end
  end

  defp lease_precheck(%{"type" => "EXPIRE"} = _event, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      # Lapse is judged at the host's own now — never at a
      # caller-supplied `at`, which a direct caller could forge into
      # the future to orphan a live lease (review F-27/F-32 on
      # PR #418). 1.3.0: the same event orphans a dormant node whose
      # check-in cadence has lapsed — judged the same way, at the
      # host's own now, by the dormancy leg's rule.
      cond do
        Lease.expired?(machine, DateTime.utc_now()) ->
          :ok

        Dormancy.due?(machine, DateTime.utc_now()) ->
          :ok

        Machine.state(machine) == "dormant" ->
          {:refused, "check-in cadence on #{node_id} has not lapsed; EXPIRE refused"}

        true ->
          {:refused, "lease on #{node_id} has not lapsed; EXPIRE refused"}
      end
    end
  end

  defp lease_precheck(%{"type" => "TRANSFER"} = event, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      # The caller must name the recorded holder: an unnamed TRANSFER
      # is not a recorded succession, it is a seizure (review F-33
      # on PR #418). Lease.transfer/4 names it from its own read.
      if Lease.holder(machine) == event["holder"] do
        :ok
      else
        {:refused,
         "transfer by #{inspect(event["holder"])} refused: #{node_id} is held by " <>
           "#{inspect(Lease.holder(machine))}"}
      end
    end
  end

  # A REPARENT may not close a parent cycle: walking the new parent's
  # recorded ancestry (snapshots) must not reach this node. With the
  # ledger disabled there is no ancestry to walk and the machine's
  # self-parent refusal is the guard (review F-12 on PR #418).
  defp lease_precheck(%{"type" => "REPARENT"} = event, node_id) do
    new_parent = event["newParent"]

    cond do
      not (is_binary(new_parent) and new_parent != "") ->
        :ok

      not Ledger.enabled?() ->
        :ok

      true ->
        case Lease.ancestor_check(new_parent, node_id) do
          {:ok, true} ->
            {:refused, "reparenting #{node_id} under #{new_parent} would close a parent cycle"}

          {:ok, false} ->
            :ok

          # An ancestry that cannot be read cannot be proven
          # acyclic: fail closed (review F-47 on PR #418).
          {:error, reason} ->
            {:error, {:ancestry_unreadable, new_parent, reason}}
        end
    end
  end

  defp lease_precheck(_event, _node_id), do: :ok

  # The dormancy prechecks (edge-case fixes W3, EC-7): the generic
  # Driver path names the dormancy refusals, as the lease prechecks
  # name theirs, so a direct Driver caller meets the same reasons
  # as a Dormancy-surface caller. The machine's own payload guard
  # refuses identically underneath (a DORMANT without its claim is
  # refused at both layers, like a LAND without evidence).
  defp dormant_precheck(%{"type" => "DORMANT"} = event, node_id) do
    cond do
      not (is_binary(event["wakeCondition"]) and event["wakeCondition"] != "") ->
        {:refused,
         "dormancy for #{node_id} requires a named wake condition (EC-7): " <>
           "a node may enter dormant only with the condition that will wake it recorded"}

      Map.has_key?(event, "checkinSeconds") and
          not (is_integer(event["checkinSeconds"]) and
                   event["checkinSeconds"] in 1..(30 * 24 * 3_600)) ->
        {:refused,
         "check-in cadence #{inspect(event["checkinSeconds"])} for #{node_id} is not a usable " <>
           "duration (1 s..30 days); dormancy without a cadence is the ambiguity EC-7 removes"}

      true ->
        :ok
    end
  end

  defp dormant_precheck(%{"type" => "CHECKIN"}, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      if Machine.state(machine) == "dormant" do
        :ok
      else
        {:refused,
         "check-in on a #{Machine.state(machine)} node (#{node_id}): only a dormant node checks in"}
      end
    end
  end

  defp dormant_precheck(%{"type" => "WAKE"}, node_id) do
    with {:ok, machine} <- Node.read(node_id) do
      if Machine.state(machine) == "dormant" do
        :ok
      else
        {:refused,
         "wake on a #{Machine.state(machine)} node (#{node_id}): only a dormant node wakes"}
      end
    end
  end

  defp dormant_precheck(_event, _node_id), do: :ok

  # The named new parent must be a node in the same graph, and —
  # when the ledger can say — an existing record (review F-36 on
  # PR #418).
  defp reparent_target_check(target, node_id) do
    cond do
      not is_binary(target) or target == "" ->
        :ok

      Continuum.graph_of(target) != Continuum.graph_of(node_id) ->
        {:refused, "reparentTo #{target} is not in the graph of #{node_id}"}

      Ledger.enabled?() ->
        case Ledger.fetch_snapshot(target) do
          {:ok, _snapshot} -> :ok
          _other -> {:refused, "reparentTo #{target} does not name a known node"}
        end

      true ->
        :ok
    end
  end

  defp reparent_children(children, new_parent, parent_id, opts, mirror) do
    child_opts = Keyword.put(opts, :mirror, mirror)

    Enum.reduce_while(children, :ok, fn child_id, :ok ->
      event = %{
        "type" => "REPARENT",
        "newParent" => new_parent,
        "reason" => "reparented before the close of parent #{parent_id}"
      }

      case transition_with_seq(child_id, event, child_opts) do
        {:ok, _record, _seq} -> {:cont, :ok}
        {:refused, why} -> {:halt, {:refused, "reparenting #{child_id} refused: #{why}"}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # F-7: epoch-only LAND enforced at the driver layer too — a direct
  # Driver.transition/2 LAND for a currents stream/subscription/relay
  # node is refused before touching the node, not only in facades.
  # F-26: single epoch classification source (facade/target parsing),
  # anchored so a trailing newline cannot desync Driver from facade.
  defp currents_epoch?(node_id), do: CosmoHost.EventCurrents.epoch_node?(to_string(node_id))

  defp currents_non_epoch_land?(node_id),
    do:
      String.starts_with?(to_string(node_id), "event-currents/") and not currents_epoch?(node_id)

  defp land_precheck(%{"type" => "LAND", "evidenceRef" => ref}, node_id) do
    cond do
      currents_non_epoch_land?(node_id) ->
        {:refused, "only epoch nodes LAND in event currents (#{node_id})"}

      # F-4: a currents epoch LAND here must carry the same proven
      # checkpoint binding the facades enforce — resolvable evidence
      # alone never lands an epoch, bypassable or not.
      currents_epoch?(node_id) ->
        case CosmoHost.EventCurrents.Checkpoint.checkpoint_bound_status(node_id, ref) do
          :bound ->
            land_guard(node_id, ref)

          :unreadable ->
            {:error, {:evidence_unreadable, node_id}}

          :unbound ->
            {:refused, "no proven checkpoint bound to #{node_id} under this evidence ref"}
        end

      true ->
        case Ledger.lookup_evidence(ref) do
          {:ok, _receipt_id} -> land_guard(node_id, ref)
          :unresolvable -> {:refused, "evidence ref does not resolve"}
          {:error, _} -> {:error, {:evidence_unreadable, node_id}}
        end
    end
  end

  defp land_precheck(_event, _node_id), do: :ok

  defp land_guard(node_id, ref), do: LandGuard.check(node_id, ref)

  # The commit function of one transition, run inside the node process.
  # The ledger insert decides whether the node moves; after it, both
  # the publish and the snapshot are attempted and the first failure
  # is reported.
  defp mirror(mirror, node_id, event, machine, record) do
    seq = length(Machine.history(machine))
    graph_id = Continuum.graph_of(node_id)
    evidence_ref = if record["event"] == "LAND", do: event["evidenceRef"] || "", else: ""

    case attempt(fn -> mirror.insert.(node_id, graph_id, seq, record, evidence_ref) end) do
      :ok ->
        published = attempt(fn -> mirror.publish.(node_id, seq, record) end)
        saved = attempt(fn -> mirror.snapshot.(node_id, graph_id, machine) end)

        record =
          record
          |> pending("publish_pending", published, node_id, fn ->
            Node.queue_republish(mirror.republish, node_id, seq, record)
          end)
          |> pending("snapshot_pending", saved, node_id, fn ->
            Node.resave_snapshot_later(mirror.snapshot, graph_id)
          end)

        {:commit, {:ok, record, seq}}

      {:error, reason} ->
        {:abort, {:error, {:mirror_failed, record["event"], reason}}}
    end
  end

  defp pending(record, _flag, :ok, _node_id, _repair), do: record

  defp pending(record, flag, {:error, reason}, node_id, repair) do
    Logger.warning("continuum driver: #{node_id} committed with #{flag}: #{inspect(reason)}")

    repaired =
      attempt(fn ->
        repair.()
        :ok
      end)

    with {:error, failure} <- repaired do
      Logger.error("continuum driver: #{node_id} #{flag} repair not queued: #{inspect(failure)}")
    end

    Map.put(record, flag, true)
  end

  # A raise or call timeout in a mirror step must not take the node
  # process (and its committed state) down with it.
  defp attempt(step) do
    case step.() do
      :ok -> :ok
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  rescue
    error -> {:error, {:raised, Exception.message(error)}}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  # ------------------------------------------------------------------
  # Scenario driving (the reference driver's `drive` mode)

  @doc """
  Drive every node in a scenario. Returns
  `{:ok, %{"mode" => "drive", "results" => [...]}}` in the reference
  driver's output shape, or `{:error, message}` — a drive that hits a
  refusal it did not expect, or an expected refusal that lands, fails
  loudly and stops.
  """
  def drive(scenario) do
    graph_id = scenario["graph_id"]

    with :ok <- check_graph_id(graph_id),
         :ok <- Ledger.register_graph(graph_id, scenario["title"] || "", scenario["owner"] || "") do
      results =
        Enum.map(scenario["nodes"] || [], fn node_spec ->
          drive_node!(scenario, node_spec)
        end)

      {:ok,
       %{
         "mode" => "drive",
         "kernel" => Continuum.kernel_version(),
         "phase_machine" => Machine.version(),
         "results" => results
       }}
    end
  rescue
    e in RuntimeError -> {:error, e.message}
  end

  defp check_graph_id(graph_id) do
    if Continuum.valid_graph_id?(graph_id),
      do: :ok,
      else:
        {:error,
         "invalid graph_id #{inspect(graph_id)}: a non-empty string without whitespace or \"/\""}
  end

  defp drive_node!(scenario, node_spec) do
    node_id = node_spec["id"]
    validate_node_id!(node_id)

    case Ledger.ledger_count(node_id) do
      {:ok, count} when count > 0 ->
        %{"node" => node_id, "skipped" => "already in ledger"}

      {:ok, 0} ->
        {:ok, _pid} =
          Node.ensure_node(
            node_id,
            node_spec["title"] || node_id,
            node_spec["owner"] || scenario["owner"] || ""
          )

        driven =
          Enum.map(node_spec["events"] || [], fn raw_event ->
            drive_event!(node_id, raw_event)
          end)

        machine =
          case Node.read(node_id) do
            {:ok, machine} -> machine
            {:error, reason} -> raise "node #{node_id} unavailable: #{inspect(reason)}"
          end

        :ok = Ledger.upsert_snapshot(node_id, Continuum.graph_of(node_id), machine)

        %{
          "node" => node_id,
          "state" => Machine.state(machine),
          "history" => length(Machine.history(machine)),
          "driven" => driven
        }

      {:error, reason} ->
        raise RuntimeError, "ledger check failed for #{node_id}: #{inspect(reason)}"
    end
  end

  defp drive_event!(node_id, raw_event) do
    expect_refusal = raw_event["expect_refusal"] == true

    event =
      raw_event
      |> Map.delete("expect_refusal")
      |> normalize_event()

    if expect_refusal do
      attempt_refusal!(node_id, event)
    else
      case transition(node_id, event) do
        {:ok, record} ->
          record

        {:refused, why} ->
          raise RuntimeError,
                "refused #{event["type"]} for #{node_id} (not marked expect_refusal): #{why}"

        {:error, reason} ->
          raise RuntimeError, "mirror failed for #{node_id} #{event["type"]}: #{inspect(reason)}"
      end
    end
  end

  # Attempt the transition; verify it would NOT land; record the refusal
  # (refusals are never mirrored). The machine leg is a dry run on a copy, so a
  # violation never moves the node without a ledger row. The evidence leg comes
  # before the machine for LAND, as in the reference driver.
  defp attempt_refusal!(node_id, event) do
    refused = &%{"event" => event["type"], "refused" => true, "why" => &1}

    case land_precheck(event, node_id) do
      {:refused, why} ->
        refused.(why)

      {:error, _} ->
        raise RuntimeError, "evidence unreadable for #{node_id} (cannot prove refusal)"

      :ok ->
        machine =
          case Node.read(node_id) do
            {:ok, machine} -> machine
            {:error, reason} -> raise "node #{node_id} unavailable: #{inspect(reason)}"
          end

        case Machine.send(machine, event) do
          :refused ->
            refused.("machine refused (illegal transition or empty-evidence guard)")

          {:ok, _next, _record} ->
            raise RuntimeError,
                  "conformance violation: #{node_id} event #{event["type"]} was expected to be refused but is legal"
        end
    end
  end

  defp validate_node_id!(node_id) do
    unless Continuum.valid_id?(node_id) and not String.contains?(node_id, ".") do
      raise RuntimeError,
            "invalid node_id #{inspect(node_id)}: no dots or whitespace (flow taxonomy)"
    end

    :ok
  end

  # Events arrive as JSON maps (string keys, possibly atom-keyed from
  # Elixir callers): normalise to string keys and stamp `at` when the
  # host did not supply one.
  defp normalize_event(event) do
    event
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.put_new("at", Continuum.iso_now())
  end
end
