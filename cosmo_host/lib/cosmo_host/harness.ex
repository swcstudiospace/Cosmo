defmodule CosmoHost.Harness do
  @moduledoc """
  The harness operations surface (Wave 5) — the rewrite's form of
  keep-list K2, over the Wave 3 OTP machine and bindings.

  The vocabulary is the kernel's, verbatim (SPEC §2/§3; harness
  design §1.3): states `proposed / active / gated / held / landed`;
  steer operations `continuum.propose / activate / gate / hold /
  block / resume / repropose / land / steer`; reads
  `continuum.graphs / node / receipts / health`. No local synonyms.

  Discipline carried from the contract (uplift Q1 — the contract
  carries, the Python code does not):

    * steer operations are **operator-principal only**; a consumer
      principal is refused and the refusal is ledgered;
    * every operation applies through the Wave 3 driver (SPEC §6
      order: evidence resolution before the node is touched for
      LAND; machine; ledger; flow; snapshot);
    * **LAND is two-layer evidence-guarded** (K3, SPEC §4.1): an
      empty ref is refused (layer 1, also enforced in the machine),
      and a ref that does not resolve in the receipts ledger — or
      whose receipt fails the receipt check (a real
      `continuum_receipts` row with a tool and an outcome) — is
      refused (layer 2). Refusals are ledgered as `GATE_REFUSAL`
      receipts; nothing about a refusal is silent;
    * a gate records its question on the node (the machine does) and
      raises it on the HITL relay (`CosmoHost.Harness.Relay`); an
      answer consumed through the relay resumes the node per the
      decision — `GATE_APPROVE` back to active, `GATE_REJECT` to
      held with origin `gated`;
    * `continuum.steer` is not a transition: the steering intent is
      recorded on the node's record for the executing seat to pull
      at a turn boundary, never pushed into a running turn;
    * every operation writes invocation telemetry (K13).
  """

  alias CosmoHost.Cognitiveos
  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Flow, Ledger, Machine, Node}
  alias CosmoHost.Harness.Relay
  alias CosmoHost.Telemetry

  require Logger

  @seam_version "omega-host-harness/1.0.0"

  def seam_version, do: @seam_version

  # ------------------------------------------------------------------
  # Steer operations (operator principal only)

  @doc """
  Create a node in `proposed` on a graph (registering the graph if
  absent). Idempotent: an existing node is returned as it stands.
  """
  def propose(graph_id, node_name, title, owner, opts \\ []) do
    with :ok <- require_graph_id(graph_id),
         :ok <- require_node_name(node_name),
         node_id = graph_id <> "/" <> node_name,
         :ok <- require_operator("propose", node_id, opts) do
      result =
        with :ok <- Ledger.register_graph(graph_id, title, owner),
             {:ok, _pid} <- Node.ensure_node(node_id, title, owner) do
          case Ledger.fetch_snapshot_row(node_id) do
            {:ok, {state, _snapshot}} ->
              {:ok, %{"node_id" => node_id, "state" => state, "created" => false}}

            _ ->
              # Never write over a record that could not be read.
              with {:ok, machine} <- Node.read(node_id),
                   :ok <- Ledger.upsert_snapshot(node_id, graph_id, machine) do
                state = Machine.state(machine)
                {:ok, %{"node_id" => node_id, "state" => state, "created" => true}}
              end
          end
        end

      finish("propose", node_id, result)
    end
  end

  def activate(node_id, opts \\ []), do: steer("activate", node_id, %{"type" => "ACTIVATE"}, opts)

  def hold(node_id, reason, opts \\ []),
    do: steer("hold", node_id, %{"type" => "HOLD", "reason" => reason}, opts)

  def block(node_id, reason, opts \\ []),
    do: steer("block", node_id, %{"type" => "BLOCK", "reason" => reason}, opts)

  def resume(node_id, opts \\ []), do: steer("resume", node_id, %{"type" => "RESUME"}, opts)

  def repropose(node_id, note \\ "", opts \\ []),
    do: steer("repropose", node_id, %{"type" => "REPROPOSE", "note" => note}, opts)

  @doc """
  Gate a node: active → gated. The question is recorded on the node
  by the machine and raised on the HITL relay; the returned map
  carries the relay receipt id the answer will answer.
  """
  def gate(node_id, question, opts \\ []) do
    with :ok <- require_id("node_id", node_id),
         :ok <- require_operator("gate", node_id, opts) do
      result =
        case Cognitiveos.route_transition(node_id, %{"type" => "GATE", "question" => question}) do
          {:ok, record} ->
            case Relay.raise_question(node_id, question) do
              {:ok, relay_id} ->
                {:ok,
                 %{
                   "node_id" => node_id,
                   "state" => "gated",
                   "question" => question,
                   "relay_receipt" => relay_id,
                   "record" => record
                 }}

              {:error, reason} ->
                {:error, {:relay_raise_failed, reason}}
            end

          {:refused, why} ->
            record_refusal("gate", node_id, why, "REFUSED")
            {:refused, why}

          {:error, _} = error ->
            error
        end

      finish("gate", node_id, result)
    end
  end

  @doc """
  Consume a gate answer delivered through the relay surface:
  `"approve"` drives GATE_APPROVE (gated → active), `"reject"`
  drives GATE_REJECT (gated → held, origin gated, question
  preserved in the relay record). Refused when the node is not
  gated. The answer is receipted before the node moves: without its
  receipt (`{:error, {:answer_not_receipted, reason}}`) no transition
  is attempted. Pending is decided by the node's state, so a failed
  receipt or transition leaves the question answerable. The returned
  map's `"answer_receipt"` is the receipt id.
  """
  def answer_gate(node_id, decision, note \\ "", opts \\ [])

  def answer_gate(node_id, decision, note, opts) when decision in ["approve", "reject"] do
    with :ok <- require_id("node_id", node_id),
         :ok <- require_operator("answer_gate", node_id, opts),
         :ok <- require_gate_owner(node_id, opts) do
      result =
        case Relay.pending(node_id) do
          {:ok, _question} -> take_answer(node_id, decision, note)
          :none -> {:refused, "no pending gate question for #{node_id}"}
          {:error, _} = error -> error
        end

      finish("answer_gate", node_id, result)
    end
  end

  def answer_gate(_node_id, _decision, _note, _opts),
    do: {:error, ~s(decision must be "approve" or "reject")}

  defp take_answer(node_id, decision, note) do
    event =
      if decision == "approve" do
        %{"type" => "GATE_APPROVE", "note" => note}
      else
        %{"type" => "GATE_REJECT", "reason" => if(note == "", do: "gate rejected", else: note)}
      end

    case Relay.answer(node_id, decision, note) do
      {:ok, answer_id} ->
        apply_answer(node_id, decision, event, answer_id)

      {:error, reason} ->
        {:error, {:answer_not_receipted, reason}}
    end
  end

  defp apply_answer(node_id, decision, event, answer_id) do
    case Cognitiveos.route_transition(node_id, event) do
      {:ok, record} ->
        {:ok,
         %{
           "node_id" => node_id,
           "decision" => decision,
           "state" => current_state(node_id),
           "record" => record,
           "answer_receipt" => answer_id
         }}

      {:refused, why} ->
        record_refusal("answer_gate", node_id, why, "REFUSED")
        {:refused, why}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Land a node: active → landed, evidence-guarded (K3 + amendment
  A-1). Layer 1: an empty ref is refused. Layer 2: the ref must
  resolve in the receipts ledger AND the receipt must pass the
  receipt check. Layer 3 (A-1, Learning Continuum design §1.4):
  **only** for graphs that declared `evidence_policy:
  "outcome-typed"` at creation — the learning layer's own graphs —
  the ref must additionally resolve to a `continuum_outcomes` row
  with verdict `pass` and scorer `verifier`/`gate`. Graphs with no
  declared policy never reach layer 3: their behaviour is
  byte-for-byte what it was. Every refusal is ledgered as a
  GATE_REFUSAL receipt.
  """
  def land(node_id, evidence_ref, opts \\ []) do
    with :ok <- require_id("node_id", node_id),
         :ok <- require_operator("land", node_id, opts) do
      result =
        if is_binary(evidence_ref) and evidence_ref != "" do
          case Ledger.receipt_check(evidence_ref) do
            {:ok, _receipt} ->
              land_checked(node_id, evidence_ref)

            {:error, {:ledger_unavailable, _} = reason} ->
              {:error, reason}

            {:error, why} ->
              record_refusal("land", node_id, why, "GATE_REFUSAL")
              {:refused, why}
          end
        else
          why = "empty evidence ref"
          record_refusal("land", node_id, why, "GATE_REFUSAL")
          {:refused, why}
        end

      finish("land", node_id, result)
    end
  end

  # Layer 3 (the graph's evidence policy) is the driver's.
  defp land_checked(node_id, evidence_ref) do
    case Cognitiveos.route_transition(node_id, %{"type" => "LAND", "evidenceRef" => evidence_ref}) do
      {:ok, record} ->
        {:ok,
         %{
           "node_id" => node_id,
           "state" => "landed",
           "evidence_ref" => evidence_ref,
           "record" => record
         }}

      {:refused, why} ->
        record_refusal("land", node_id, why, "GATE_REFUSAL")
        {:refused, why}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Record a steering intent on a node's record (contract §6): pulled
  by the executing seat at turn boundaries, applied verbatim, never
  pushed into a running turn. Not a transition.
  """
  def steer_intent(node_id, intent, opts \\ []) do
    with :ok <- require_id("node_id", node_id),
         :ok <- require_operator("steer", node_id, opts) do
      id =
        "steer-" <>
          Integer.to_string(:os.system_time(:millisecond)) <>
          "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

      result =
        case Ledger.seed_receipt(id, "steering.intent", "recorded", intent, node_id) do
          :ok -> {:ok, %{"node_id" => node_id, "steering_id" => id, "intent" => intent}}
          {:error, _} = error -> error
        end

      finish("steer", node_id, result)
    end
  end

  # ------------------------------------------------------------------
  # Reads (consumer + operator)

  @doc "All registered graphs, from the ledger."
  def graphs, do: Ledger.graphs()

  @doc """
  One node: state, hold origin + reason, open gate question, full
  transition history. Source is the live process when one runs, else
  the ledger snapshot — the snapshot is a cache of the same record,
  never a second truth.
  """
  def node(node_id) do
    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        case Node.read(node_id) do
          {:ok, machine} -> {:ok, node_view(node_id, machine, "process")}
          {:error, reason} -> {:error, "node unavailable: #{node_id}: #{inspect(reason)}"}
        end

      nil ->
        case Ledger.fetch_snapshot(node_id) do
          {:ok, snapshot} ->
            machine = Machine.from_persisted_snapshot(snapshot)
            {:ok, node_view(node_id, machine, "snapshot")}

          :none ->
            {:error, "no such node: #{node_id}"}

          {:error, reason} ->
            {:error, "ledger unavailable: #{inspect(reason)}"}
        end
    end
  end

  @doc "Receipts recorded under a correlation (a node id, a graph, a pool)."
  def receipts(correlation), do: Ledger.receipts_for_correlation(correlation, 200)

  @doc "Harness health: which binding is live, and whether its legs answer."
  def health do
    %{
      "binding" => "kernel-ledger",
      "seam_version" => @seam_version,
      "kernel" => CosmoHost.Continuum.kernel_version(),
      "phase_machine" => Machine.version(),
      "ledger_enabled" => Ledger.enabled?(),
      "flow_connected" => flow_connected?()
    }
  end

  # ------------------------------------------------------------------
  # Internals

  defp require_id(name, id) do
    if Continuum.valid_id?(id),
      do: :ok,
      else:
        {:error,
         "#{name} must be a non-empty string without whitespace, \"*\", \">\" or empty \".\" or \"/\" tokens"}
  end

  defp require_graph_id(id) do
    if Continuum.valid_graph_id?(id),
      do: :ok,
      else: {:error, "graph_id must be a non-empty string without whitespace or \"/\""}
  end

  defp require_node_name(id) do
    if Continuum.valid_node_name?(id),
      do: :ok,
      else: {:error, "node_name must be a non-empty string without whitespace, \"/\" or \".\""}
  end

  defp steer(op, node_id, event, opts) do
    with :ok <- require_id("node_id", node_id),
         :ok <- require_operator(op, node_id, opts) do
      result =
        case Cognitiveos.route_transition(node_id, event) do
          {:ok, record} ->
            {:ok, %{"node_id" => node_id, "state" => current_state(node_id), "record" => record}}

          {:refused, why} ->
            record_refusal(op, node_id, why, "REFUSED")
            {:refused, why}

          {:error, _} = error ->
            error
        end

      finish(op, node_id, result)
    end
  end

  # Steer operations are operator-only (design §1.3). A refusal here
  # is a gate refusal: ledgered as GATE_REFUSAL, like the §7.4
  # category refusals it keeps company with.
  # An agent turn's gate is answered through its session, which must hear the
  # answer; only the engine (`engine: true`) writes it onto the node.
  defp require_gate_owner("agent-" <> _ = _node_id, opts) do
    if opts[:engine],
      do: :ok,
      else: {:refused, "agent approvals are answered on /console/agents"}
  end

  defp require_gate_owner(_node_id, _opts), do: :ok

  defp require_operator(op, node_id, opts) do
    principal = Keyword.get(opts, :principal, "operator")

    if principal == "operator" do
      :ok
    else
      why = "principal #{inspect(principal)} may not run continuum.#{op} (operator only)"
      record_refusal(op, node_id, why, "GATE_REFUSAL")
      {:refused, why}
    end
  end

  # Ledger a refusal. In the test environment the ledger is disabled
  # by config and recording is skipped (the refusal itself is still
  # returned); in production a recording failure is logged loudly —
  # the refusal stands either way, and the log line names it.
  defp record_refusal(op, node_id, why, outcome) do
    if Ledger.enabled?() do
      id =
        "rcpt-refusal-" <>
          Integer.to_string(:os.system_time(:millisecond)) <>
          "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

      case Ledger.seed_receipt(id, "harness." <> op, outcome, why, node_id) do
        :ok ->
          {:ok, id}

        {:error, reason} ->
          Logger.error(
            "harness refusal recording failed for #{node_id} #{op}: #{inspect(reason)}"
          )

          {:error, reason}
      end
    else
      :ok
    end
  end

  # Telemetry for every operation (K13), then return the result
  # untouched. Telemetry failure never rewrites an operation's
  # outcome; it is logged.
  defp finish(op, node_id, result) do
    outcome =
      case result do
        {:ok, _} -> "ok"
        {:refused, _} -> "refused"
        {:error, _} -> "error"
      end

    if Ledger.enabled?() do
      case Telemetry.record("continuum." <> op, outcome, "node=#{node_id}", node_id) do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          Logger.error(
            "telemetry write failed for continuum.#{op} on #{node_id}: #{inspect(reason)}"
          )
      end
    end

    result
  end

  defp node_view(node_id, machine, source) do
    context = Machine.context(machine)

    %{
      "node_id" => node_id,
      "state" => Machine.state(machine),
      "title" => context["title"],
      "owner" => context["owner"],
      "gate_question" => context["gateQuestion"],
      "gate_owner" => context["gateOwner"],
      "gate_expires_at" => context["gateExpiresAt"],
      "gate_subject" => context["gateSubject"],
      "wake_condition" => context["wakeCondition"],
      "checkin_monitor" => context["checkinMonitor"],
      "next_checkin_at" => context["nextCheckinAt"],
      "hold_reason" => context["holdReason"],
      "hold_origin" => context["holdOrigin"],
      "evidence_ref" => context["evidenceRef"],
      "history" => Machine.history(machine),
      "source" => source
    }
  end

  defp current_state(node_id) do
    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        case Node.read(node_id) do
          {:ok, machine} -> Machine.state(machine)
          {:error, _} -> nil
        end

      nil ->
        nil
    end
  end

  defp flow_connected? do
    try do
      Flow.connected?()
    catch
      :exit, _ -> false
    end
  end
end
