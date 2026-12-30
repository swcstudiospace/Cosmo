defmodule CosmoHost.Cognitiveos.Runtime do
  @moduledoc """
  The runtime seam (W5): CognitiveOS attached to the host's continuum
  phase lifecycle, so a phase node carries one superposition across
  its life — opened when the phase opens, accruing evidence from the
  phase's recorded receipts, emerging at GATE and LAND, and
  re-superposing at REPROPOSE.

  ## Seam choice and justification

  The host's architecture offers three candidate seams; this module
  follows the codebase's own patterns:

    * `CosmoHost.Continuum.Driver` is the single writer path for
      kernel transitions (kernel SPEC §6 order: evidence precheck →
      node process → ledger → flow → snapshot), and both peer-layer
      facades (`CosmoHost.Spacetime`, `CosmoHost.Cognitiveos`)
      compose *after* it — the W4 facade's moduledoc states the
      composition exactly: "the kernel `Driver` has driven the
      transition … the CognitiveOS layer then writes the
      `cognitiveos.emergence` receipt plus the rows". This module is
      that composition, made lifecycle-complete: a **driver wrapper**
      that calls the driver, registers the recorded transition, and
      attaches the CognitiveOS effect the SPEC assigns to that event
      (§4.3's trigger table).
    * A supervised per-node process was rejected: `CosmoHost.
      Continuum.Node` already owns one process per node (the phase
      machine and nothing else — "persistence is the driver's
      discipline"), and a second process per node would split the
      one-writer-per-node rule (SPEC §4.5).
    * Modifying `Driver` or `Machine` was rejected outright: the
      five states / nine events are untouched, and CognitiveOS
      observes and records — it adds no transition and changes no
      kernel semantics (§1).

  ## What attaches where (§4.3)

    * phase opens → `open_phase/3` opens generation 1 (M2);
    * recorded work receipts → `record_receipt/5` + `accrue/4`:
      evidence items cite real receipt ids and resolve against the
      recorded receipts (provenance total, I3) before any weight
      moves (§4.1);
    * `GATE` → gate emergence, after the kernel transition, through
      the W4 store/facade path (§5.2);
    * `LAND` → the §5.3 order: the driver-layer current + settled
      check and the candidate-consistency check run *before* the
      kernel transition is driven; a stale or unsettled
      superposition refuses the drive (`stale_superposition` /
      `unsettled_superposition`), never a mirrored emergence. The
      kernel's own LAND evidence guard still applies once, inside
      the driver, unchanged;
    * `GATE_APPROVE` / `GATE_REJECT` / `RESUME` → re-evaluation
      only: a currency report is attached, no weight changes (§4.3);
    * `REPROPOSE` → re-superposition: the next generation restores
      the prior generation's latest weights exactly, then applies the
      recorded-but-unapplied evidence at the REPROPOSE cut (§5.4);
    * `ACTIVATE` / `HOLD` / `BLOCK` → no CognitiveOS effect.

  In a both-layers host (`:spacetime` supplied), a GATE or LAND with
  no Spacetime citation is a refused collapse: no emergence is
  written (`spacetime_collapse_refused`, §2.3 rule 2).

  ## Deferred evidence (§4.3, §5.3(b))

  `defer_evidence/4` defers a pending coupling-propagated item. The
  SPEC records that in a "snapshot note", but snapshot rows have no
  note column (§8.1, I9), so a `deferred_evidence` report row holds
  it instead.

  ## Plane modes

  The runtime threads an `CosmoHost.Cognitiveos.Store` (the
  injected-plane seam both twins use: facts a live host reads from
  the ledger arrive through the store's record view, built here from
  the transitions this wrapper itself drove). With `live: true`,
  openings, snapshots and re-superpositions are also written through
  the W4 `Tables` layer and emergences go through the facade's live
  path (`Driver.seed_receipt` → Tables inserts); with `live: false`
  (the estate test env, which disables the plane) the record lives
  in the store and every emergence result also carries its W4
  `Tables` row shape under `"tables_row"`, so the durable form is
  exercised without claiming a live write.

  The transition driver itself is injectable (`:driver` option,
  a `fn node_id, event -> {:ok, record, seq} | {:refused, why} |
  {:error, term} end`): production uses `default_driver/2`, which is
  `Driver.transition_with_seq/2`, the driver's transition plus the
  seq its mirror step assigned; tests inject a plane whose ledger leg
  is an in-memory receipt set, driving the real `Machine` through
  the real `Node` processes.

  ## Enablement

  `enabled?/0` reads the host's config-flag pattern
  (`config :cosmo_host, CosmoHost.Cognitiveos.Runtime, enabled: …`,
  the same shape as the Ledger/Flow/Reconciler flags) and defaults
  to **false**: this module is not wired into the supervised host
  and no production phase routes through it until that flag is set
  and a live-plane proof has run. The seam is callable today;
  making it the default path for all phases is a separate,
  later enablement step.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Driver, Machine, Node}
  alias CosmoHost.Cognitiveos
  alias CosmoHost.Cognitiveos.{Canonical, Kernel, Store, Tables}

  # §4.3, §5.3(b): only coupling-propagated items may be deferred
  # (the two source kinds `propagate_coupling_evidence/6` takes).
  @deferrable_kinds ["coupling", "emergence"]

  @type t :: %__MODULE__{}

  defstruct store: nil,
            transitions: %{},
            seqs: %{},
            pending: %{},
            driver: nil,
            live: false,
            spacetime: nil,
            settled: true,
            external_receipts: MapSet.new()

  # ------------------------------------------------------------------
  # Construction + enablement flag

  @doc """
  A fresh runtime over a fresh store. Options: `:store`, `:driver`
  (see the moduledoc), `:live` (also persist through the W4 Tables
  layer / facade live path), `:spacetime` (a `fn node_id, seq, kind
  -> %{"collapse_id" => _, "assembly_id" => _} | nil end` supplying
  the §2.3 citation in a both-layers host), `:settled` (the §5.3(b)
  settled fact — a boolean, or a `fn runtime, node_id -> boolean
  end`; vacuous/true in a CognitiveOS-only host), and
  `:external_receipts` (a MapSet of receipt ids recorded outside
  this runtime that provenance may also resolve against).
  """
  def new(opts \\ []) do
    %__MODULE__{
      store: Keyword.get(opts, :store, Store.new()),
      driver: Keyword.get(opts, :driver, &__MODULE__.default_driver/2),
      live: Keyword.get(opts, :live, false),
      spacetime: Keyword.get(opts, :spacetime),
      settled: Keyword.get(opts, :settled, true),
      external_receipts: Keyword.get(opts, :external_receipts, MapSet.new())
    }
  end

  @doc "Whether the host config enables this seam for production phases (default: false)."
  def enabled? do
    :cosmo_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:enabled, false)
  end

  @doc """
  The production driver: `Driver.transition_with_seq/2` (the §6
  discipline, unchanged), which returns the seq the driver's own
  mirror step assigned to this transition — never re-read from the
  node, where a concurrent caller may have moved it on.
  """
  def default_driver(node_id, event), do: Driver.transition_with_seq(node_id, event)

  @doc "The runtime's artefact store (the record the readout derives from)."
  def store(rt), do: rt.store

  @doc "The node's latest superposition (any generation, any derived status), or nil."
  def superposition_for(rt, node_id) do
    rt.store
    |> Store.superpositions()
    |> Enum.filter(&(&1["node_id"] == node_id))
    |> Enum.sort_by(& &1["generation"])
    |> List.last()
  end

  @doc "The seq of the node's most recent transition this runtime drove (0 if none)."
  def seq_of(rt, node_id) do
    case Map.fetch(rt.seqs, node_id) do
      {:ok, seq} ->
        seq

      :error ->
        with pid when is_pid(pid) <- Node.whereis(node_id),
             {:ok, machine} <- Node.read(node_id) do
          length(Machine.history(machine))
        else
          _ -> 0
        end
    end
  end

  # ------------------------------------------------------------------
  # Opening (M2, §4.2) — one superposition per phase node

  @doc """
  Open the node's superposition (generation 1, or the next
  generation when none is open): `branch_specs` is the W4 store's
  spec list (`slug` / `candidate_state` / `label` / `seed_weight`).
  The opening is keyed to the node's current cut. Returns
  `{:ok, runtime, superposition}`, `{:refusal, why, runtime}`, or
  `{:error, reason, runtime}` (live persistence only).
  """
  def open_phase(rt, node_id, branch_specs, opts \\ []) do
    graph_id = Keyword.get(opts, :graph_id, Continuum.graph_of(node_id))
    opened_seq = seq_of(rt, node_id)
    cut = [[node_id, opened_seq]]

    case Store.open_superposition(
           rt.store,
           view(rt, node_id),
           node_id,
           graph_id,
           cut,
           opened_seq,
           branch_specs
         ) do
      {:ok, store, sup} ->
        rt = %{rt | store: store}

        if rt.live do
          case persist_superposition(rt, sup) do
            :ok -> {:ok, rt, sup}
            {:error, reason} -> {:error, reason, rt}
          end
        else
          {:ok, rt, sup}
        end

      {:refusal, why} ->
        {:refusal, why, rt}
    end
  end

  # ------------------------------------------------------------------
  # Receipts + evidence accrual (§4.1, I3)

  @doc """
  Record a receipt for the phase's work (the §5.1 receipts model;
  in live mode also seeded through `Driver.seed_receipt/4`).
  Evidence items accrued afterwards cite this receipt id as their
  provenance, and provenance that resolves against no recorded
  receipt is refused by the store — there is no weight-affecting
  input without a recorded ref.
  """
  def record_receipt(rt, receipt_id, tool, outcome, detail \\ "") do
    store = Store.seed_receipt(rt.store, receipt_id, tool, outcome, detail)
    rt = %{rt | store: store}

    if rt.live do
      case Driver.seed_receipt(receipt_id, tool, outcome, detail) do
        {:ok, _} -> {:ok, rt}
        {:error, reason} -> {:error, reason, rt}
      end
    else
      {:ok, rt}
    end
  end

  @doc """
  Note an evidence item as recorded against the node but not yet
  accrued. This is the runtime's recorded-but-unapplied set: while
  it is non-empty the superposition is not *current* (§5.3(b)) and a
  LAND drive is refused `stale_superposition`. Accruing the item
  (same `evidence_id`, branch and kind), a REPROPOSE, or
  `defer_evidence/4` (deferrable kinds) clears it.
  """
  def note_evidence(rt, node_id, item) do
    %{rt | pending: Map.update(rt.pending, node_id, [item], &(&1 ++ [item]))}
  end

  @doc "Evidence items recorded against the node but not yet accrued (§5.3(b) currency)."
  def pending_evidence(rt, node_id), do: Map.get(rt.pending, node_id, [])

  @doc """
  Explicitly defer a pending coupling-propagated item (§4.3,
  §5.3(b)): a `deferred_evidence` report row is recorded against the
  latest snapshot and the item leaves the pending set; no weight
  moves. Returns `{:ok, runtime}`, `{:refusal, why, runtime}`
  (`node_landed`, `no_open_superposition`, `no_pending_evidence`,
  `not_deferrable`), or `{:error, reason, runtime}` when the live
  insert fails — the item then stays pending, because that row is the
  only durable record of the deferral.
  """
  def defer_evidence(rt, node_id, evidence_id, reason) do
    sup = Store.open_superposition_for(rt.store, node_id)
    items = Enum.filter(pending_evidence(rt, node_id), &(&1["evidence_id"] == evidence_id))
    # One evidence id may name several items; only a deferrable one leaves.
    item = Enum.find(items, &(&1["kind"] in @deferrable_kinds))

    cond do
      MapSet.member?(landed_nodes(rt), node_id) ->
        {:refusal, "node_landed", rt}

      sup == nil ->
        {:refusal, "no_open_superposition", rt}

      items == [] ->
        {:refusal, "no_pending_evidence", rt}

      item == nil ->
        {:refusal, "not_deferrable", rt}

      true ->
        sup_id = sup["superposition_id"]
        snapshot_seq = Store.latest_snapshot(rt.store, sup_id)["snapshot_seq"]
        report = %{"evidence_id" => evidence_id, "reason" => reason}

        store =
          Store.record_report(rt.store, sup_id, snapshot_seq, "deferred_evidence", report)

        case persist_deferral(rt, List.last(Store.reports(store))) do
          :ok -> {:ok, delete_pending(%{rt | store: store}, node_id, item)}
          {:error, reason} -> {:error, reason, rt}
        end
    end
  end

  defp persist_deferral(%{live: false}, _row), do: :ok

  defp persist_deferral(_rt, row) do
    with :ok <- Tables.ensure_tables(), do: Tables.insert_report(row)
  end

  @doc "The §5.3(b) currency report for a node: current, settled, and what is pending."
  def currency(rt, node_id) do
    %{
      "current" => pending_evidence(rt, node_id) == [],
      "settled" => settled?(rt, node_id),
      "pending_evidence_ids" => Enum.map(pending_evidence(rt, node_id), & &1["evidence_id"])
    }
  end

  @doc """
  Accrue one recorded evidence batch against the node's open
  superposition (§4.1 — the only way weights move). The batch's
  items cite recorded receipts as provenance; the accrual cut
  defaults to the node's current cut (`:cut` overrides, for hosts
  recording accrual against an earlier cut). Returns
  `{:ok, runtime, snapshot}` or `{:refusal, why, runtime}`.
  """
  def accrue(rt, node_id, batch, opts \\ []) do
    case Store.open_superposition_for(rt.store, node_id) do
      nil ->
        {:refusal, "no_open_superposition", rt}

      sup ->
        cut = Keyword.get(opts, :cut, [[node_id, seq_of(rt, node_id)]])

        case Store.accrue_evidence(
               rt.store,
               view(rt, node_id),
               sup["superposition_id"],
               cut,
               batch
             ) do
          {:ok, store, snapshot} ->
            updated_rt = %{rt | store: store} |> clear_pending(node_id, batch)

            if updated_rt.live do
              case Tables.insert_snapshot(snapshot) do
                outcome when outcome in [:ok, :already_recorded] -> {:ok, updated_rt, snapshot}
                {:error, reason} -> {:error, reason, rt}
              end
            else
              {:ok, updated_rt, snapshot}
            end

          {:refusal, why} ->
            {:refusal, why, rt}
        end
    end
  end

  # Applied items leave the pending set. The same evidence id on another
  # branch or of another kind is a different item and stays.
  defp clear_pending(rt, node_id, batch) do
    applied = MapSet.new(batch, &pending_key/1)

    %{
      rt
      | pending:
          Map.update(rt.pending, node_id, [], fn items ->
            Enum.reject(items, &MapSet.member?(applied, pending_key(&1)))
          end)
    }
  end

  defp delete_pending(rt, node_id, item),
    do: %{rt | pending: Map.update!(rt.pending, node_id, &List.delete(&1, item))}

  defp pending_key(item), do: {item["evidence_id"], item["target_branch_id"], item["kind"]}

  # ------------------------------------------------------------------
  # The lifecycle wrapper — drive one kernel event, attach §4.3

  @doc """
  Drive one kernel event on one node through the driver and attach
  the CognitiveOS effect §4.3 assigns to it (see the moduledoc).
  Options: `:designated` (a branch id to designate at a GATE/LAND
  emergence, §5.2), `:spacetime` (the §2.3 citation for this
  transition), `:extra_batches` (REPROPOSE post-snapshot batches,
  §5.4; pending items not in them follow as one more batch).

  Returns `{:ok, runtime, result}` where `result` carries the
  transition (`seq`, `event`, `from`, `to`) plus `"emergence"` (the
  emergence record, with its W4 Tables row under `"tables_row"`,
  or nil), `"emergence_refusal"`, `"resuperposed"`,
  `"resuperpose_refusal"`, `"pending_refusal"` (the re-superposition
  stands but the pending batch was refused and stays pending) and
  `"currency"` as applicable;
  `{:refused, why, runtime}` when the kernel machine, the driver's
  evidence leg, or the §5.3 driver-layer LAND precheck refuses —
  in every refusal nothing is mirrored and no emergence is written;
  or `{:error, reason, runtime}`.
  """
  def transition(rt, node_id, event, opts \\ []) do
    event = normalize_event(event)

    case land_precheck(rt, node_id, event, opts) do
      :ok ->
        case rt.driver.(node_id, event) do
          {:ok, record, seq} ->
            rt = register_transition(rt, node_id, seq, event)
            attach(rt, node_id, event, record, seq, opts)

          {:refused, why} ->
            {:refused, why, rt}

          {:error, reason} ->
            {:error, reason, rt}
        end

      {:refusal, why} ->
        {:refused, why, rt}
    end
  end

  # §5.3 order of operations, steps (1)–(2): before a LAND is driven
  # for a node carrying a superposition, the superposition must be
  # current and settled at the LAND cut, and the branch that would
  # emerge must be a `landed` candidate. Refusal here means the
  # kernel transition is never driven — a named refusal in the run
  # record, never a mirrored transition or emergence.
  defp land_precheck(rt, node_id, %{"type" => "LAND"}, opts) do
    case Store.open_superposition_for(rt.store, node_id) do
      nil ->
        :ok

      sup ->
        emerged_id =
          Keyword.get(opts, :designated) ||
            rt.store
            |> Store.current_weights(sup["superposition_id"])
            |> Kernel.argmax()
            |> elem(0)

        branch = Enum.find(sup["branches"], &(&1["branch_id"] == emerged_id))

        cond do
          pending_evidence(rt, node_id) != [] -> {:refusal, "stale_superposition"}
          not settled?(rt, node_id) -> {:refusal, "unsettled_superposition"}
          branch == nil -> {:refusal, "unknown_branch"}
          branch["candidate_state"] != "landed" -> {:refusal, "candidate_state_mismatch"}
          true -> :ok
        end
    end
  end

  defp land_precheck(_rt, _node_id, _event, _opts), do: :ok

  defp register_transition(rt, node_id, seq, event) do
    entry = %{
      "event" => event["type"],
      "question" => if(event["type"] == "GATE", do: event["question"], else: nil),
      "evidence_ref" => if(event["type"] == "LAND", do: event["evidenceRef"], else: nil),
      "cut" => [[node_id, seq]]
    }

    %{
      rt
      | transitions: Map.put(rt.transitions, {node_id, seq}, entry),
        seqs: Map.put(rt.seqs, node_id, seq)
    }
  end

  defp attach(rt, node_id, event, record, seq, opts) do
    base = %{
      "node_id" => node_id,
      "seq" => seq,
      "event" => event["type"],
      "from" => record["from"],
      "to" => record["to"],
      "emergence" => nil,
      "emergence_refusal" => nil,
      "resuperposed" => nil,
      "resuperpose_refusal" => nil,
      "pending_refusal" => nil,
      "currency" => nil
    }

    case event["type"] do
      "GATE" ->
        emerge_and_reply(rt, node_id, "gate", seq, base, opts)

      "LAND" ->
        emerge_and_reply(rt, node_id, "land", seq, base, opts)

      "REPROPOSE" ->
        resuperpose_and_reply(rt, node_id, seq, base, opts)

      type when type in ["GATE_APPROVE", "GATE_REJECT", "RESUME"] ->
        {:ok, rt, %{base | "currency" => currency(rt, node_id)}}

      _other ->
        {:ok, rt, base}
    end
  end

  # Gate emergence follows the kernel transition (§5.2); land
  # emergence follows it too, its extra driver-layer guards having
  # run in `land_precheck/4` (§5.3). A refusal here is recorded on
  # the result, never mirrored: the kernel transition stands, no
  # emergence row is written.
  defp emerge_and_reply(rt, node_id, kind, seq, base, opts) do
    case Store.open_superposition_for(rt.store, node_id) do
      nil ->
        {:ok, rt, base}

      sup ->
        sup_id = sup["superposition_id"]
        designated = Keyword.get(opts, :designated)
        spacetime = Keyword.get(opts, :spacetime) || spacetime_for(rt, node_id, seq, kind)

        if spacetime == nil and rt.spacetime != nil do
          # §2.3 rule 2: the refused Spacetime collapse writes no emergence.
          {:ok, rt, %{base | "emergence_refusal" => "spacetime_collapse_refused"}}
        else
          emerge(rt, sup_id, node_id, kind, seq, designated, spacetime, base)
        end
    end
  end

  defp emerge(rt, sup_id, node_id, kind, seq, designated, spacetime, base) do
    view = view(rt, node_id)

    result =
      cond do
        rt.live and kind == "gate" ->
          Cognitiveos.emerge_at_gate_live(
            rt.store,
            view,
            sup_id,
            %{"seq" => seq},
            designated,
            spacetime
          )

        rt.live ->
          Cognitiveos.emerge_at_land_live(
            rt.store,
            view,
            sup_id,
            %{"seq" => seq},
            designated,
            spacetime
          )

        kind == "gate" ->
          Store.emerge_at_gate(
            rt.store,
            view,
            sup_id,
            %{"seq" => seq},
            designated,
            spacetime,
            Cognitiveos.emergence_receipt_id(node_id, seq, kind)
          )

        true ->
          Store.emerge_at_land(
            rt.store,
            view,
            sup_id,
            %{"seq" => seq},
            designated,
            spacetime,
            Cognitiveos.emergence_receipt_id(node_id, seq, kind)
          )
      end

    case result do
      {:ok, store, record} ->
        record = Map.put(record, "tables_row", Tables.emergence_row(record))
        {:ok, %{rt | store: store}, %{base | "emergence" => record}}

      {:refusal, why} ->
        {:ok, rt, %{base | "emergence_refusal" => why}}

      {:error, reason, store} ->
        {:error, reason, %{rt | store: store}}
    end
  end

  defp resuperpose_and_reply(rt, node_id, seq, base, opts) do
    if Enum.any?(Store.superpositions(rt.store), &(&1["node_id"] == node_id)) do
      extra_batches = Keyword.get(opts, :extra_batches, [])

      case Store.resuperpose(
             rt.store,
             view(rt, node_id),
             node_id,
             %{"seq" => seq},
             extra_batches
           ) do
        {:ok, store, sup} ->
          applied = Enum.flat_map(extra_batches, fn {_cut, batch} -> batch end)
          rt = clear_pending(%{rt | store: store}, node_id, applied)
          {rt, refusal} = accrue_pending(rt, node_id, sup["superposition_id"], seq)
          base = %{base | "resuperposed" => sup, "pending_refusal" => refusal}

          if rt.live do
            case persist_superposition(rt, sup) do
              :ok -> {:ok, rt, base}
              {:error, reason} -> {:error, reason, rt}
            end
          else
            {:ok, rt, base}
          end

        {:refusal, why} ->
          {:ok, rt, %{base | "resuperpose_refusal" => why}}
      end
    else
      {:ok, rt, base}
    end
  end

  # §5.4: recorded evidence not yet applied goes into the new
  # generation as one batch at the REPROPOSE cut. Kept apart from
  # `Store.resuperpose/5`'s all-or-nothing `extra_batches`, so a
  # refused pending item never blocks the re-superposition.
  defp accrue_pending(rt, node_id, sup_id, seq) do
    case pending_evidence(rt, node_id) do
      [] ->
        {rt, nil}

      batch ->
        cut = [[node_id, seq]]

        case Store.accrue_evidence(rt.store, view(rt, node_id), sup_id, cut, batch) do
          {:ok, store, _snapshot} -> {clear_pending(%{rt | store: store}, node_id, batch), nil}
          {:refusal, why} -> {rt, why}
        end
    end
  end

  defp spacetime_for(rt, node_id, seq, kind) do
    if is_function(rt.spacetime, 3), do: rt.spacetime.(node_id, seq, kind), else: nil
  end

  # Live persistence of a superposition, all its snapshots and its
  # reports (the `restored_trace` of a re-superposition) through
  # the W4 Tables layer (the facade's live path persists emergences;
  # openings and re-superpositions have no facade live function, so
  # the same Tables calls are made here, in the same order).
  defp persist_superposition(rt, sup) do
    sup_id = sup["superposition_id"]

    with :ok <- Tables.ensure_tables() do
      case Tables.insert_superposition(sup) do
        outcome when outcome in [:inserted, :already_recorded] ->
          snapshots =
            Enum.reduce_while(Store.snapshots_for(rt.store, sup_id), :ok, fn snapshot, :ok ->
              case Tables.insert_snapshot(snapshot) do
                outcome when outcome in [:ok, :already_recorded] -> {:cont, :ok}
                {:error, _} = error -> {:halt, error}
                other -> {:halt, {:error, other}}
              end
            end)

          with :ok <- snapshots, do: persist_reports(rt, sup_id)

        {:error, _} = error ->
          error
      end
    else
      {:error, _} = error -> error
    end
  end

  defp persist_reports(rt, sup_id) do
    rt.store
    |> Store.reports()
    |> Enum.filter(&(&1["superposition_id"] == sup_id))
    |> Enum.reduce_while(:ok, fn report, :ok ->
      case Tables.insert_report(report) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Level instrumentation (§6) — a derived view over the record alone
  #
  # The level names (alpha / beta / gamma / delta / omega) are the
  # owner's vocabulary for the readout's bands; every value reported
  # here is a measurement computed from the recorded snapshot
  # history — concentration, normalised entropy (H_micro) and
  # effective branch count (Neff_micro) per §6.1, plus the window
  # data (snapshot seqs, distinct transition seqs, sustainment
  # booleans) the two-part §6.2 rule consumed. Nothing is stored:
  # recomputing over the same record returns the same report.

  @doc """
  The level report for a node's current (latest-generation)
  superposition: the §6.2 readout (`level`, `band`) together with
  the measured quantities behind it — the current snapshot's
  concentration / H_micro / Neff_micro, the per-snapshot measures,
  and the sustainment window data, plus the `constants` the rule was
  read with (§6.2). A plain string-keyed map, serialisable as-is
  (`readout_json/2`).
  """
  def readout(rt, node_id) do
    case superposition_for(rt, node_id) do
      nil -> {:error, "no_superposition"}
      sup -> {:ok, report(rt, sup)}
    end
  end

  @doc "The level report for one superposition by id (any generation)."
  def readout_for_superposition(rt, sup_id) do
    case Store.fetch_superposition(rt.store, sup_id) do
      {:ok, sup} -> {:ok, report(rt, sup)}
      :error -> {:error, "superposition_not_found"}
    end
  end

  @doc "The node's level report as a canonical JSON string (§8.2 serialisation)."
  def readout_json(rt, node_id) do
    case readout(rt, node_id) do
      {:ok, report} -> {:ok, Canonical.encode(report)}
      {:error, _} = error -> error
    end
  end

  @doc """
  Level reports for every node of a graph (latest generation per
  node), as one map: `%{"graph_id" => _, "nodes" => [report, …]}`
  sorted by node id.
  """
  def graph_readout(rt, graph_id) do
    nodes =
      rt.store
      |> Store.superpositions()
      |> Enum.filter(&(&1["graph_id"] == graph_id))
      |> Enum.group_by(& &1["node_id"])
      |> Enum.map(fn {_node, sups} -> sups |> Enum.sort_by(& &1["generation"]) |> List.last() end)
      |> Enum.map(&report(rt, &1))
      |> Enum.sort_by(& &1["node_id"])

    %{"graph_id" => graph_id, "nodes" => nodes}
  end

  defp report(rt, sup) do
    sup_id = sup["superposition_id"]
    node_id = sup["node_id"]

    history =
      rt.store
      |> Store.snapshots_for(sup_id)
      |> Enum.map(fn row ->
        %{
          "snapshot_seq" => row["snapshot_seq"],
          "weights" => Kernel.weights_from_vector(row["weights"]),
          "cut" => row["cut"]
        }
      end)

    readout = Kernel.level_readout(history, node_id)
    constants = Kernel.readout_constants()

    per_snapshot =
      Enum.map(history, fn snap ->
        measures = Kernel.coherence_report(snap["weights"])

        %{
          "snapshot_seq" => snap["snapshot_seq"],
          "cut" => snap["cut"],
          "concentration" => measures["concentration"],
          "h_micro" => measures["h_micro"],
          "neff_micro" => measures["neff_micro"]
        }
      end)

    window_seqs = readout["window_snapshot_seqs"]

    distinct_transition_seqs =
      history
      |> Enum.filter(&(&1["snapshot_seq"] in window_seqs))
      |> Enum.map(fn snap ->
        case Enum.find(snap["cut"], fn [n, _s] -> n == node_id end) do
          [_n, s] -> s
          nil -> nil
        end
      end)
      |> Enum.uniq()
      |> length()

    emergences =
      rt.store
      |> Store.emergences()
      |> Enum.filter(&(&1["superposition_id"] == sup_id))
      |> Enum.sort_by(& &1["transition_seq"])
      |> Enum.map(
        &Map.take(&1, [
          "emergence_id",
          "kind",
          "transition_seq",
          "emerged_branch_id",
          "emerged_state"
        ])
      )

    %{
      "node_id" => node_id,
      "graph_id" => sup["graph_id"],
      "superposition_id" => sup_id,
      "generation" => sup["generation"],
      "status" => Store.status(rt.store, sup),
      "level" => readout["level"],
      "band" => readout["band"],
      "measurements" => %{
        "concentration" => readout["concentration"],
        "h_micro" => readout["h_micro"],
        "neff_micro" => readout["neff_micro"],
        "branch_count" => length(sup["branches"])
      },
      "window" => %{
        "snapshot_seqs" => window_seqs,
        "snapshot_count" => length(window_seqs),
        "required_snapshots" => constants["sustain_snapshots"],
        "distinct_transition_seqs" => distinct_transition_seqs,
        "required_transitions" => constants["sustain_transitions"],
        "sustain_mult" => readout["sustain_mult"],
        "sustain_conv" => readout["sustain_conv"]
      },
      "snapshots" => per_snapshot,
      "emergences" => emergences,
      "constants" => constants
    }
  end

  # ------------------------------------------------------------------
  # The injected record view (SPEC §9 / Spacetime §5.1 pattern):
  # facts the store needs, supplied from this runtime's own record —
  # the transitions it drove, the receipts it recorded, and the
  # §5.3(b) facts — never a live external read inside an operation.

  defp view(rt, node_id) do
    %{
      transitions: rt.transitions,
      resolves: fn id -> receipt_resolves?(rt, id) end,
      landed_nodes: landed_nodes(rt),
      current: pending_evidence(rt, node_id) == [],
      settled: settled?(rt, node_id)
    }
  end

  defp receipt_resolves?(rt, id) do
    Store.fetch_receipt(rt.store, id) != :error or MapSet.member?(rt.external_receipts, id)
  end

  defp landed_nodes(rt) do
    rt.transitions
    |> Enum.filter(fn {{_node, _seq}, transition} -> transition["event"] == "LAND" end)
    |> Enum.map(fn {{node, _seq}, _transition} -> node end)
    |> MapSet.new()
  end

  defp settled?(rt, node_id) do
    if is_function(rt.settled, 2), do: rt.settled.(rt, node_id), else: rt.settled
  end

  # Events arrive as JSON maps (string keys, possibly atom-keyed
  # from Elixir callers): normalise exactly as the driver does.
  defp normalize_event(event) do
    event
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.put_new("at", Continuum.iso_now())
  end
end
