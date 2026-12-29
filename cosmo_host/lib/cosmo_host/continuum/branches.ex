defmodule CosmoHost.Continuum.Branches do
  @moduledoc """
  Cross-graph branch relations and confluence checking (Cosmo
  Logic Upgrade W3 model, Part 2; 50-upgrades W3, L-05) — the host
  leg the correspondence harness recorded as PARTIAL: within-graph
  consistency is the Reconciler's live invariant, and the
  cross-graph predicates had no host implementation. This module is
  that implementation, the host counterpart of
  `kernel/core/continuums`, judged on the shared cases in
  `kernel/conformance/cases/continuums.jsonl`.

  A **branch relation** names a fork between records: a child graph
  records the parent graph and the seq position it forked from (the
  Continuums model's novel relation; the journal is
  `continuum_graph_branches`, written through the Ledger). A branch
  is well-formed when the child is not its own parent and the fork
  position exists in the parent record — the parent's record length
  here is its transition-row count, the position space the journal
  and the checker share.

  **Confluence** of two branch records over one subject: positions
  comparable, and no two accepted transitions at the same position
  with different outcomes. Positions are `(node_id, seq)` pairs; a
  position is shared when both records hold a row for it. The
  outcome of a row is what the transition decided — `from`, `to`,
  `event`, `origin`, `evidence_ref` — digested with the estate's
  canonical serialisation (the Spacetime §4 form, via
  `CosmoHost.Cognitiveos.Canonical`); `at` is a record annotation,
  not an outcome, and neither is `note` — with one exception: a
  GATE row's note is its question, the crossing's payload, and is
  digested as such (see `outcome_digest/1`).
  Branches with no shared positions are trivially confluent, and
  the checker's report says so (shared_positions: 0) rather than
  dressing the trivial case up as a verification.

  Nothing here writes a transition, moves a node, or alters a
  record: recording a branch writes only its journal row, and
  checking confluence is a read.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Cognitiveos.Canonical

  # ------------------------------------------------------------------
  # The kernel's two predicates (kernel/core/continuums)

  @doc """
  Well-formed branch: child != parent, and the fork position exists
  in the parent record (1 <= fork_seq <= parent_last_seq; positions
  are 1-based in the record's seq order).
  """
  @spec branch_well_formed(term(), term(), term(), term()) :: boolean()
  def branch_well_formed(child, parent, fork_seq, parent_last_seq) do
    child != parent and is_integer(fork_seq) and is_integer(parent_last_seq) and
      fork_seq >= 1 and fork_seq <= parent_last_seq
  end

  @doc """
  Confluence over two branches' outcome digests at shared positions,
  aligned by the caller in position order: confluent iff every
  aligned pair is equal (and the alignments have the same length).
  """
  @spec confluent([String.t()], [String.t()]) :: boolean()
  def confluent(a, b) when is_list(a) and is_list(b) do
    length(a) == length(b) and
      Enum.zip_with(a, b, fn x, y -> x == y end) |> Enum.all?()
  end

  # ------------------------------------------------------------------
  # Outcome digests

  @doc """
  The outcome digest of one transition row: the raw 32-byte sha256
  of the canonical bytes of its outcome fields (see the moduledoc
  for which fields are an outcome) — the digest form the kernel's
  `confluent` decision compares.

  One refinement on the annotation exclusion: for a GATE row the
  note is not an annotation — it is the gate's question, the
  payload of the crossing (the Spacetime layer reads it as such,
  §6.2/I4) — so a GATE digest binds the question. Two records that
  gate the same node on different questions are not the same
  outcome at that position. Every other event's note stays
  excluded: a reworded HOLD reason must not read as divergence.
  """
  @spec outcome_digest(map()) :: binary()
  def outcome_digest(row) do
    note = if row["event"] == "GATE", do: row["note"], else: nil

    :crypto.hash(
      :sha256,
      Canonical.encode(%{
        "event" => row["event"],
        "evidence_ref" => row["evidence_ref"],
        "from" => row["from"],
        "note" => note,
        "origin" => row["origin"],
        "to" => row["to"]
      })
    )
  end

  # ------------------------------------------------------------------
  # Recording a branch

  @doc """
  Record the branch relation of `child_graph` forked from
  `parent_graph` at `fork_seq`, judged against the parent's live
  record. Returns `{:ok, row}` (the journal row, existing or new),
  `{:error, :invalid_input}` for unusable ids,
  `{:error, {:branch_not_well_formed, detail}}` when the kernel
  predicate refuses the relation (self-parent, or a fork position
  outside the parent's record), or the Ledger's own errors —
  including `{:error, {:branch_conflict, existing}}` when the child
  already records a different parent.
  """
  @spec record_branch(String.t(), String.t(), integer(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def record_branch(child_graph, parent_graph, fork_seq, opts \\ []) do
    seam = Keyword.get(opts, :ledger, default_seam())

    cond do
      not (Continuum.valid_graph_id?(child_graph) and Continuum.valid_graph_id?(parent_graph)) ->
        {:error, :invalid_input}

      not is_integer(fork_seq) ->
        {:error, :invalid_input}

      true ->
        with {:ok, parent_last_seq} <- seam.record_length.(parent_graph) do
          if branch_well_formed(child_graph, parent_graph, fork_seq, parent_last_seq) do
            seam.insert_branch.(
              child_graph,
              parent_graph,
              fork_seq,
              Keyword.get(opts, :recorded_by, ""),
              Keyword.get(opts, :note, "")
            )
          else
            {:error,
             {:branch_not_well_formed,
              %{
                "child" => child_graph,
                "parent" => parent_graph,
                "fork_seq" => fork_seq,
                "parent_last_seq" => parent_last_seq
              }}}
          end
        end
    end
  end

  # ------------------------------------------------------------------
  # Checking confluence

  @doc """
  Check two graphs' records for confluence: align their shared
  `(node_id, seq)` positions and compare outcome digests. Returns
  `{:ok, report}` — the report carries the verdict, the shared
  position count, and every conflicting position with both sides'
  outcomes — or the Ledger's `{:error, reason}`.
  """
  @spec check_confluence(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def check_confluence(graph_a, graph_b, opts \\ []) do
    if not (Continuum.valid_graph_id?(graph_a) and Continuum.valid_graph_id?(graph_b)) do
      {:error, :invalid_input}
    else
      do_check_confluence(graph_a, graph_b, Keyword.get(opts, :ledger, default_seam()))
    end
  end

  defp do_check_confluence(graph_a, graph_b, seam) do
    with {:ok, rows_a} <- seam.transitions.(graph_a),
         {:ok, rows_b} <- seam.transitions.(graph_b) do
      by_position_b = Map.new(rows_b, fn row -> {{row["node_id"], row["seq"]}, row} end)

      shared =
        rows_a
        |> Enum.filter(&Map.has_key?(by_position_b, {&1["node_id"], &1["seq"]}))
        |> Enum.sort_by(&{&1["node_id"], &1["seq"]})

      pairs =
        Enum.map(shared, fn row_a ->
          row_b = by_position_b[{row_a["node_id"], row_a["seq"]}]
          {row_a, row_b, outcome_digest(row_a), outcome_digest(row_b)}
        end)

      conflicts =
        pairs
        |> Enum.filter(fn {_a, _b, digest_a, digest_b} -> digest_a != digest_b end)
        |> Enum.map(fn {row_a, row_b, digest_a, digest_b} ->
          %{
            "node_id" => row_a["node_id"],
            "seq" => row_a["seq"],
            "a" => %{"outcome" => outcome(row_a), "digest" => digest_hex(digest_a)},
            "b" => %{"outcome" => outcome(row_b), "digest" => digest_hex(digest_b)}
          }
        end)

      {:ok,
       %{
         "confluent" =>
           confluent(
             Enum.map(pairs, fn {_a, _b, d, _} -> d end),
             Enum.map(pairs, fn {_a, _b, _, d} -> d end)
           ),
         "graph_a" => graph_a,
         "graph_b" => graph_b,
         "shared_positions" => length(pairs),
         "conflicts" => conflicts
       }}
    end
  end

  defp outcome(row) do
    base = %{
      "event" => row["event"],
      "evidence_ref" => row["evidence_ref"],
      "from" => row["from"],
      "origin" => row["origin"],
      "to" => row["to"]
    }

    # Mirror the digest rule in the report: a GATE row's question
    # is part of its outcome, so a question-only divergence shows
    # its cause instead of two identical outcomes with different
    # digests.
    if row["event"] == "GATE", do: Map.put(base, "question", row["note"]), else: base
  end

  # The report is plain data, safe to JSON-encode: digests ride as
  # their sha256:-prefixed hex citation form, never as raw bytes.
  defp digest_hex(digest) when is_binary(digest),
    do: "sha256:" <> Base.encode16(digest, case: :lower)

  defp default_seam do
    %{
      record_length: &Ledger.graph_record_length/1,
      transitions: &Ledger.graph_transitions/1,
      insert_branch: &Ledger.insert_branch/5
    }
  end
end
