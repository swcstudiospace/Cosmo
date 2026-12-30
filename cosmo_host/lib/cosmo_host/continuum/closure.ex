defmodule CosmoHost.Continuum.Closure do
  @moduledoc """
  The closure invariant (continuum edge-case fixes W2, EC-3): a
  parent whose children are all landed must itself LAND on their
  evidence, or GATE/HOLD with a reason, within one reconcile cycle.

  The census specimens were parents that stayed "running" forever
  over completed children (one with 76 of 76 steps ticked and the
  parent never closed): nothing owned the parent's ending, so the
  record diverged by standing still. W1 gave parents a close rule
  (no LAND/STOP over live children without reparenting); this is
  the other half — the close *happens*.

  `sweep/1` is the actor, run by the `CosmoHost.Continuum.Sweeper`
  on the same tick as the lease and reaper sweeps (the reconciler
  reports divergence; it never writes — the sweeper is the host's
  writing sweep, and closure is a write). For every node under the
  prefix that has children, is not itself terminal, and whose
  children are **all** landed:

    * an `active` parent LANDs. Its evidence is a closure receipt
      seeded in the ledger (`closure-<digest>`, tool
      `continuum.closure`) whose detail names every child and the
      evidence ref each child landed on — the parent lands *on
      their evidence*, and the ref resolves by construction. If
      the LAND is refused (the graph's evidence policy, say), the
      parent is HOLD instead, with the refusal in the reason: the
      invariant is LAND *or* a reasoned hold, never silence;
    * a `proposed` or `orphaned` parent cannot LAND (the machine
      lands only from `active`), so it is closed into `held` with
      the closure reason — STOP from `proposed`, HOLD from
      `orphaned` — for disposition;
    * a `gated` parent already carries a question and an owner —
      that *is* its reasoned wait, so it is left alone; `held` and
      `landed` parents are terminal and skipped entirely (sticky
      held, EC-10);
    * a `dormant` parent (1.3.0, EC-7) is armed and idle by design
      — its closure is judged when it wakes, not while it sleeps,
      so it is skipped exactly as a gated parent is.

  Every outcome is returned and logged by the sweeper; a parent
  that could not be closed is an `{:error, node_id, reason}` in
  the outcome list, retried next cycle — loud, never silent, and
  never forced past the machine.
  """

  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}
  alias CosmoHost.Continuum.Lease

  @doc """
  Close every closable parent among `opts[:nodes]` (default: every
  node in the ledger under `opts[:prefix]`). Returns
  `{:landed, node_id, record}` and `{:held, node_id, record}` per
  close and `{:error, node_id, reason}` per loud failure; parents
  that are terminal, gated, childless, or still have a live child
  are not listed.
  """
  @spec sweep(keyword()) :: {:ok, [tuple()]} | {:error, term()}
  def sweep(opts \\ []) do
    with {:ok, node_ids} <- sweep_nodes(opts),
         {:ok, opts} <- with_children_map(opts) do
      outcomes =
        Enum.flat_map(node_ids, fn node_id ->
          case close_one(node_id, opts) do
            {:ok, outcome} -> [outcome]
            :skip -> []
            {:error, reason} -> [{:error, node_id, reason}]
          end
        end)

      {:ok, outcomes}
    end
  end

  # On the default (unseamed) path the children of every candidate
  # parent come from ONE pass over the prefix's snapshots
  # (Lease.children_map/2), not a per-parent graph scan — the
  # per-parent read is O(parents × graph) per tick (review F-5 on
  # PR #423). An unreadable snapshot anywhere under the prefix
  # fails the sweep loudly rather than closing a parent on partial
  # knowledge. Seamed calls (tests, the proof) keep the per-parent
  # seam untouched.
  defp with_children_map(opts) do
    if Keyword.has_key?(opts, :children) or Keyword.has_key?(opts, :children_map) do
      {:ok, opts}
    else
      case Lease.children_map(Keyword.get(opts, :prefix, "")) do
        {:ok, grouped} -> {:ok, Keyword.put(opts, :children_map, grouped)}
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  The closure receipt id for a parent and its landed children:
  deterministic over the parent and the children's evidence refs,
  so re-seeding the same closure is the same receipt.
  """
  @spec receipt_id(String.t(), [map()]) :: String.t()
  def receipt_id(parent_id, children) do
    material =
      parent_id <>
        <<0>> <>
        Enum.map_join(children, <<0>>, fn child ->
          child["node_id"] <> "=" <> (child["evidence_ref"] || "")
        end)

    digest =
      :crypto.hash(:sha256, material)
      |> Base.encode16(case: :lower)

    "closure-" <> binary_part(digest, 0, 40)
  end

  # ------------------------------------------------------------------

  defp close_one(node_id, opts) do
    with {:ok, machine} <- read_machine(node_id, opts) do
      state = Machine.state(machine)

      cond do
        state in ["landed", "held", "gated", "dormant"] ->
          :skip

        true ->
          case children(node_id, opts) do
            {:ok, []} -> :skip
            {:ok, kids} -> maybe_close(node_id, state, kids, opts)
            {:error, _} = error -> error
          end
      end
    end
  end

  defp maybe_close(node_id, state, children, opts) do
    if Enum.all?(children, &(&1["state"] == "landed")) do
      act(node_id, state, children, opts)
    else
      :skip
    end
  end

  # An active parent lands on its children's evidence. The closure
  # receipt is seeded first, so the LAND's evidence ref resolves —
  # the Driver's layer-2 guard is never asked to bend.
  defp act(node_id, "active", children, opts) do
    with :ok <- verify_children_evidence(children, opts),
         {:ok, ref} <- seed_closure_receipt(node_id, children, opts) do
      transition = Keyword.get(opts, :transition, &Driver.transition/3)
      event = %{"type" => "LAND", "evidenceRef" => ref}

      case transition.(node_id, event, transition_opts(opts)) do
        {:ok, record} ->
          {:ok, {:landed, node_id, record}}

        {:refused, why} ->
          hold_instead(node_id, "active", children, "LAND refused: #{why}", opts)

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # A parent that cannot land from its phase is held with the
  # closure reason: STOP closes a proposal, HOLD holds an orphan.
  defp act(node_id, state, children, opts) when state in ["proposed", "orphaned"] do
    hold_instead(
      node_id,
      state,
      children,
      "parent in #{state} cannot LAND on their evidence",
      opts
    )
  end

  defp act(_node_id, _state, _children, _opts), do: :skip

  # The closure receipt names the children's evidence — so the
  # evidence is verified before it is named (review F-19 on
  # PR #423): a child whose snapshot claims `landed` on a ref that
  # does not resolve must not be laundered into a legitimate
  # parent LAND by the receipt this leg seeds. With the ledger
  # enabled every child's ref must resolve AND be the child's own
  # recorded landing — a LAND row in its transition history, to
  # `landed`, carrying this ref (review F-31) — so a snapshot
  # cannot borrow another node's receipt. A failure is a loud
  # error outcome, retried next cycle, never a silent close on
  # unverified evidence. `opts[:evidence_check]` is the seam:
  # `child -> :ok | {:error, reason}`.
  defp verify_children_evidence(children, opts) do
    check = Keyword.get(opts, :evidence_check, &default_evidence_check/1)

    Enum.reduce_while(children, :ok, fn child, :ok ->
      case check.(child) do
        :ok ->
          {:cont, :ok}

        {:error, reason} ->
          {:halt,
           {:error,
            {:child_evidence_unresolvable, child["node_id"], child["evidence_ref"], reason}}}
      end
    end)
  end

  defp default_evidence_check(child) do
    ref = child["evidence_ref"]

    cond do
      not Ledger.enabled?() ->
        :ok

      is_binary(ref) and ref != "" ->
        with {:ok, _receipt_id} <- Ledger.lookup_evidence(ref),
             :ok <- recorded_landing(child["node_id"], ref) do
          :ok
        else
          :unresolvable -> {:error, :unresolvable}
          {:error, reason} -> {:error, reason}
        end

      true ->
        {:error, :missing}
    end
  end

  defp recorded_landing(node_id, ref) do
    case Ledger.transitions(node_id) do
      {:ok, rows} ->
        if Enum.any?(rows, fn row ->
             row["event"] == "LAND" and row["to"] == "landed" and row["evidence_ref"] == ref
           end) do
          :ok
        else
          {:error, :no_recorded_landing}
        end

      {:error, _} = error ->
        error
    end
  end

  # The hold is driven off a FRESH read, never the read that opened
  # the cycle: between the two, the parent may have been closed by
  # its own executor or a concurrent sweep (the proof's first run
  # raced exactly this — a LAND the sweeper had already taken read
  # as a refusal to hold over). A parent that now stands landed,
  # held or gated needs nothing from this leg.
  defp hold_instead(node_id, _stale_state, children, cause, opts) do
    case read_machine(node_id, opts) do
      {:ok, machine} ->
        case Machine.state(machine) do
          state when state in ["landed", "held", "gated"] ->
            :skip

          state ->
            transition = Keyword.get(opts, :transition, &Driver.transition/3)
            verb = if state == "proposed", do: "STOP", else: "HOLD"
            event = %{"type" => verb, "reason" => closure_reason(children, cause)}

            case transition.(node_id, event, transition_opts(opts)) do
              {:ok, record} -> {:ok, {:held, node_id, record}}
              {:refused, why} -> {:error, {:refused, why}}
              {:error, reason} -> {:error, reason}
            end
        end

      {:error, _} = error ->
        error
    end
  end

  defp closure_reason(children, cause) do
    ids = Enum.map_join(children, ", ", & &1["node_id"])

    "closure invariant: all children landed (#{ids}); #{cause} — " <>
      "held for disposition (EC-3)"
  end

  defp seed_closure_receipt(node_id, children, opts) do
    seed = Keyword.get(opts, :seed, &Ledger.seed_receipt/5)
    id = receipt_id(node_id, children)

    detail =
      Jason.encode!(%{
        "parent" => node_id,
        "rule" =>
          "closure invariant (EC-3): a parent whose children are all landed lands on their evidence",
        "children" =>
          Enum.map(children, fn child ->
            %{"node" => child["node_id"], "evidenceRef" => child["evidence_ref"] || ""}
          end)
      })

    case seed.(id, "continuum.closure", "ok", detail, CosmoHost.Continuum.graph_of(node_id)) do
      :ok -> {:ok, "ledger://receipts/" <> id}
      {:error, _} = error -> error
    end
  end

  # The opts handed to a transition never carry this module's own
  # children seams: the Driver reads opts[:children] as the
  # live-children seam (a list of ids), a different shape, and the
  # grouped map is this sweep's working set, not a transition
  # input.
  defp transition_opts(opts),
    do:
      opts
      |> Keyword.delete(:children)
      |> Keyword.delete(:children_map)
      |> Keyword.delete(:evidence_check)

  defp children(node_id, opts) do
    cond do
      seam = Keyword.get(opts, :children) ->
        seam.(node_id)

      grouped = Keyword.get(opts, :children_map) ->
        {:ok, Map.get(grouped, node_id, [])}

      true ->
        Lease.children(node_id, opts)
    end
  end

  # With the ledger live, the judgement reads the persisted
  # snapshot — a node process is started only for a parent the
  # sweep will actually close (the Reaper's pattern). A snapshot
  # momentarily absent (the snapshot write is a delete + insert;
  # a concurrent sweep can read between them) falls back to the
  # node process, whose restore replays the transition rows over
  # whatever snapshot stands — the fresher truth, and the process
  # the close will drive anyway. With the ledger disabled (tests),
  # the read seam decides.
  defp read_machine(node_id, opts) do
    case Keyword.get(opts, :read) do
      nil ->
        if Ledger.enabled?() do
          case Ledger.fetch_snapshot(node_id) do
            {:ok, snapshot} -> {:ok, Machine.from_persisted_snapshot(snapshot)}
            :none -> Node.read(node_id)
            {:error, _} = error -> error
          end
        else
          Node.read(node_id)
        end

      read ->
        read.(node_id)
    end
  end

  # The bounded window rotates by `opts[:offset]` (see
  # Lease.rotate_take; review F-43/F-52 on PR #418).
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
end
