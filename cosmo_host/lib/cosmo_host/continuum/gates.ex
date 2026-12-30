defmodule CosmoHost.Continuum.Gates do
  @moduledoc """
  Gates that can die (continuum edge-case fixes W3, EC-4) — the
  mechanics over the gate record the phase machine 1.3.0 writes at
  GATE: (question, owner, expiry, subject).

  The census found 25 owner-gated programmes, every one of them
  displaying as RUNNING in at least one surface, and one gate — the
  Evot gate on Omega Prime Upgrade Wave 4 — whose *subject* had
  been retired by owner ruling while the gate stood: GATE_APPROVE
  was meaningless, GATE_REJECT never fired because nobody was
  asked again, and no transition existed for "the thing this gate
  is about is gone". A gate carried a question and an owner but no
  expiry, no escalation and no subject-liveness check. This module
  is those three, plus the display rule's enforcement point.

  The mechanics, run as the `CosmoHost.Continuum.Sweeper`'s gate
  leg:

    * **Subject gone.** When a gate's recorded subject has landed,
      or its graph has been retired (the ledger's retirement
      journal — the owner's disposition of record), the gate
      auto-transitions to `held` with the reason
      `"gate subject gone"`, by STOP through the Driver — a
      recorded transition naming the subject and its fate, never a
      silent edit. The held gate is the owner's disposition item:
      it sits on the board (held + gated are the board's rows)
      until the owner disposes of it. A subject whose state cannot
      be read is *not* gone — the leg acts on evidence, not on
      absence (the Reaper's rule).
    * **Expiry re-surfaces exactly once.** A gate that declared an
      expiry and stands past it re-surfaces as a Decision: the leg
      seeds a ledger receipt under a deterministic id
      (`gate-resurface-<digest>` over the gate node and its GATE
      seq, tool `continuum.gate_resurface`) whose detail carries
      the question, the owner, the expiry and the subject. The
      receipt is the surface — it resolves in the ledger like any
      evidence — and its existence is the "already re-surfaced"
      mark: the deterministic id makes a second seeding the same
      receipt, so the gate re-surfaces exactly once however many
      ticks pass. The gate itself does not move: expiry escalates
      the question, it does not answer it.
    * **Display.** `gated` is a wait, never work: the console's
      state list and badge render it as `gated` with its question
      (and, since 1.3.0, its expiry and subject), and
      `Ledger.held_gated/1` — the board — carries gated rows as
      gated. No host surface projects gated into a running count;
      `status/2` here is the shape surfaces should render.

  The pure decisions (`record/1`, `expired?/2`, `resurface_id/1`)
  take a machine value; `subject_gone?/2` and `resurfaced?/1` read
  the ledger through injectable seams (`opts[:subject_state]`,
  `opts[:retired_graphs]`, `opts[:receipt]`), and the sweep drives
  nodes through the Driver, all in the Lease pattern.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}

  @subject_gone_reason "gate subject gone"

  @doc "The recorded reason a gate whose subject is gone is held with."
  @spec subject_gone_reason() :: String.t()
  def subject_gone_reason, do: @subject_gone_reason

  # ------------------------------------------------------------------
  # Pure reads over a machine value

  @doc """
  The gate record of a machine: question, owner, expiry and
  subject as recorded at GATE (owner defaults to the node's owner
  at GATE; the rest are nil when the gate did not declare them).
  """
  @spec record(Machine.t()) :: map()
  def record(machine) do
    context = Machine.context(machine)

    %{
      "question" => context["gateQuestion"],
      "owner" => context["gateOwner"],
      "expires_at" => context["gateExpiresAt"],
      "subject" => context["gateSubject"]
    }
  end

  @doc """
  True iff the node is `gated`, its gate declared an expiry, and
  the expiry has passed at `now`. A gate with no recorded expiry
  never expires — expiry is declared, never assumed.
  """
  @spec expired?(Machine.t(), DateTime.t()) :: boolean()
  def expired?(machine, now \\ DateTime.utc_now()) do
    Machine.state(machine) == "gated" and
      case parse(Machine.context(machine)["gateExpiresAt"]) do
        nil -> false
        expires -> DateTime.compare(now, expires) != :lt
      end
  end

  @doc "The gate status of a machine, as surfaces should render it."
  @spec status(Machine.t(), DateTime.t()) :: map()
  def status(machine, now \\ DateTime.utc_now()) do
    record(machine)
    |> Map.put("state", Machine.state(machine))
    |> Map.put("expired", expired?(machine, now))
  end

  defp parse(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp parse(_at), do: nil

  # ------------------------------------------------------------------
  # Subject liveness

  @doc """
  The fate of a gate's subject: `{:landed, subject}`,
  `{:retired, subject}`, `:alive`, `:no_subject` (the gate is not
  about a node), or `{:error, reason}` when the subject's state
  cannot be read — an unreadable subject is never judged gone.
  """
  @spec subject_fate(Machine.t(), keyword()) ::
          {:landed, String.t()} | {:retired, String.t()} | :alive | :no_subject | {:error, term()}
  def subject_fate(machine, opts \\ []) do
    case Machine.context(machine)["gateSubject"] do
      subject when is_binary(subject) and subject != "" ->
        # Retirement is judged before the snapshot (review F-2 on
        # PR #431): a retired graph's subject can still carry a
        # standing snapshot — retirement is a fact about the graph,
        # not about the row — and the gate is dead either way. An
        # unreadable retirement journal is an error, never a
        # verdict of alive.
        case retired_graphs(opts) do
          {:ok, graph_ids} ->
            if Continuum.graph_of(subject) in graph_ids do
              {:retired, subject}
            else
              case subject_state(subject, opts) do
                {:ok, "landed"} -> {:landed, subject}
                {:ok, _other} -> :alive
                :none -> :alive
                {:error, _} = error -> error
              end
            end

          {:error, _} = error ->
            error
        end

      _ ->
        :no_subject
    end
  end

  @doc "True iff the gate's subject has landed or been retired."
  @spec subject_gone?(Machine.t(), keyword()) :: boolean()
  def subject_gone?(machine, opts \\ []) do
    case subject_fate(machine, opts) do
      {:landed, _subject} -> true
      {:retired, _subject} -> true
      _ -> false
    end
  end

  defp subject_state(subject, opts) do
    case Keyword.get(opts, :subject_state) do
      nil ->
        if Ledger.enabled?() do
          case Ledger.fetch_snapshot(subject) do
            {:ok, snapshot} -> {:ok, Machine.state(Machine.from_persisted_snapshot(snapshot))}
            :none -> :none
            {:error, _} = error -> error
          end
        else
          :none
        end

      seam ->
        seam.(subject)
    end
  end

  defp retired_graphs(opts) do
    case Keyword.get(opts, :retired_graphs) do
      # With the ledger disabled there is no journal to read: no
      # retirements (the subject_state seam's own convention).
      nil -> if Ledger.enabled?(), do: Ledger.retired_graph_ids(), else: {:ok, []}
      seam -> seam.()
    end
  end

  # ------------------------------------------------------------------
  # The expiry re-surface (exactly once)

  @doc """
  The deterministic receipt id of a gate's expiry re-surface:
  SHA-256 over the gate node and the seq of its GATE record, so
  the same gate standing at the same gate re-surfaces under the
  same id forever — seeding it twice is seeding it once. A gate
  that is answered and re-asked is a new GATE record at a new seq,
  and re-surfaces under a new id when *it* expires.
  """
  @spec resurface_id(Machine.t()) :: String.t() | nil
  def resurface_id(machine) do
    case gate_seq(machine) do
      nil ->
        nil

      seq ->
        digest =
          :crypto.hash(
            :sha256,
            Machine.context(machine)["nodeId"] <> <<0>> <> Integer.to_string(seq)
          )
          |> Base.encode16(case: :lower)

        "gate-resurface-" <> binary_part(digest, 0, 40)
    end
  end

  # The seq of the node's current GATE record: its position in the
  # history (the Driver's seq convention — the record's 1-based
  # index), of the latest GATE that left the node gated.
  defp gate_seq(machine) do
    machine
    |> Machine.history()
    |> Enum.with_index(1)
    |> Enum.filter(fn {record, _seq} -> record["event"] == "GATE" and record["to"] == "gated" end)
    |> List.last()
    |> case do
      {_record, seq} -> seq
      nil -> nil
    end
  end

  @doc """
  True iff this gate's expiry re-surface receipt already stands in
  the ledger — the exactly-once mark. With the ledger disabled
  there is no surface to re-surface on: false, and the sweep's
  seeding is a no-op there too.
  """
  @spec resurfaced?(Machine.t(), keyword()) :: boolean()
  def resurfaced?(machine, opts \\ []) do
    case resurface_id(machine) do
      nil ->
        false

      receipt_id ->
        case Keyword.get(opts, :receipt, &Ledger.fetch_receipt/1).(receipt_id) do
          {:ok, _receipt} -> true
          _ -> false
        end
    end
  end

  # ------------------------------------------------------------------
  # The sweep (driven by CosmoHost.Continuum.Sweeper)

  @doc """
  Run the gate leg over `opts[:nodes]` (default: every node in the
  ledger under `opts[:prefix]`). Per gated node:

    * subject gone → STOP to `held`, reason
      `"gate subject gone: <subject> <landed|was retired>"` —
      outcome `{:subject_gone, node_id, record}`;
    * expired and not yet re-surfaced → the re-surface receipt is
      seeded — outcome `{:resurfaced, node_id, receipt_id}`;
    * a drive or seed that failed loudly — `{:error, node_id,
      reason}`, retried next cycle.

  Gates that are alive and unexpired are not listed.
  """
  @spec sweep(keyword()) :: {:ok, [tuple()]} | {:error, term()}
  def sweep(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, node_ids} <- sweep_nodes(opts) do
      outcomes =
        Enum.flat_map(node_ids, fn node_id ->
          case sweep_one(node_id, now, opts) do
            {:ok, outcome} -> [outcome]
            :skip -> []
            {:error, reason} -> [{:error, node_id, reason}]
          end
        end)

      {:ok, outcomes}
    end
  end

  defp sweep_one(node_id, now, opts) do
    with {:ok, machine} <- read_machine(node_id, opts) do
      if Machine.state(machine) == "gated" do
        gate_outcome(node_id, machine, now, opts)
      else
        :skip
      end
    end
  end

  defp gate_outcome(node_id, machine, now, opts) do
    case subject_fate(machine, opts) do
      {:landed, subject} ->
        hold_subject_gone(node_id, subject, "landed", opts)

      {:retired, subject} ->
        hold_subject_gone(node_id, subject, "was retired", opts)

      {:error, reason} ->
        {:error, {:subject_unreadable, reason}}

      _alive_or_none ->
        cond do
          not expired?(machine, now) ->
            :skip

          resurfaced?(machine, opts) ->
            :skip

          true ->
            resurface(node_id, machine, opts)
        end
    end
  end

  defp hold_subject_gone(node_id, subject, fate, opts) do
    transition = Keyword.get(opts, :transition, &Driver.transition/3)

    # The STOP names `reparentTo ""` because the Driver's close rule
    # refuses a STOP over live children that names no reparent
    # target (the close precheck in driver.ex): "" is the explicit
    # no-parent, the same shape the closure leg's own STOP carries.
    # Dropping the key would leave a gate with live children
    # unkillable (review F-4 on PR #431).
    event = %{
      "type" => "STOP",
      "reason" => "#{@subject_gone_reason}: subject #{subject} #{fate}",
      "reparentTo" => ""
    }

    case transition.(node_id, event, opts) do
      {:ok, record} -> {:ok, {:subject_gone, node_id, record}}
      {:refused, why} -> {:error, {:refused, why}}
      {:error, _} = error -> error
    end
  end

  defp resurface(node_id, machine, opts) do
    # A machine whose history carries no GATE record to gated has no
    # deterministic id to seed under; seeding under a nil id would
    # re-surface on every tick instead of exactly once, so the leg
    # fails loudly and retries (review F-3 on PR #431). Persisted
    # snapshots carry the full history in context, so the sweep's
    # snapshot-built machines derive the same id as live ones —
    # pinned by the round-trip test in gates_test.exs.
    receipt_id = resurface_id(machine)

    if is_nil(receipt_id) do
      {:error, :gate_history_missing}
    else
      resurface_seeded(node_id, machine, receipt_id, opts)
    end
  end

  defp resurface_seeded(node_id, machine, receipt_id, opts) do
    gate = record(machine)

    detail =
      "gate expired — re-surfaced as a Decision (EC-4): node #{node_id} waits on " <>
        "#{inspect(gate["owner"])}: #{inspect(gate["question"])} " <>
        "(expired #{gate["expires_at"]}" <>
        if(gate["subject"], do: ", subject #{gate["subject"]}", else: "") <> ")"

    seed = Keyword.get(opts, :seed_receipt, &Ledger.seed_receipt/5)

    case seed.(receipt_id, "continuum.gate_resurface", "expired", detail, node_id) do
      :ok -> {:ok, {:resurfaced, node_id, receipt_id}}
      {:error, _} = error -> error
    end
  end

  # With the ledger live, the gate judgement reads the persisted
  # snapshot — a node process is started only for a gate the leg
  # will actually move or re-surface. With the ledger disabled
  # (tests), the read seam decides.
  defp read_machine(node_id, opts) do
    if Ledger.enabled?() and not Keyword.has_key?(opts, :read) do
      case Ledger.fetch_snapshot(node_id) do
        {:ok, snapshot} -> {:ok, Machine.from_persisted_snapshot(snapshot)}
        :none -> {:error, :no_snapshot}
        {:error, _} = error -> error
      end
    else
      case Keyword.get(opts, :read, &Node.read/1).(node_id) do
        {:ok, machine} -> {:ok, machine}
        other -> other
      end
    end
  end

  defp sweep_nodes(opts) do
    nodes =
      case Keyword.get(opts, :nodes) do
        nil ->
          if Ledger.enabled?(),
            do: Ledger.nodes_under_prefix(Keyword.get(opts, :prefix, "")),
            else: {:ok, []}

        seam ->
          seam.(Keyword.get(opts, :prefix, ""))
      end

    case nodes do
      {:ok, node_ids} -> {:ok, rotate_take(node_ids, opts)}
      error -> error
    end
  end

  # The bounded rotating window (the Lease/Reaper pattern).
  defp rotate_take(node_ids, opts) do
    max_nodes = Keyword.get(opts, :max_nodes, 500)

    case node_ids do
      [] ->
        []

      _ ->
        offset = rem(Keyword.get(opts, :offset, 0), length(node_ids))
        rotated = Enum.drop(node_ids, offset) ++ Enum.take(node_ids, offset)
        Enum.take(rotated, max_nodes)
    end
  end
end
