defmodule OmegaHost.Continuum.Driver do
  @moduledoc """
  The host driver (kernel SPEC §6): the discipline that turns machine
  transitions into continuum record. For each transition, in order:

    1. for `LAND`, resolve the evidence ref in the ledger *before*
       touching the node process — refuse without sending if it does
       not resolve;
    2. send the event to the node's process;
    3. if the machine's history did not grow, stop: a refusal, named
       in the run record, never mirrored;
    4. insert the transition row into the ledger;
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

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Flow, Ledger, Machine, Node}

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
  `{:error, reason}` when a mirror step failed after the machine took
  the transition (loud, never silent: the ledger row, if written,
  stands, and the resume discipline republishes from it).
  """
  def transition(node_id, event) do
    event = normalize_event(event)

    with :ok <- land_precheck(event, node_id),
         {:ok, _pid} <- Node.ensure_node(node_id) do
      case Node.send_event(node_id, event) do
        {:ok, record} -> mirror(node_id, record, event)
        {:refused, state} -> {:refused, "machine refused #{event["type"]} in state #{state}"}
      end
    else
      {:refused, _why} = refused -> refused
      {:error, _} = error -> error
    end
  end

  # F-7: epoch-only LAND enforced at the driver layer too — a direct
  # Driver.transition/2 LAND for a currents stream/subscription/relay
  # node is refused before touching the node, not only in facades.
  # F-26: single epoch classification source (facade/target parsing),
  # anchored so a trailing newline cannot desync Driver from facade.
  defp currents_epoch?(node_id), do: OmegaHost.EventCurrents.epoch_node?(to_string(node_id))

  defp currents_non_epoch_land?(node_id), do: String.starts_with?(to_string(node_id), "event-currents/") and not currents_epoch?(node_id)

  defp land_precheck(event, node_id), do: land_precheck(event, node_id, [])

  defp land_precheck(%{"type" => "LAND"} = event, node_id, opts) do
    # F-41: accept evidenceRef or evidence_ref (atom keys are
    # stringified by normalize_event/1) so snake_case cannot bypass.
    ref = event["evidenceRef"] || event["evidence_ref"]

    cond do
      # F-97: missing/empty ref refused here for every node kind —
      # never reach resolve_evidence(nil)/checkpoint_bound_status(nil).
      not is_binary(ref) or ref == "" ->
        {:refused, "empty evidence ref"}
      currents_non_epoch_land?(node_id) ->
        {:refused, "only epoch nodes LAND in event currents (#{node_id})"}

      # F-23: with the ledger disabled there is no checkpoint store
      # to prove against — delegate to normal resolution instead of
      # collapsing disabled to :unbound and refusing every epoch.
      currents_epoch?(node_id) and Ledger.enabled?() ->
        case OmegaHost.EventCurrents.Checkpoint.checkpoint_bound_status(node_id, ref, opts) do
          :bound -> :ok
          # F-66: no configured observer fails closed — existence-only
          # evidence (self-report/bare receipt) never LANDs an epoch.
          :observer_unconfigured ->
            {:refused, "no trusted checkpoint observer configured for #{node_id}; LAND fails closed"}

          # F-80: unreadable evidence is a refusal in the documented
          # {:refused,_}/{:ok,_} contract, never a new {:error,_} shape.
          :unreadable -> {:refused, "evidence unreadable for #{node_id} (cannot prove LAND)"}
          _ -> {:refused, "no proven checkpoint bound to #{node_id} under this evidence ref"}
        end

      true ->
        case Ledger.resolve_evidence(ref) do
          {:ok, _receipt_id} -> :ok
          :unresolvable -> {:refused, "evidence ref does not resolve"}
        end
    end
  end

  defp land_precheck(_event, _node_id, _opts), do: :ok

  defp mirror(node_id, record, event) do
    machine = Node.machine(node_id)
    seq = length(Machine.history(machine))
    graph_id = Continuum.graph_of(node_id)
    evidence_ref = if record["event"] == "LAND", do: event["evidenceRef"] || "", else: ""

    with :ok <- Ledger.insert_transition(node_id, graph_id, seq, record, evidence_ref),
         {:ok, _flow_seq} <- Flow.publish_transition(node_id, seq, record),
         :ok <- Ledger.upsert_snapshot(node_id, graph_id, machine) do
      {:ok, record}
    else
      {:error, reason} -> {:error, {:mirror_failed, record["event"], reason}}
      other -> {:error, {:mirror_failed, record["event"], other}}
    end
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

        machine = Node.machine(node_id)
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
    # F-24: one land_precheck call — the same check transition/2
    # applies — instead of re-querying bound?/status (a second
    # observer read that could disagree) and fabricating refusals.
    # F-23: unreadable evidence is a refused record, never a raise.
    # F-85: probe with the same fresh-read predicate transition/2
    # uses — a status-only probe would hide an unconfigured observer
    # and then LAND a node expected to be refused.
    # F-97: conformance probe is status-only (fresh_read: false) so a
    # missing observer does not fabricate a refusal and mask a real
    # violation the send_event leg below would otherwise raise.
    case land_precheck(event, node_id, fresh_read: false) do
      {:refused, why} ->
        %{"event" => event["type"], "refused" => true, "why" => why}

      {:error, _reason} ->
        %{"event" => event["type"], "refused" => true, "why" => "evidence unreadable for #{node_id} (cannot prove LAND)"}

      :ok ->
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
    event = Map.new(event, fn {k, v} -> {to_string(k), v} end)
    # F-41: canonicalise evidence_ref -> evidenceRef once here.
    event =
      case {event["evidenceRef"], event["evidence_ref"]} do
        {nil, ref} when is_binary(ref) -> Map.put(event, "evidenceRef", ref)
        _ -> event
      end

    Map.put_new(event, "at", Continuum.iso_now())
  end
end
