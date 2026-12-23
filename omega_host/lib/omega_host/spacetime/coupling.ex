defmodule OmegaHost.Spacetime.Coupling do
  @moduledoc """
  Coupled context (SPEC §7): a derived relation over provenance —
  "entanglement" is the vocabulary (W1 X3); the mechanics are a scan
  over recorded assembly artefacts.

  Two nodes are coupled at a cut iff their fields share at least one
  provenance identity, or one is a predecessor of the other.
  Provenance identity is full `ArtefactRef` equality — `(kind, id,
  hash)` (deviation D9: a changed hash is a different fact).

  `PropagateChange` (§7.3) marks every non-landed dependent for
  re-assembly. Marking is a Spacetime artefact operation only: it
  sends no event, moves no node, clears no gate. **Landed nodes are
  never marked** (I6) — a change touching a landed node's frozen
  field is an audit finding, not a re-opening.
  """

  alias OmegaHost.Spacetime.Store

  @doc "The provenance refs a field cites (one per component, §2.1)."
  def provenance_refs(field), do: Enum.map(field["components"], & &1["provenance"])

  @doc "Whether a field cites a provenance ref (full ArtefactRef equality, D9)."
  def cites?(field, ref), do: Enum.member?(provenance_refs(field), ref)

  @doc "`Shares(F₁, F₂)` (§7.1): the provenance refs both fields cite."
  def shares(field1, field2) do
    refs2 = provenance_refs(field2)
    Enum.filter(provenance_refs(field1), &Enum.member?(refs2, &1))
  end

  @doc """
  `Coupled(n₁, n₂)` (§7.1) over two fields, with the graph's
  predecessor relation supplied as a set of `{predecessor, node}`
  pairs: coupled iff they share a provenance ref, or either is a
  predecessor of the other.
  """
  def coupled?(field1, field2, predecessors \\ MapSet.new()) do
    shares(field1, field2) != [] or
      MapSet.member?(predecessors, {field1["node_id"], field2["node_id"]}) or
      MapSet.member?(predecessors, {field2["node_id"], field1["node_id"]})
  end

  @doc """
  `Dependents(p)` (§7.1): every node whose **recorded** field cites
  `p`. The scan over recorded artefacts is the definition; any index
  is a cache of this scan (§11).
  """
  def dependents(store, ref) do
    store
    |> Store.assemblies()
    |> Enum.filter(&cites?(&1, ref))
    |> Enum.map(& &1["node_id"])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  `PropagateChange(store, change, landed_nodes) -> {:ok, store,
  marks}` (SPEC §12): one insert-only mark per non-landed dependent
  of the changed provenance ref. Landed nodes are excluded before
  marking — never marked, never altered (I6, §7.3).
  """
  def propagate_change(store, change, landed_nodes) do
    landed = MapSet.new(landed_nodes)

    targets =
      store
      |> dependents(change["provenance_ref"])
      |> Enum.reject(&MapSet.member?(landed, &1))

    {store, marks} =
      Enum.reduce(targets, {store, []}, fn node_id, {store, marks} ->
        mark = %{
          "node_id" => node_id,
          "changed_provenance_ref" => change["provenance_ref"],
          "change_kind" => change["change_kind"],
          "detected_at_cut" => change["detected_at_cut"]
        }

        {_outcome, store} = Store.record_mark(store, mark)
        {store, marks ++ [mark]}
      end)

    {:ok, store, marks}
  end
end
