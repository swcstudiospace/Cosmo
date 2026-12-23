defmodule OmegaHost.Cognitiveos.Runtime do
  @moduledoc """
  The runtime seam (W5): CognitiveOS attached to the host's continuum
  phase lifecycle, so a phase node carries one superposition across
  its life — opened when the phase opens, accruing evidence from the
  phase's recorded receipts, emerging at GATE and LAND, and
  re-superposing at REPROPOSE.

  ## Seam choice and justification

  The host's architecture offers three candidate seams; this module
  follows the codebase's own patterns:

    * `OmegaHost.Continuum.Driver` is the single writer path for
      kernel transitions (kernel SPEC §6 order: evidence precheck →
      node process → ledger → flow → snapshot), and both peer-layer
      facades (`OmegaHost.Spacetime`, `OmegaHost.Cognitiveos`)
      compose *after* it — the W4 facade's moduledoc states the
      composition exactly: "the kernel `Driver` has driven the
      transition … the CognitiveOS layer then writes the
      `cognitiveos.emergence` receipt plus the rows". This module is
      that composition, made lifecycle-complete: a **driver wrapper**
      that calls the driver, registers the recorded transition, and
      attaches the CognitiveOS effect the SPEC assigns to that event
      (§4.3's trigger table).
    * A supervised per-node process was rejected: `OmegaHost.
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
      the prior generation's latest weights exactly (§5.4);
    * `ACTIVATE` / `HOLD` / `BLOCK` → no CognitiveOS effect.

  ## Plane modes

  The runtime threads an `OmegaHost.Cognitiveos.Store` (the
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
  `Driver.transition/2` plus the seq the driver's own mirror rule
  assigns (`length(history)`); tests inject a plane whose ledger leg
  is an in-memory receipt set, driving the real `Machine` through
  the real `Node` processes.

  ## Enablement

  `enabled?/0` reads the host's config-flag pattern
  (`config :omega_host, OmegaHost.Cognitiveos.Runtime, enabled: …`,
  the same shape as the Ledger/Flow/Reconciler flags) and defaults
  to **false**: this module is not wired into the supervised host
  and no production phase routes through it until that flag is set
  and a live-plane proof has run. The seam is callable today;
  making it the default path for all phases is a separate,
  later enablement step.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Driver, Machine, Node}
  alias OmegaHost.Cognitiveos
  alias OmegaHost.Cognitiveos.{Canonical, Kernel, Store, Tables}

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
    :omega_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:enabled, false)
  end

  @doc """
  The production driver: `Driver.transition/2` (the §6 discipline,
  unchanged), with the transition's seq taken exactly as the
  driver's mirror step computes it — the length of the node's
  machine history after the transition.
  """
  def default_driver(node_id, event) do
    case Driver.transition(node_id, event) do
      {:ok, record} ->
        seq = node_id |> Node.machine() |> Machine.history() |> length()
        {:ok, record, seq}

      {:refused, _why} = refused ->
        refused

      {:error, _reason} = error ->
        error
    end
  end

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
        case Node.whereis(node_id) do
          pid when is_pid(pid) -> node_id |> Node.machine() |> Machine.history() |> length()
          nil -> 0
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
        updated_rt = %{rt | store: store}

        if rt.live do
          case persist_superposition(updated_rt, sup) do
            :ok -> {:ok, updated_rt, sup}
            # Keep the opened superposition in the returned runtime:
            # a partial Tables write is durable, so discarding it
            # would re-open generation 1 against those rows.
            # `retry_open_phase/2` re-persists idempotently.
            {:error, reason} -> {:error, reason, updated_rt}
          end
        else
          {:ok, updated_rt, sup}
        end

      {:refusal, why} ->
        {:refusal, why, rt}
    end
  end

  @doc """
  Retry live persistence for the node's already-opened
  superposition (e.g. after `open_phase/4` returned
  `{:error, _, rt}` with the superposition retained). Idempotent:
  Tables inserts already recorded are `:already_recorded` no-ops.
  """
  def retry_open_phase(rt, node_id) do
    case Store.open_superposition_for(rt.store, node_id) do
      nil ->
        {:error, {:no_open_superposition, node_id}, rt}

      sup ->
        if rt.live do
          case persist_superposition(rt, sup) do
            :ok -> {:ok, rt, sup}
            {:error, reason} -> {:error, reason, rt}
          end
        else
          {:ok, rt, sup}
        end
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
    if rt.live do
      # Seed durably first: on failure the in-memory store is
      # untouched, so an unpersisted receipt never resolves provenance.
      case Driver.seed_receipt(receipt_id, tool, outcome, detail) do
        {:ok, _} -> {:ok, %{rt | store: Store.seed_receipt(rt.store, receipt_id, tool, outcome, detail)}}
        {:error, reason} -> {:error, reason, rt}
      end
    else
      {:ok, %{rt | store: Store.seed_receipt(rt.store, receipt_id, tool, outcome, detail)}}
    end
  end

  @doc """
  Note an evidence item as recorded against the node but not yet
  accrued. This is the runtime's recorded-but-unapplied set: while
  it is non-empty the superposition is not *current* (§5.3(b)) and a
  LAND drive is refused `stale_superposition`. Accruing the item
  (by `evidence_id`) clears it.
  """
  def note_evidence(rt, node_id, item) do
    %{rt | pending: Map.update(rt.pending, node_id, [item], &(&1 ++ [item]))}
  end

  @doc "Evidence items recorded against the node but not yet accrued (§5.3(b) currency)."
  def pending_evidence(rt, node_id), do: Map.get(rt.pending, node_id, [])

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
                # Keep the validated snapshot (and restore pending,
                # so the node still reads stale) — `retry_accrue/2`
                # persists this exact snapshot instead of deriving a
                # new seq that could conflict with a partial write.
                {:error, reason} -> {:error, reason, %{updated_rt | pending: rt.pending}}
              end
            else
              {:ok, updated_rt, snapshot}
            end

          {:refusal, why} ->
            {:refusal, why, rt}
        end
    end
  end

  @doc """
  Retry live persistence of the latest snapshot after `accrue/4`
  returned `{:error, _, rt}` with that snapshot retained. Persists
  the exact recorded snapshot (no new seq is derived), then clears
  its pending evidence.
  """
  def retry_accrue(rt, node_id) do
    with sup when not is_nil(sup) <- Store.open_superposition_for(rt.store, node_id),
         snapshot when not is_nil(snapshot) <-
           Store.latest_snapshot(rt.store, sup["superposition_id"]) do
      if rt.live do
        case Tables.insert_snapshot(snapshot) do
          outcome when outcome in [:ok, :already_recorded] ->
            {:ok, clear_pending(rt, node_id, snapshot["batch"]), snapshot}

          {:error, reason} ->
            {:error, reason, rt}
        end
      else
        {:ok, clear_pending(rt, node_id, snapshot["batch"]), snapshot}
      end
    else
      _ -> {:error, {:no_snapshot_to_retry, node_id}, rt}
    end
  end

  defp clear_pending(rt, node_id, batch) do
    ids = MapSet.new(Enum.map(batch, & &1["evidence_id"]))

    %{
      rt
      | pending:
          Map.update(rt.pending, node_id, [], fn items ->
            Enum.reject(items, &MapSet.member?(ids, &1["evidence_id"]))
          end)
    }
  end

  # ------------------------------------------------------------------
  # The lifecycle wrapper — drive one kernel event, attach §4.3

  @doc """
  Drive one kernel event on one node through the driver and attach
  the CognitiveOS effect §4.3 assigns to it (see the moduledoc).
  Options: `:designated` (a branch id to designate at a GATE/LAND
  emergence, §5.2), `:spacetime` (the §2.3 citation for this
  transition), `:extra_batches` (REPROPOSE post-snapshot batches,
  §5.4).

  Returns `{:ok, runtime, result}` where `result` carries the
  transition (`seq`, `event`, `from`, `to`) plus `"emergence"` (the
  emergence record, with its W4 Tables row under `"tables_row"`,
  or nil), `"emergence_refusal"`, `"resuperposed"`,
  `"resuperpose_refusal"` and `"currency"` as applicable;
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

            try do
              attach(rt, node_id, event, record, seq, opts)
            rescue
              e -> {:error, {:invalid_transition_payload, Exception.message(e)}, rt}
            end

          {:refused, why} ->
            {:refused, why, rt}

          {:error, reason} ->
            {:error, reason, rt}
        end

      {:refusal, why} ->
        {:refused, why, rt}
    end
  end

  @doc """
  Retry the emergence attach for an already-driven GATE/LAND transition
  (`seq` as recorded by this runtime), e.g. after a live persist failure
  returned the pre-emergence store. The kernel transition is not driven
  again. Options are those of `transition/4` (`:designated`, `:spacetime`).
  Returns `{:ok, runtime, result}`, `{:error, reason, runtime}`.
  """
  def retry_emergence(rt, node_id, seq, opts \\ []) do
    case Map.fetch(rt.transitions, {node_id, seq}) do
      {:ok, %{"event" => event}} when event in ["GATE", "LAND"] ->
        kind = if event == "GATE", do: "gate", else: "land"
        base = transition_base(node_id, seq, event, if(kind == "gate", do: "gated", else: "landed"))

        try do
          emerge_and_reply(rt, node_id, kind, seq, base, opts)
        rescue
          e -> {:error, {:invalid_transition_payload, Exception.message(e)}, rt}
        end

      _ ->
        {:error, {:no_such_transition, {node_id, seq}}, rt}
    end
  end

  @doc """
  Retry the re-superposition attach for an already-driven REPROPOSE
  transition (`seq`), e.g. after a live persist failure returned the
  pre-resuperpose runtime. The kernel transition is not driven again.
  """
  def retry_resuperpose(rt, node_id, seq, opts \\ []) do
    case Map.fetch(rt.transitions, {node_id, seq}) do
      {:ok, %{"event" => "REPROPOSE"}} ->
        base = transition_base(node_id, seq, "REPROPOSE", "proposed")

        try do
          resuperpose_and_reply(rt, node_id, seq, base, opts)
        rescue
          e -> {:error, {:invalid_transition_payload, Exception.message(e)}, rt}
        end

      _ ->
        {:error, {:no_such_transition, {node_id, seq}}, rt}
    end
  end

  defp transition_base(node_id, seq, event, to) do
    %{
      "node_id" => node_id,
      "seq" => seq,
      "event" => event,
      "from" => nil,
      "to" => to,
      "emergence" => nil,
      "emergence_refusal" => nil,
      "resuperposed" => nil,
      "resuperpose_refusal" => nil,
      "currency" => nil
    }
  end

  # §5.3 order of operations, steps (1)–(2): before a LAND is driven
  # for a node carrying a superposition, the superposition must be
  # current and settled at the LAND cut, and the branch that would
  # emerge must be a `landed` candidate. Refusal here means the
  # kernel transition is never driven — a named refusal in the run
  # record, never a mirrored transition or emergence.
  defp land_precheck(rt, node_id, %{"type" => "LAND"}, opts) do
    case superposition_for(rt, node_id) do
      nil ->
        :ok

      latest ->
        case Store.status(rt.store, latest) do
          "land_emerged" -> {:refusal, "superposition_closed"}
          "resuperposed" -> {:refusal, "superposition_superseded"}
          _ -> land_precheck_open(rt, node_id, opts)
        end
    end
  end

  defp land_precheck_open(rt, node_id, opts) do
    case Store.open_superposition_for(rt.store, node_id) do
      nil ->
        :ok

      sup ->
        emerged_id = Keyword.get(opts, :designated) || argmax_id(rt, sup)
        branches = if is_list(sup["branches"]), do: sup["branches"], else: []
        branch = Enum.find(branches, &(&1["branch_id"] == emerged_id))

        cond do
          pending_evidence(rt, node_id) != [] -> {:refusal, "stale_superposition"}
          not settled?(rt, node_id) -> {:refusal, "unsettled_superposition"}
          emerged_id == nil -> {:refusal, "invalid_current_weights"}
          branch == nil -> {:refusal, "unknown_branch"}
          branch["candidate_state"] != "landed" -> {:refusal, "candidate_state_mismatch"}
          true -> :ok
        end
    end
  end

  # A missing/corrupt current vector has no argmax: nil here becomes
  # the `invalid_current_weights` refusal above, never a raise.
  defp argmax_id(rt, sup) do
    rt.store
    |> Store.current_weights(sup["superposition_id"])
    |> Kernel.argmax()
    |> case do
      {id, _weight} when is_binary(id) -> id
      _other -> nil
    end
  rescue
    _ -> nil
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
        view = if kind == "land", do: view(rt, node_id, {node_id, seq}), else: view(rt, node_id)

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
            # A non-canonical payload surfaces here as an error on the
            # pre-emergence runtime (transition already registered, so
            # a corrected retry is possible) instead of raising out
            # of the attach and losing the distinction.
            try do
              record = Map.put(record, "tables_row", Tables.emergence_row(record))
              {:ok, %{rt | store: store}, %{base | "emergence" => record}}
            rescue
              e in ArgumentError -> {:error, {:invalid_transition_payload, e.message}, rt}
            end

          {:refusal, why} ->
            {:ok, rt, %{base | "emergence_refusal" => why}}

          {:error, reason, store} ->
            {:error, reason, %{rt | store: store}}

          {:error, reason} ->
            {:error, reason, rt}
        end
    end
  end

  defp resuperpose_and_reply(rt, node_id, seq, base, opts) do
    # A generation already written for this REPROPOSE (a retry after
    # a live persist failure retained it) is persisted as-is, never
    # re-derived as a fresh generation against partial durable rows.
    existing =
      Enum.find(
        Store.superpositions(rt.store),
        &(&1["node_id"] == node_id and &1["supersedes"] != nil and &1["opened_seq"] == seq)
      )

    cond do
      existing != nil ->
        if rt.live do
          case persist_superposition(rt, existing) do
            :ok -> {:ok, rt, %{base | "resuperposed" => existing}}
            {:error, reason} -> {:error, reason, rt}
          end
        else
          {:ok, rt, %{base | "resuperposed" => existing}}
        end

      Enum.any?(Store.superpositions(rt.store), &(&1["node_id"] == node_id)) ->
        case Store.resuperpose(
               rt.store,
               view(rt, node_id),
               node_id,
               %{"seq" => seq},
               Keyword.get(opts, :extra_batches, [])
             ) do
          {:ok, store, sup} ->
            updated_rt = %{rt | store: store}

            if rt.live do
              case persist_superposition(updated_rt, sup) do
                :ok -> {:ok, updated_rt, %{base | "resuperposed" => sup}}
                # Retain the new generation (some rows may already
                # be durable), exactly as open_phase does;
                # retry_resuperpose re-persists this generation.
                {:error, reason} -> {:error, reason, updated_rt}
              end
            else
              {:ok, updated_rt, %{base | "resuperposed" => sup}}
            end

          {:refusal, why} ->
            {:ok, rt, %{base | "resuperpose_refusal" => why}}
        end

      true ->
        {:ok, rt, base}
    end
  end

  defp spacetime_for(rt, node_id, seq, kind) do
    if is_function(rt.spacetime, 3), do: rt.spacetime.(node_id, seq, kind), else: nil
  end

  # Live persistence of a superposition + all its snapshots through
  # the W4 Tables layer (the facade's live path persists emergences;
  # openings and re-superpositions have no facade live function, so
  # the same Tables calls are made here, in the same order).
  defp persist_superposition(rt, sup) do
    sup_id = sup["superposition_id"]

    with :ok <- Tables.ensure_tables() do
      case Tables.insert_superposition(sup) do
        outcome when outcome in [:inserted, :already_recorded] ->
          Enum.reduce_while(Store.snapshots_for(rt.store, sup_id), :ok, fn snapshot, :ok ->
            case Tables.insert_snapshot(snapshot) do
              outcome when outcome in [:ok, :already_recorded, :inserted] -> {:cont, :ok}
              {:error, _} = error -> {:halt, error}
              other -> {:halt, {:error, other}}
            end
          end)

        {:error, _} = error ->
          error

        other ->
          {:error, other}
      end
    else
      {:error, _} = error -> error
    end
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
  and the sustainment window data. A plain string-keyed map,
  serialisable as-is (`readout_json/2`).
  """
  def readout(rt, node_id) do
    case superposition_for(rt, node_id) do
      nil -> {:error, "no_superposition"}
      sup -> report(rt, sup)
    end
  end

  @doc "The level report for one superposition by id (any generation)."
  def readout_for_superposition(rt, sup_id) do
    case Store.fetch_superposition(rt.store, sup_id) do
      {:ok, sup} -> report(rt, sup)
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
      |> Enum.map(fn sup ->
        case report(rt, sup) do
          {:ok, report} -> report
          {:error, _} -> %{"node_id" => sup["node_id"], "superposition_id" => sup["superposition_id"], "error" => "invalid_weights"}
        end
      end)
      |> Enum.sort_by(& &1["node_id"])

    %{"graph_id" => graph_id, "nodes" => nodes}
  end

  defp report(rt, sup) do
    try do
      report_checked(rt, sup)
    rescue
      e -> {:error, {:invalid_weights, Exception.message(e)}}
    end
  end

  defp report_checked(rt, sup) do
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
      |> Enum.take(-5)
      |> Enum.map(fn snap ->
        case snap["cut"] do
          cut when is_list(cut) ->
            Enum.find_value(cut, fn
              [n, s] -> if n == node_id, do: s
              {n, s} -> if n == node_id, do: s
              _other -> nil
            end)

          _ ->
            nil
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(&is_integer/1)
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

    {:ok,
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
        "required_snapshots" => 5,
        "distinct_transition_seqs" => distinct_transition_seqs,
        "required_transitions" => 3,
        "sustain_mult" => readout["sustain_mult"],
        "sustain_conv" => readout["sustain_conv"]
      },
      "snapshots" => per_snapshot,
      "emergences" => emergences
     }}
  end

  # ------------------------------------------------------------------
  # The injected record view (SPEC §9 / Spacetime §5.1 pattern):
  # facts the store needs, supplied from this runtime's own record —
  # the transitions it drove, the receipts it recorded, and the
  # §5.3(b) facts — never a live external read inside an operation.

  defp view(rt, node_id, exclude_transition \\ nil) do
    %{
      transitions: rt.transitions,
      resolves: fn id -> receipt_resolves?(rt, id) end,
      landed_nodes: landed_nodes(rt, exclude_transition),
      current: pending_evidence(rt, node_id) == [],
      settled: settled?(rt, node_id)
    }
  end

  defp receipt_resolves?(rt, id) do
    # F71: externally supplied ids are never trusted; only receipts
    # recorded in this runtime's store resolve provenance.
    Store.fetch_receipt(rt.store, id) != :error
  end

  defp landed_nodes(rt, exclude_transition) do
    rt.transitions
    |> Enum.reject(fn {key, _transition} -> key == exclude_transition end)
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
