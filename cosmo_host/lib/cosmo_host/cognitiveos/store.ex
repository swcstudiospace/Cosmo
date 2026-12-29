defmodule CosmoHost.Cognitiveos.Store do
  @moduledoc """
  The artefact store: an in-memory model of the four insert-only
  CognitiveOS tables (SPEC §8.1) plus the `continuum_receipts` rows
  the emergence operations write (§5.1) — the twin of the Rattle
  kernel's `ArtefactStore`, with the same rules as the Spacetime
  twin's store:

    * superpositions, snapshots, emergences and reports are
      insert-only; duplicate deterministic ids are refused or
      no-ops, never overwritten (I11);
    * there is no update and no delete anywhere in this module —
      superposition status is a derived view over the rows (§2.2);
    * facts a real host reads from the ledger are supplied through
      an injected **record view** (SPEC §9, mirroring Spacetime
      §5.1), so no operation performs a live external read (I12)
      and the pure cores are testable in the plane-disabled test
      env. The view is a map with optional keys:

        * `:transitions` — `%{{node_id, seq} => %{"event" => _,
          "question" => _, "evidence_ref" => _}}`, the recorded
          kernel transitions emergence/re-superposition key to;
        * `:resolves` — `fn provenance_id -> boolean`, whether a
          provenance ref resolves at the accrual cut (I3);
        * `:landed_nodes` — `MapSet` of landed node ids;
        * `:coupled_sources` — `MapSet` of source refs coupled to
          the receiving node (Spacetime §7.1 relation, §4.4);
        * `:current` / `:settled` — the §5.3(b) driver-layer facts
          at a LAND cut (settled is vacuous in a CognitiveOS-only
          host; both default to `true`).

  The durable form of the same four tables is
  `CosmoHost.Cognitiveos.Tables` (Databend DDL in the host's style).
  """

  alias CosmoHost.Cognitiveos.Kernel

  defstruct superpositions: %{}, snapshots: %{}, emergences: %{}, receipts: %{}, reports: []

  def new, do: %__MODULE__{}

  # ------------------------------------------------------------------
  # Receipts (the §5.1 model of continuum_receipts rows)

  def seed_receipt(store, receipt_id, tool, outcome, detail) do
    if Map.has_key?(store.receipts, receipt_id) do
      store
    else
      put_in(store.receipts[receipt_id], %{
        "receipt_id" => receipt_id,
        "tool" => tool,
        "outcome" => outcome,
        "detail" => detail
      })
    end
  end

  def fetch_receipt(store, receipt_id), do: Map.fetch(store.receipts, receipt_id)

  # ------------------------------------------------------------------
  # OpenSuperposition (§4.2, §9)

  @doc "The deterministic superposition id: `node_id ++ \"#s\" ++ generation` (§2)."
  def superposition_id(node_id, generation),
    do: node_id <> "#s" <> Integer.to_string(generation)

  @doc "The deterministic emergence id: `node_id ++ \"@\" ++ seq ++ \":emerge:\" ++ kind` (§2.1)."
  def emergence_id(node_id, transition_seq, kind),
    do: node_id <> "@" <> Integer.to_string(transition_seq) <> ":emerge:" <> kind

  @doc """
  `OpenSuperposition(store, view, node_id, graph_id, cut, opened_seq,
  branch_specs)` (§9). `branch_specs` is a list of
  `%{"slug" => _, "candidate_state" => _, "label" => _,
  "seed_weight" => _}`. Writes the superposition row + snapshot 0
  (normalised seeds). Refusals, in check order: `node_landed`,
  `superposition_already_open`, `branch_count`,
  `unknown_candidate_state`, `zero_seed_weight`, `duplicate_branch`.
  """
  def open_superposition(store, view, node_id, graph_id, cut, opened_seq, branch_specs) do
    generation = next_generation(store, node_id)
    sup_id = superposition_id(node_id, generation)

    branches =
      branch_specs
      |> Enum.map(fn spec ->
        %{
          "branch_id" => sup_id <> "/" <> spec["slug"],
          "candidate_state" => spec["candidate_state"],
          "label" => spec["label"],
          "seed_weight" => spec["seed_weight"]
        }
      end)
      |> Enum.sort_by(& &1["branch_id"])

    cond do
      landed?(view, node_id) ->
        {:refusal, "node_landed"}

      open_superposition_for(store, node_id) != nil ->
        {:refusal, "superposition_already_open"}

      length(branches) < 2 or length(branches) > 9 ->
        {:refusal, "branch_count"}

      Enum.any?(branches, &(&1["candidate_state"] not in Kernel.kernel_states())) ->
        {:refusal, "unknown_candidate_state"}

      Enum.any?(branches, &(&1["seed_weight"] < 1)) ->
        {:refusal, "zero_seed_weight"}

      duplicate_branch?(branches) ->
        {:refusal, "duplicate_branch"}

      true ->
        sup = %{
          "superposition_id" => sup_id,
          "graph_id" => graph_id,
          "node_id" => node_id,
          "generation" => generation,
          "supersedes" => nil,
          "opened_at_cut" => cut,
          "opened_seq" => opened_seq,
          "branches" => branches
        }

        weights = Kernel.normalise_seeds(branches)

        store =
          store
          |> put_in([Access.key(:superpositions), sup_id], sup)
          |> write_snapshot(sup_id, 0, cut, [], weights)

        {:ok, store, sup}
    end
  end

  defp duplicate_branch?(branches) do
    pairs = Enum.map(branches, &{&1["candidate_state"], &1["label"]})
    ids = Enum.map(branches, & &1["branch_id"])
    length(Enum.uniq(pairs)) != length(pairs) or length(Enum.uniq(ids)) != length(ids)
  end

  defp next_generation(store, node_id) do
    store.superpositions
    |> Map.values()
    |> Enum.filter(&(&1["node_id"] == node_id))
    |> Enum.map(& &1["generation"])
    |> case do
      [] -> 1
      gens -> Enum.max(gens) + 1
    end
  end

  @doc "The node's currently open superposition (not land-emerged, not superseded), or nil."
  def open_superposition_for(store, node_id) do
    store.superpositions
    |> Map.values()
    |> Enum.filter(&(&1["node_id"] == node_id))
    |> Enum.sort_by(& &1["generation"])
    |> List.last()
    |> case do
      nil -> nil
      sup -> if status(store, sup) in ["open", "gate_emerged"], do: sup, else: nil
    end
  end

  def fetch_superposition(store, sup_id), do: Map.fetch(store.superpositions, sup_id)
  def superpositions(store), do: Map.values(store.superpositions)

  # ------------------------------------------------------------------
  # Snapshots (§8.1)

  defp write_snapshot(store, sup_id, snapshot_seq, cut, batch, weights) do
    row = %{
      "superposition_id" => sup_id,
      "snapshot_seq" => snapshot_seq,
      "cut" => cut,
      "batch" => batch,
      "weights" => Kernel.weight_vector(weights)
    }

    put_in(store.snapshots[{sup_id, snapshot_seq}], row)
  end

  def fetch_snapshot(store, sup_id, snapshot_seq),
    do: Map.fetch(store.snapshots, {sup_id, snapshot_seq})

  def snapshots_for(store, sup_id) do
    store.snapshots
    |> Map.values()
    |> Enum.filter(&(&1["superposition_id"] == sup_id))
    |> Enum.sort_by(& &1["snapshot_seq"])
  end

  def latest_snapshot(store, sup_id) do
    store |> snapshots_for(sup_id) |> List.last()
  end

  def current_weights(store, sup_id) do
    case latest_snapshot(store, sup_id) do
      nil -> nil
      row -> Kernel.weights_from_vector(row["weights"])
    end
  end

  # ------------------------------------------------------------------
  # AccrueEvidence (§4.1, §9)

  @doc """
  `AccrueEvidence(store, view, superposition_id, cut, batch)` (§9):
  applies the batch atomically through §4.1 and writes exactly one
  snapshot row (I4). Refusals: `node_landed`,
  `superposition_not_found`, `superposition_closed`,
  `superposition_superseded`, `empty_batch`, `unknown_branch`,
  `degenerate_factor`, `unresolvable_provenance`.
  """
  def accrue_evidence(store, view, sup_id, cut, batch) do
    with {:ok, sup} <- fetch_superposition(store, sup_id),
         :ok <- accrue_guards(store, view, sup, batch) do
      weights = Kernel.apply_batch(current_weights(store, sup_id), batch)
      snapshot_seq = latest_snapshot(store, sup_id)["snapshot_seq"] + 1
      store = write_snapshot(store, sup_id, snapshot_seq, cut, batch, weights)
      {:ok, store, fetch_snapshot(store, sup_id, snapshot_seq) |> elem(1)}
    else
      :error -> {:refusal, "superposition_not_found"}
      {:refusal, _} = refusal -> refusal
    end
  end

  defp accrue_guards(store, view, sup, batch) do
    branch_ids = MapSet.new(Enum.map(sup["branches"], & &1["branch_id"]))
    resolves = Map.get(view, :resolves, fn _ -> true end)

    cond do
      landed?(view, sup["node_id"]) ->
        {:refusal, "node_landed"}

      status(store, sup) == "land_emerged" ->
        {:refusal, "superposition_closed"}

      status(store, sup) == "resuperposed" ->
        {:refusal, "superposition_superseded"}

      batch == [] ->
        {:refusal, "empty_batch"}

      Enum.any?(batch, &(not MapSet.member?(branch_ids, &1["target_branch_id"]))) ->
        {:refusal, "unknown_branch"}

      Enum.any?(batch, &degenerate?(&1["factor"])) ->
        {:refusal, "degenerate_factor"}

      Enum.any?(batch, &(not resolves.(&1["provenance"]["id"]))) ->
        {:refusal, "unresolvable_provenance"}

      true ->
        :ok
    end
  end

  defp degenerate?(%{"num" => num, "den" => den}),
    do: num < 1 or den < 1 or num == den

  defp degenerate?(_other), do: true

  # ------------------------------------------------------------------
  # PropagateCouplingEvidence (§4.4, §9)

  @doc """
  `PropagateCouplingEvidence(store, view, superposition_id, source,
  target_branch_id, factor)` (§9): `source` is
  `%{"kind" => "coupling" | "emergence", "ref" => ref,
  "provenance" => provenance}`. Returns the constructed
  `EvidenceItem` — it changes **no weight**; the item takes effect
  only inside a subsequent `AccrueEvidence` batch. Refusals:
  `superposition_not_found`, `not_coupled`, `superposition_closed`,
  `degenerate_factor`, `unknown_branch`.
  """
  def propagate_coupling_evidence(store, view, sup_id, source, target_branch_id, factor) do
    coupled = Map.get(view, :coupled_sources, MapSet.new())

    with {:ok, sup} <- fetch_superposition(store, sup_id) do
      cond do
        not MapSet.member?(coupled, source["ref"]) ->
          {:refusal, "not_coupled"}

        status(store, sup) in ["land_emerged", "resuperposed"] ->
          {:refusal, "superposition_closed"}

        degenerate?(factor) ->
          {:refusal, "degenerate_factor"}

        target_branch_id not in Enum.map(sup["branches"], & &1["branch_id"]) ->
          {:refusal, "unknown_branch"}

        true ->
          item = %{
            "evidence_id" => "ev/" <> source["ref"],
            "target_branch_id" => target_branch_id,
            "factor" => factor,
            "provenance" => source["provenance"],
            "kind" => source["kind"],
            "note" => nil
          }

          {:ok, item}
      end
    else
      :error -> {:refusal, "superposition_not_found"}
    end
  end

  # ------------------------------------------------------------------
  # Emergence (§5)

  @doc """
  `EmergeAtGate(store, view, superposition_id, gate_transition,
  designated_branch_id, spacetime, receipt_id)` (§9), where
  `gate_transition` is `%{"seq" => seq}` and the question is taken
  verbatim from the view's recorded GATE transition (C3);
  `spacetime` is `%{"collapse_id" => _, "assembly_id" => _}` or nil
  (the §2.3 citation seam — nullable in a CognitiveOS-only host).
  The emerged branch is the argmax unless designated (§5.2).
  """
  def emerge_at_gate(store, view, sup_id, %{"seq" => seq}, designated, spacetime, receipt_id) do
    with {:ok, sup} <- fetch_superposition(store, sup_id),
         {:ok, transition} <- fetch_transition(view, sup["node_id"], seq, "GATE") do
      emerge(
        store,
        sup,
        "gate",
        seq,
        transition["question"],
        nil,
        designated,
        spacetime,
        receipt_id
      )
    else
      :error -> {:refusal, "superposition_not_found"}
      :no_transition -> {:refusal, "no_such_transition"}
    end
  end

  @doc """
  `EmergeAtLand(store, view, superposition_id, land_transition,
  designated_branch_id, spacetime, receipt_id)` (§9). Beyond the
  gate guards: the evidence ref must be in canonical
  `ledger://receipts/<id>` form (`bad_evidence_ref`, form check
  only — resolution is the kernel guard's, §5.3(a)), and the
  superposition must be **current** (`stale_superposition`) and
  **settled** (`unsettled_superposition`) at the LAND cut per the
  driver-layer rule §5.3(b), read from the view. A superposition the
  store does not hold is `superposition_not_recorded`.
  """
  def emerge_at_land(store, view, sup_id, %{"seq" => seq}, designated, spacetime, receipt_id) do
    with {:ok, sup} <- fetch_superposition(store, sup_id),
         {:ok, transition} <- fetch_transition(view, sup["node_id"], seq, "LAND") do
      evidence_ref = transition["evidence_ref"]

      cond do
        not receipt_ref?(evidence_ref) ->
          {:refusal, "bad_evidence_ref"}

        not Map.get(view, :current, true) ->
          {:refusal, "stale_superposition"}

        not Map.get(view, :settled, true) ->
          {:refusal, "unsettled_superposition"}

        true ->
          emerge(store, sup, "land", seq, nil, evidence_ref, designated, spacetime, receipt_id)
      end
    else
      :error -> {:refusal, "superposition_not_recorded"}
      :no_transition -> {:refusal, "no_such_transition"}
    end
  end

  @doc "Whether a string is a canonical LAND-resolving receipt ref."
  def receipt_ref?("ledger://receipts/" <> id) when id != "", do: true
  def receipt_ref?(_other), do: false

  defp fetch_transition(view, node_id, seq, event) do
    transitions = Map.get(view, :transitions, %{})

    case Map.get(transitions, {node_id, seq}) do
      %{"event" => ^event} = transition -> {:ok, transition}
      _ -> :no_transition
    end
  end

  defp emerge(store, sup, kind, seq, question, evidence_ref, designated, spacetime, receipt_id) do
    weights = current_weights(store, sup["superposition_id"])
    weights_by_id = Map.new(weights)
    argmax_id = weights |> Kernel.argmax() |> elem(0)
    emerged_id = designated || argmax_id
    emerged_branch = Enum.find(sup["branches"], &(&1["branch_id"] == emerged_id))
    expected_state = if kind == "gate", do: "gated", else: "landed"
    emergence_id = emergence_id(sup["node_id"], seq, kind)

    cond do
      status(store, sup) == "land_emerged" ->
        {:refusal, "superposition_closed"}

      status(store, sup) == "resuperposed" ->
        {:refusal, "superposition_superseded"}

      emerged_branch == nil ->
        {:refusal, "unknown_branch"}

      emerged_branch["candidate_state"] != expected_state ->
        {:refusal, "candidate_state_mismatch"}

      Map.has_key?(store.emergences, emergence_id) ->
        {:refusal, "duplicate_emergence"}

      true ->
        trace =
          Enum.map(sup["branches"], fn branch ->
            bid = branch["branch_id"]

            cond do
              bid == emerged_id and designated != nil ->
                entry(
                  bid,
                  "designated",
                  weights_by_id[bid],
                  "designated by driver; argmax was branch " <> argmax_id
                )

              bid == emerged_id ->
                entry(bid, "emerged", weights_by_id[bid], "argmax")

              designated != nil ->
                entry(
                  bid,
                  "not_emerged",
                  weights_by_id[bid],
                  "designated branch was " <> emerged_id
                )

              true ->
                entry(bid, "not_emerged", weights_by_id[bid], "argmax was branch " <> emerged_id)
            end
          end)

        record = %{
          "emergence_id" => emergence_id,
          "superposition_id" => sup["superposition_id"],
          "node_id" => sup["node_id"],
          "graph_id" => sup["graph_id"],
          "kind" => kind,
          "transition_seq" => seq,
          "emerged_branch_id" => emerged_id,
          "emerged_state" => emerged_branch["candidate_state"],
          "question" => question,
          "evidence_ref" => evidence_ref,
          "weights_at_emergence" => Kernel.weight_vector(weights),
          "decision_trace" => trace,
          "spacetime_collapse_id" => spacetime && spacetime["collapse_id"],
          "spacetime_assembly_id" => spacetime && spacetime["assembly_id"],
          "emergence_receipt_id" => receipt_id
        }

        store =
          store
          |> seed_receipt(receipt_id, "cognitiveos.emergence", kind, receipt_detail(record))
          |> put_in([Access.key(:emergences), emergence_id], record)

        {:ok, store, record}
    end
  end

  @doc "The `cognitiveos.emergence` receipt detail for an emergence record (§5.1, the twin's bytes)."
  def receipt_detail(record) do
    "superposition_id=#{record["superposition_id"]};" <>
      "emerged_branch_id=#{record["emerged_branch_id"]};" <>
      "transition_seq=#{record["transition_seq"]};emergence_id=#{record["emergence_id"]}" <>
      if(record["kind"] == "land", do: ";evidence_ref=#{record["evidence_ref"]}", else: "")
  end

  defp entry(branch_id, kind, weight, reason) do
    %{
      "branch_id" => branch_id,
      "entry_kind" => kind,
      "weight_at_emergence" => weight,
      "reason" => reason
    }
  end

  def emergences(store), do: Map.values(store.emergences)
  def fetch_emergence(store, emergence_id), do: Map.fetch(store.emergences, emergence_id)

  def emergence_for(store, sup_id, kind) do
    store.emergences
    |> Map.values()
    |> Enum.filter(&(&1["superposition_id"] == sup_id and &1["kind"] == kind))
    |> Enum.sort_by(& &1["transition_seq"])
    |> List.last()
  end

  # ------------------------------------------------------------------
  # ReSuperpose (§5.4, §9)

  @doc """
  `ReSuperpose(store, view, node_id, repropose_transition,
  extra_batches)` (§9): creates the next generation with exactly the
  prior branch set, snapshot 0 restoring the prior generation's most
  recent snapshot weights exactly, then applies any recorded
  post-snapshot evidence batches in order, each producing its own
  snapshot. Snapshot 0 is stamped with the REPROPOSE cut, and one
  `restored_trace` report row records a `restored` entry per branch.
  Refusals: `no_such_transition`, `no_prior_superposition`,
  `node_landed`.
  """
  def resuperpose(store, view, node_id, %{"seq" => seq}, extra_batches \\ []) do
    prior =
      store.superpositions
      |> Map.values()
      |> Enum.filter(&(&1["node_id"] == node_id))
      |> Enum.sort_by(& &1["generation"])
      |> List.last()

    cond do
      fetch_transition(view, node_id, seq, "REPROPOSE") == :no_transition ->
        {:refusal, "no_such_transition"}

      prior == nil ->
        {:refusal, "no_prior_superposition"}

      status(store, prior) == "land_emerged" or landed?(view, node_id) ->
        {:refusal, "node_landed"}

      true ->
        refused =
          Enum.reduce_while(extra_batches, nil, fn {_cut, batch}, _acc ->
            case accrue_guards(store, view, prior, batch) do
              :ok -> {:cont, nil}
              {:refusal, _why} = refusal -> {:halt, refusal}
            end
          end)

        if refused do
          refused
        else
          generation = prior["generation"] + 1
          sup_id = superposition_id(node_id, generation)
          restored = current_weights(store, prior["superposition_id"])
          cut = repropose_cut(view, node_id, seq, prior)
          reason = "restored from " <> prior["superposition_id"]

          trace =
            Enum.map(restored, fn {branch_id, weight} ->
              entry(branch_id, "restored", weight, reason)
            end)

          sup = %{
            "superposition_id" => sup_id,
            "graph_id" => prior["graph_id"],
            "node_id" => node_id,
            "generation" => generation,
            "supersedes" => prior["superposition_id"],
            "opened_at_cut" => cut,
            "opened_seq" => seq,
            "branches" => prior["branches"]
          }

          store =
            store
            |> put_in([Access.key(:superpositions), sup_id], sup)
            |> write_snapshot(sup_id, 0, cut, [], restored)
            |> record_report(sup_id, 0, "restored_trace", trace)

          {store, _seq} =
            Enum.reduce(extra_batches, {store, 0}, fn {cut, batch}, {st, s} ->
              weights = Kernel.apply_batch(current_weights(st, sup_id), batch)
              {write_snapshot(st, sup_id, s + 1, cut, batch, weights), s + 1}
            end)

          {:ok, store, sup}
        end
    end
  end

  # ------------------------------------------------------------------
  # Read operations by id (§9) — pure views, nothing is written.

  @doc "`CoherenceReport(sup_id, snapshot_seq)` (§9): the §6.1 measures over one recorded snapshot."
  def coherence_report(store, sup_id, snapshot_seq) do
    with {:ok, _sup} <- fetch_superposition(store, sup_id),
         {:ok, row} <- fetch_snapshot(store, sup_id, snapshot_seq) do
      {:ok, Kernel.coherence_report(Kernel.weights_from_vector(row["weights"]))}
    else
      :error ->
        if Map.has_key?(store.superpositions, sup_id),
          do: {:refusal, "snapshot_not_found"},
          else: {:refusal, "superposition_not_found"}
    end
  end

  @doc "`LevelReadout(sup_id)` (§9): the §6.2 readout over the recorded snapshot history."
  def level_readout(store, sup_id) do
    case fetch_superposition(store, sup_id) do
      {:ok, sup} ->
        history =
          Enum.map(snapshots_for(store, sup_id), fn row ->
            %{row | "weights" => Kernel.weights_from_vector(row["weights"])}
          end)

        {:ok, Kernel.level_readout(history, sup["node_id"])}

      :error ->
        {:refusal, "superposition_not_found"}
    end
  end

  # ------------------------------------------------------------------
  # Derived status (§2.2) — never stored, never hashed.

  @doc """
  A superposition's derived status (§2.2), strongest reading first:
  `land_emerged` > `resuperposed` > `gate_emerged` > `open`.
  """
  def status(store, sup) do
    sup_id = sup["superposition_id"]
    citing = Enum.filter(emergences(store), &(&1["superposition_id"] == sup_id))

    superseded? =
      Enum.any?(superpositions(store), &(&1["supersedes"] == sup_id))

    cond do
      Enum.any?(citing, &(&1["kind"] == "land")) -> "land_emerged"
      superseded? -> "resuperposed"
      Enum.any?(citing, &(&1["kind"] == "gate")) -> "gate_emerged"
      true -> "open"
    end
  end

  # ------------------------------------------------------------------
  # Reports (§8.1, optional insert-only cache)

  @doc "Record a report row (insert-only cache; always recomputable, never a source of truth)."
  def record_report(store, sup_id, snapshot_seq, report_kind, report) do
    row = %{
      "superposition_id" => sup_id,
      "snapshot_seq" => snapshot_seq,
      "report_kind" => report_kind,
      "report" => report
    }

    %{store | reports: store.reports ++ [row]}
  end

  def reports(store), do: store.reports

  # The REPROPOSE transition's cut from the view, when recorded there;
  # otherwise the prior generation's opening cut (the record view a
  # host supplies carries the cut; the pure seam tolerates its absence).
  defp repropose_cut(view, node_id, seq, prior) do
    case fetch_transition(view, node_id, seq, "REPROPOSE") do
      {:ok, %{"cut" => cut}} -> cut
      _ -> prior["opened_at_cut"]
    end
  end

  defp landed?(view, node_id) do
    view |> Map.get(:landed_nodes, MapSet.new()) |> MapSet.member?(node_id)
  end
end
