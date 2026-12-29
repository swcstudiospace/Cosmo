defmodule CosmoHost.Spacetime.Store do
  @moduledoc """
  The artefact store: an in-memory model of the three insert-only
  Spacetime tables (SPEC §11) plus the `continuum_receipts` rows the
  collapse operations write (§6.2) — the twin of the Rattle kernel's
  `ArtefactStore`, with the same rules as the CognitiveOS twin's
  store:

    * assemblies, collapses and marks are insert-only; a duplicate
      deterministic id is a refusal or a no-op, never an overwrite
      (I8);
    * there is no update and no delete anywhere in this module —
      field status is a derived view over the rows (§2.2);
    * facts a real host reads from the record are supplied through
      an injected **record view** (§5.1), so no operation performs a
      live external read and the pure cores are testable in the
      plane-disabled test env. The view is a map with optional keys:

        * `:transitions` — `%{{node_id, seq} => %{"event" => _,
          "question" => _, "evidence_ref" => _}}`, the recorded
          kernel transitions collapses key to (I4);
        * `:land_facts` — `%{"current" => boolean, "settled" =>
          boolean}`, the §6.4 facts at a LAND cut, computed by the
          caller from the record (current per §3, settled per §8).

  The durable form of the same three tables is
  `CosmoHost.Spacetime.Tables` (Databend DDL in the host's style);
  the facade's live functions compose the two.
  """

  alias CosmoHost.Spacetime.Canonical

  defstruct assemblies: %{}, collapses: %{}, marks: [], receipts: %{}

  @type t :: %__MODULE__{
          assemblies: map(),
          collapses: map(),
          marks: [map()],
          receipts: map()
        }

  def new, do: %__MODULE__{}

  # ------------------------------------------------------------------
  # RecordAssembly (§6.1, §12)

  @doc """
  `RecordAssembly(store, field)` (§12): the idempotent insert.
  `:inserted` for a new field, `:already_recorded` when the
  `assembly_id` is already held — the same id is the same field
  (I3), so a second record attempt is a no-op returning the
  existing row. Never overwrites (I8).
  """
  @spec record_assembly(t(), map()) :: {:inserted | :already_recorded, t()}
  def record_assembly(store, field) do
    if Map.has_key?(store.assemblies, field["assembly_id"]) do
      {:already_recorded, store}
    else
      {:inserted, put_in(store.assemblies[field["assembly_id"]], field)}
    end
  end

  @doc "A recorded field by id: `{:ok, field} | :error`."
  @spec fetch_assembly(t(), String.t()) :: {:ok, map()} | :error
  def fetch_assembly(store, assembly_id), do: Map.fetch(store.assemblies, assembly_id)

  @doc """
  Load a recorded collapse row into the store (the live facade's
  hydration seam): the pure guards — duplicate detection above
  all — must see the collapses the record already holds, or they
  judge a fiction. Loading is not writing: no receipt is
  fabricated for the row (its receipt lives in the ledger, not in
  this map).
  """
  @spec load_collapse(t(), map()) :: t()
  def load_collapse(store, record),
    do: put_in(store.collapses[record["collapse_id"]], record)

  @doc "Every recorded field assembled for a node, in assembly_id order."
  @spec assemblies_for_node(t(), String.t()) :: [map()]
  def assemblies_for_node(store, node_id) do
    store.assemblies
    |> Map.values()
    |> Enum.filter(&(&1["node_id"] == node_id))
    |> Enum.sort_by(& &1["assembly_id"])
  end

  # ------------------------------------------------------------------
  # Collapses (§6.2–§6.4, §12)

  @doc "The deterministic collapse id: `node_id ++ \"@\" ++ seq ++ \":\" ++ kind` (§2.3)."
  @spec collapse_id(String.t(), integer(), String.t()) :: String.t()
  def collapse_id(node_id, transition_seq, kind),
    do: node_id <> "@" <> Integer.to_string(transition_seq) <> ":" <> kind

  @doc "A collapse row by id: `{:ok, record} | :error`."
  @spec fetch_collapse(t(), String.t()) :: {:ok, map()} | :error
  def fetch_collapse(store, collapse_id), do: Map.fetch(store.collapses, collapse_id)

  @doc """
  `CollapseAtGate(store, view, field, gate_transition, receipt_id)`
  (§12), where `gate_transition` is `%{"seq" => _, "question" => _}`.
  Refusals, in check order: `field_not_recorded`,
  `duplicate_collapse`, `no_such_transition` (the view holds no
  GATE transition at that seq — I4), `question_mismatch` (the
  supplied question is not the GATE payload's verbatim question —
  I4). On success the `spacetime.collapse` receipt and the collapse
  row are written together (§6.2). A receipt id already held for
  a different collapse is refused `receipt_id_collision`.
  """
  @spec collapse_at_gate(t(), map(), map(), map(), String.t()) ::
          {:ok, t(), map()} | {:refusal, String.t()}
  def collapse_at_gate(store, view, field, %{"seq" => seq, "question" => question}, receipt_id) do
    id = collapse_id(field["node_id"], seq, "gate")
    transition = view_transition(view, field["node_id"], seq)

    cond do
      not Map.has_key?(store.assemblies, field["assembly_id"]) ->
        {:refusal, "field_not_recorded"}

      Map.has_key?(store.collapses, id) ->
        {:refusal, "duplicate_collapse"}

      transition == nil or transition["event"] != "GATE" ->
        {:refusal, "no_such_transition"}

      transition["question"] != question ->
        {:refusal, "question_mismatch"}

      true ->
        record = %{
          "collapse_id" => id,
          "node_id" => field["node_id"],
          "graph_id" => field["graph_id"],
          "kind" => "gate",
          "assembly_id" => field["assembly_id"],
          "field_hash" => field["assembly_id"],
          "cut" => field["cut"],
          "transition_seq" => seq,
          "question" => question,
          "evidence_ref" => nil,
          "collapse_receipt_id" => receipt_id
        }

        case write_collapse(store, record) do
          {:ok, store} -> {:ok, store, record}
          :collision -> {:refusal, "receipt_id_collision"}
        end
    end
  end

  @doc """
  `CollapseAtLand(store, view, field, land_transition, receipt_id)`
  (§12), where `land_transition` is `%{"seq" => _, "evidence_ref"
  => _}` and the view's `:land_facts` carries the §6.4 current /
  settled facts at the LAND cut. Refusals, in check order:
  `field_not_recorded`, `duplicate_collapse`, `bad_evidence_ref`
  (not the canonical `ledger://receipts/<id>` form),
  `no_such_transition`, `evidence_mismatch` (not the LAND event's
  verbatim evidenceRef — I4), `stale_field`, `not_settled`. If the
  kernel LAND transition itself refused, no collapse is written —
  that is the caller's order of operations (§6.4), not a guard
  here: this operation is only ever called after a landed LAND.
  """
  @spec collapse_at_land(t(), map(), map(), map(), String.t()) ::
          {:ok, t(), map()} | {:refusal, String.t()}
  def collapse_at_land(store, view, field, %{"seq" => seq, "evidence_ref" => ref}, receipt_id) do
    id = collapse_id(field["node_id"], seq, "land")
    transition = view_transition(view, field["node_id"], seq)
    facts = Map.get(view, :land_facts, %{"current" => false, "settled" => false})

    cond do
      not Map.has_key?(store.assemblies, field["assembly_id"]) ->
        {:refusal, "field_not_recorded"}

      Map.has_key?(store.collapses, id) ->
        {:refusal, "duplicate_collapse"}

      not receipt_ref?(ref) ->
        {:refusal, "bad_evidence_ref"}

      transition == nil or transition["event"] != "LAND" ->
        {:refusal, "no_such_transition"}

      transition["evidence_ref"] != ref ->
        {:refusal, "evidence_mismatch"}

      facts["current"] != true ->
        {:refusal, "stale_field"}

      facts["settled"] != true ->
        {:refusal, "not_settled"}

      true ->
        record = %{
          "collapse_id" => id,
          "node_id" => field["node_id"],
          "graph_id" => field["graph_id"],
          "kind" => "land",
          "assembly_id" => field["assembly_id"],
          "field_hash" => field["assembly_id"],
          "cut" => field["cut"],
          "transition_seq" => seq,
          "question" => nil,
          "evidence_ref" => ref,
          "collapse_receipt_id" => receipt_id
        }

        case write_collapse(store, record) do
          {:ok, store} -> {:ok, store, record}
          :collision -> {:refusal, "receipt_id_collision"}
        end
    end
  end

  @doc "The canonical LAND-resolving form (§2): `ledger://receipts/<id>` and nothing else."
  @spec receipt_ref?(term()) :: boolean()
  def receipt_ref?(ref) when is_binary(ref) do
    case ref do
      "ledger://receipts/" <> id -> id != ""
      _ -> false
    end
  end

  def receipt_ref?(_), do: false

  @doc """
  The §6.2 receipt detail for a collapse record: the canonical
  citations — assembly_id, cut_hash, transition_seq, and (for land)
  the evidenceRef the collapse is bound to. The facade's live
  collapse writes the same detail through the ledger, so the pure
  store and the live record agree byte-for-byte.
  """
  @spec receipt_detail(map()) :: String.t()
  def receipt_detail(record) do
    Canonical.encode(%{
      "assembly_id" => record["assembly_id"],
      "cut_hash" => Canonical.cut_hash(record["cut"]),
      "evidence_ref" => record["evidence_ref"],
      "transition_seq" => record["transition_seq"]
    })
  end

  # The §6.2 pair, written together: the receipt (detail citing the
  # assembly, its cut hash, the transition seq, and for land the
  # evidenceRef it is bound to) and the collapse row citing the
  # receipt id. A receipt id already held for a DIFFERENT collapse
  # (different detail) is a collision, refused by the callers: the
  # second collapse must not silently cite a receipt that records
  # another collapse. The same id with the same detail is the same
  # write, and proceeds.
  defp write_collapse(store, record) do
    detail = receipt_detail(record)
    receipt_id = record["collapse_receipt_id"]

    case store.receipts[receipt_id] do
      %{"detail" => ^detail} ->
        {:ok, put_in(store.collapses[record["collapse_id"]], record)}

      %{} ->
        :collision

      nil ->
        {:ok,
         %{
           store
           | collapses: Map.put(store.collapses, record["collapse_id"], record),
             receipts:
               Map.put(store.receipts, receipt_id, %{
                 "receipt_id" => receipt_id,
                 "tool" => "spacetime.collapse",
                 "outcome" => record["kind"],
                 "detail" => detail
               })
         }}
    end
  end

  defp view_transition(view, node_id, seq) do
    view |> Map.get(:transitions, %{}) |> Map.get({node_id, seq})
  end

  # ------------------------------------------------------------------
  # Field status — the derived view (§2.2)

  @doc """
  A field's derived status (§2.2): `frozen` for a land-collapsed
  field whose node is landed, `land_collapsed` for a land-collapsed
  field read before that terminal reading, `gate_collapsed` when
  only a gate collapse cites it, `provisional` when no collapse
  does. Never stored, never an input to `assembly_id`.
  """
  @spec field_status(t(), map(), String.t() | nil) :: String.t()
  def field_status(store, field, node_state \\ nil) do
    kinds =
      store.collapses
      |> Map.values()
      |> Enum.filter(&(&1["assembly_id"] == field["assembly_id"]))
      |> Enum.map(& &1["kind"])

    cond do
      "land" in kinds and node_state == "landed" -> "frozen"
      "land" in kinds -> "land_collapsed"
      "gate" in kinds -> "gate_collapsed"
      true -> "provisional"
    end
  end

  # ------------------------------------------------------------------
  # Coupling (§7) — PropagateChange

  @doc """
  The nodes dependent on a provenance ref (§7.1): every node with a
  recorded field whose components cite the ref — as a component's
  provenance or as its value — where citation identity is full
  `ArtefactRef` equality (kind, id, hash).
  """
  @spec dependents(t(), map()) :: [String.t()]
  def dependents(store, ref) do
    store.assemblies
    |> Map.values()
    |> Enum.filter(fn field ->
      Enum.any?(field["components"], fn component ->
        component["provenance"] == ref or component["value_ref"] == ref
      end)
    end)
    |> Enum.map(& &1["node_id"])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  `PropagateChange(store, change, landed_nodes)` (§12): scan the
  recorded assemblies for `Dependents(p)` and write one insert-only
  mark per **non-landed** dependent (I6 — landed nodes are never
  marked; their fields are frozen, §7.3). `change` is
  `%{"provenance_ref" => ref, "change_kind" => kind,
  "detected_at_cut" => cut}` with kind one of `repropose`,
  `receipt_superseded`, `constraint_changed` (§2.3). Returns the
  marks written, in node order.
  """
  @spec propagate_change(t(), map(), MapSet.t() | [String.t()]) ::
          {:ok, t(), [map()]} | {:error, :invalid_input}
  def propagate_change(store, change, landed_nodes) do
    ref = change["provenance_ref"]
    kind = change["change_kind"]

    if is_map(ref) and kind in ["repropose", "receipt_superseded", "constraint_changed"] do
      landed = MapSet.new(landed_nodes)

      # Marks are idempotent on their natural key — (node,
      # changed ref, change kind, detected-at cut), the same key
      # the table layer dedups on: repeating the same change at
      # the same cut adds no new marks, while the same change
      # detected at a later cut is a new mark (the staleness
      # evidence advanced). The returned list is only the marks
      # this call actually wrote.
      existing =
        MapSet.new(store.marks, fn mark ->
          {mark["node_id"], mark["changed_provenance_ref"], mark["change_kind"],
           mark["detected_at_cut"]}
        end)

      marks =
        store
        |> dependents(ref)
        |> Enum.reject(&MapSet.member?(landed, &1))
        |> Enum.map(fn node_id ->
          %{
            "node_id" => node_id,
            "changed_provenance_ref" => ref,
            "change_kind" => kind,
            "detected_at_cut" => change["detected_at_cut"]
          }
        end)
        |> Enum.reject(fn mark ->
          MapSet.member?(
            existing,
            {mark["node_id"], mark["changed_provenance_ref"], mark["change_kind"],
             mark["detected_at_cut"]}
          )
        end)

      {:ok, %{store | marks: store.marks ++ marks}, marks}
    else
      {:error, :invalid_input}
    end
  end

  @doc "Every mark written, in write order (insert-only; marks are never cleared by edit, §11)."
  @spec marks(t()) :: [map()]
  def marks(store), do: store.marks

  @doc """
  Load a recorded mark into the store (the live facade's
  hydration seam, the marks counterpart of `load_collapse/2`):
  propagation's dedup must see the marks the record already
  holds.
  """
  @spec load_mark(t(), map()) :: t()
  def load_mark(store, mark), do: %{store | marks: store.marks ++ [mark]}

  # ------------------------------------------------------------------
  # The settled predicate (§8) and decay (§9.1)

  @doc """
  `IsSettled(field, reconciler_counts)` (§8, §12): the field
  records `reconciled`, and for every node in its cut the
  reconciler's three counts over that prefix agree —
  history == ledger == flow. `reconciler_counts` is
  `%{node_id => %{"history" => _, "ledger" => _, "flow" => _}}`;
  a node the report does not cover is not settled.
  """
  @spec settled?(map(), map()) :: boolean()
  def settled?(field, reconciler_counts) do
    field["reconciliation"] == "reconciled" and
      Enum.all?(field["cut"], fn [node, _seq] ->
        case reconciler_counts[node] do
          %{"history" => n, "ledger" => n, "flow" => n} -> true
          _ -> false
        end
      end)
  end

  @doc """
  `DecayReport(field, evaluated_at_cut, current_view)` (§9.1,
  §12): the read-only audit of a recorded field. The current view
  supplies `"current_seqs"` (node => present history length),
  `"superseded_components"` (component_ids superseded now),
  `"mandatory_ids"` (the field's mandatory component ids),
  `"unresolved_mandatory"` (mandatory ids no longer resolving),
  `"reconciliation_now"` (the re-evaluated status) and
  `"admissible_now"` (whether the field would pass §5.4 at the
  current cut). Verdict: `decayed` when a mandatory component is
  superseded or no longer resolves, or admissibility would now
  fail — the field asserts context the record no longer supports;
  `stale` when the world has simply moved (age, supersession,
  reconciliation change) with every mandatory fact intact;
  `current` when no §3 cause fires. No age threshold is used
  anywhere: the verdict is a predicate over the record.
  """
  @spec decay_report(map(), list(), map()) :: map()
  def decay_report(field, evaluated_at_cut, current_view) do
    current_seqs = Map.get(current_view, "current_seqs", %{})
    superseded = Map.get(current_view, "superseded_components", [])
    mandatory = Map.get(current_view, "mandatory_ids", [])
    unresolved_mandatory = Map.get(current_view, "unresolved_mandatory", [])
    reconciliation_now = Map.get(current_view, "reconciliation_now", field["reconciliation"])
    # Fail-closed: a view that does not state admissibility has
    # not shown the field is admissible now, so the verdict can
    # never be "current" on an omitted fact.
    admissible_now = Map.get(current_view, "admissible_now", false)

    age =
      Enum.reduce(field["cut"], 0, fn [node, seq], acc ->
        acc + max(Map.get(current_seqs, node, seq) - seq, 0)
      end)

    mandatory_superseded = Enum.filter(mandatory, &(&1 in superseded))

    decayed =
      mandatory_superseded != [] or unresolved_mandatory != [] or admissible_now != true

    unreconciled = reconciliation_now != field["reconciliation"]

    verdict =
      cond do
        decayed -> "decayed"
        age > 0 or superseded != [] or unreconciled -> "stale"
        true -> "current"
      end

    %{
      "assembly_id" => field["assembly_id"],
      "evaluated_at_cut" => evaluated_at_cut,
      "age_transitions" => age,
      "superseded_components" => superseded,
      "unreconciled_inputs" => unreconciled,
      "verdict" => verdict
    }
  end
end
