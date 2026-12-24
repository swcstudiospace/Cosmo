defmodule CosmoHost.Continuum.Driver do
  @moduledoc """
  The host driver (kernel SPEC §6): the discipline that turns machine
  transitions into continuum record. For each transition, in order:

    1. for `LAND`, resolve the evidence ref in the ledger *before*
       touching the node process — refuse without sending if it does
       not resolve;
    2. inside the node's process (one transition at a time per node),
       compute the next machine;
    3. if the machine refused, stop: a refusal, named in the run
       record, never mirrored;
    4. insert the transition row into the ledger, with `seq` taken
       from the next machine — if this fails the node does not move;
    5. publish the transition to the flow;
    6. persist the node's snapshot.

  `drive/1` runs a whole scenario (the reference driver's shape:
  `{graph_id, title, owner, nodes: [{id, title, events: [...]}]}`),
  idempotent by ledger check — a node that already has transitions in
  the ledger is skipped, never double-driven. Events marked
  `expect_refusal` are attempted, verified refused, and recorded as
  refusals (the conformance kit's contract); one that lands is a
  conformance violation and fails the drive loudly.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Flow, Ledger, Machine, Node}

  @default_mirror %{
    insert: &Ledger.insert_transition/5,
    publish: &Flow.publish_transition/3,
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
  `{:error, reason}`. `{:error, {:snapshot_stale, node_id}}` means the
  ledger is ahead of the node's snapshot and its rows do not replay,
  so no seq can safely be assigned. `{:error, {:mirror_failed, event, reason}}` is
  loud, never silent: if the ledger insert failed the node did not
  move; if the publish or snapshot failed the ledger row stands, the
  node has moved, and the resume discipline republishes from the row.

  `opts[:mirror]` replaces any of the `:insert`, `:publish` and
  `:snapshot` functions (test seam).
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

    with :ok <- land_precheck(event, node_id),
         {:ok, _pid} <- Node.ensure_node(node_id) do
      case Node.transition(node_id, event, &mirror(mirror, node_id, event, &1, &2)) do
        {:refused, state} ->
          {:refused, "machine refused #{event["type"]} in state #{state}"}

        {:error, {:snapshot_unavailable, _} = reason} ->
          {:error, {:mirror_failed, event["type"], reason}}

        result ->
          result
      end
    end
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
            :ok

          :unreadable ->
            {:error, {:evidence_unreadable, node_id}}

          :unbound ->
            {:refused, "no proven checkpoint bound to #{node_id} under this evidence ref"}
        end

      true ->
        case Ledger.resolve_evidence(ref) do
          {:ok, _receipt_id} -> :ok
          :unresolvable -> {:refused, "evidence ref does not resolve"}
        end
    end
  end

  defp land_precheck(_event, _node_id), do: :ok

  # The commit function of one transition, run inside the node process.
  # The ledger insert decides whether the node moves; after it, both
  # the publish and the snapshot are attempted and the first failure
  # is reported.
  defp mirror(mirror, node_id, event, machine, record) do
    seq = length(Machine.history(machine))
    graph_id = Continuum.graph_of(node_id)
    evidence_ref = if record["event"] == "LAND", do: event["evidenceRef"] || "", else: ""
    failed = &{:error, {:mirror_failed, record["event"], &1}}

    case attempt(fn -> mirror.insert.(node_id, graph_id, seq, record, evidence_ref) end) do
      :ok ->
        published = attempt(fn -> mirror.publish.(node_id, seq, record) end)
        saved = attempt(fn -> mirror.snapshot.(node_id, graph_id, machine) end)

        case {published, saved} do
          {:ok, :ok} -> {:commit, {:ok, record, seq}}
          {{:error, reason}, _} -> {:commit, failed.(reason)}
          {:ok, {:error, reason}} -> {:commit, failed.(reason)}
        end

      {:error, reason} ->
        {:abort, failed.(reason)}
    end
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

    with :ok <- Ledger.register_graph(graph_id, scenario["title"] || "", scenario["owner"] || "") do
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

  # Attempt the transition; verify it did NOT land; record the refusal
  # (refusals are never mirrored). Mirrors the reference driver,
  # including checking the evidence leg before the machine for LAND.
  defp attempt_refusal!(node_id, event) do
    if event["type"] == "LAND" and currents_non_epoch_land?(node_id) do
      %{
        "event" => event["type"],
        "refused" => true,
        "why" => "only epoch nodes LAND in event currents (#{node_id})"
      }
    else
      if event["type"] == "LAND" and currents_epoch?(node_id) and
           CosmoHost.EventCurrents.Checkpoint.checkpoint_bound_status(
             node_id,
             event["evidenceRef"]
           ) == :unreadable do
        raise RuntimeError, "evidence unreadable for #{node_id} (cannot prove refusal)"
      else
        if event["type"] == "LAND" and currents_epoch?(node_id) and
             not CosmoHost.EventCurrents.Checkpoint.checkpoint_bound?(
               node_id,
               event["evidenceRef"]
             ) do
          %{
            "event" => event["type"],
            "refused" => true,
            "why" => "no proven checkpoint bound to #{node_id} under this evidence ref"
          }
        else
          if event["type"] == "LAND" and
               Ledger.resolve_evidence(event["evidenceRef"]) == :unresolvable do
            %{
              "event" => event["type"],
              "refused" => true,
              "why" => "evidence ref does not resolve"
            }
          else
            case Node.send_event(node_id, event) do
              {:refused, _state} ->
                %{
                  "event" => event["type"],
                  "refused" => true,
                  "why" => "machine refused (illegal transition or empty-evidence guard)"
                }

              {:ok, _record} ->
                raise RuntimeError,
                      "conformance violation: #{node_id} event #{event["type"]} was expected to be refused but LANDED"
            end
          end
        end
      end
    end
  end

  defp validate_node_id!(node_id) do
    if String.match?(node_id, ~r/[\s.]/) do
      raise RuntimeError, "invalid node_id '#{node_id}': no dots or whitespace (flow taxonomy)"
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
