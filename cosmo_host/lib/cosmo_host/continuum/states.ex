defmodule CosmoHost.Continuum.States do
  @moduledoc """
  The States specialisation's host counterpart (Cosmo Logic Upgrade
  W2 model rows 8–13; 50-upgrades W3, L-04) — the host leg the
  correspondence harness recorded as SPECIFICATION-ONLY until now.

  A **State** is a content-identified, provenanced snapshot of one
  continuum node at a recorded position in its continuum record:

      %{
        "subject"    => node_id,
        "position"   => %{"graph" => graph_id, "seq" => seq},
        "phase"      => the node's phase at that position,
        "content"    => the persisted snapshot payload
                        ({status, value, historyValue, context, children}),
        "commitment" => lowercase hex SHA-256 over the content bytes,
        "provenance" => %{"receipt_refs" => [...], "transition_refs" => [...],
                          "taken_by" => _, "taken_at" => _}
      }

  A State is data, not a phase: this module adds no phase, no event
  and no table. Taking a State writes nothing; read-back writes
  nothing. A State whose position or receipts do not resolve is
  refused, exactly as a refused phase step changes nothing — and a
  snapshot whose stored bytes the host's own writer would not have
  produced is refused rather than committed under a rule the
  artefact cannot reproduce (see "Content bytes" below).

  ## The kernel pairing

  The three decisions are the `states` kernel crate's
  (`kernel/core/states`), judged identically here, and the shared
  cases in `kernel/conformance/cases/states.jsonl` bind both sides:
  `commitments_equal/2`, `resolve/4` (the kernel's pair resolution),
  `supersedes/2`. The kernel treats a commitment as opaque 32 bytes;
  the host owns the bytes: the commitment FUNCTION is SHA-256, whose
  standard-conformance is test-covered, not proved
  (`docs/verification.md`) — this module claims nothing stronger.

  ## Content bytes

  The commitment is over the persisted snapshot bytes **as stored**
  (W2 model §3). The host's only snapshot writer
  (`Ledger.upsert_snapshot/3`) stores `Jason.encode!/1` of the
  persisted snapshot, so the stored bytes are reproducible from the
  content by construction — `take/2` verifies exactly that and
  refuses a row it cannot reproduce
  (`{:error, {:refused, :snapshot_bytes_not_reproducible}}`).
  Read-back therefore recomputes over the artefact's own content,
  for current and historical positions alike.

  ## Ledger seam

  Ledger reads go through an injectable seam (`opts[:ledger]`, a map
  of `:snapshot_bytes`, `:transitions` and `:lookup_evidence`
  functions defaulting to `CosmoHost.Continuum.Ledger`), the
  `Driver`'s mirror-seam pattern, so the pure decisions are testable
  in the plane-disabled test env.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.Ledger

  # ------------------------------------------------------------------
  # The kernel's three decisions (kernel/core/states)

  @doc "Two States are equal iff their commitments are equal (W2 model §3)."
  @spec commitments_equal(binary(), binary()) :: boolean()
  def commitments_equal(a, b)
      when is_binary(a) and is_binary(b) and byte_size(a) == 32 and byte_size(b) == 32,
      do: a == b

  def commitments_equal(_a, _b), do: false

  @doc """
  The kernel's pair resolution (kernel/core/states `resolve`): two
  States at two positions resolve to accepted iff their commitments
  are equal. The positions ride in the signature because the kernel
  states the decision over the pair as recorded; the decision
  itself is the commitment equality — a pair whose commitments
  differ does not resolve, whatever the positions say.
  """
  @spec resolve(binary(), binary(), integer(), integer()) :: boolean()
  def resolve(commitment_a, commitment_b, _position_a, _position_b),
    do: commitments_equal(commitment_a, commitment_b)

  # The read-back acceptance (W2 model §4): a State is accepted at
  # read-back iff its position resolves in the transition record AND
  # every receipt ref it names resolves in the receipt chain (the
  # commitment leg is checked separately and reported in the same
  # report map).
  defp resolution_accepted(position_resolves, receipts_resolve),
    do: position_resolves == true and receipts_resolve == true

  @doc """
  Supersession: a later State supersedes an earlier one for the same
  subject iff its position is strictly later. Equal positions never
  supersede — same subject, same position, different commitment is a
  provenance defect (see `relation/2`).
  """
  @spec supersedes(integer(), integer()) :: boolean()
  def supersedes(later_seq, earlier_seq), do: later_seq > earlier_seq

  # ------------------------------------------------------------------
  # Commitments

  @doc "The commitment over content bytes: the raw 32-byte SHA-256."
  @spec commitment(binary()) :: binary()
  def commitment(bytes) when is_binary(bytes), do: :crypto.hash(:sha256, bytes)

  @doc "The commitment as records carry it: lowercase hex."
  @spec commitment_hex(binary()) :: String.t()
  def commitment_hex(bytes) when is_binary(bytes),
    do: bytes |> commitment() |> Base.encode16(case: :lower)

  @doc "The content bytes of a snapshot payload — the stored form (see the moduledoc)."
  @spec content_bytes(map()) :: binary()
  def content_bytes(content) when is_map(content), do: Jason.encode!(content)

  # ------------------------------------------------------------------
  # Taking a State

  @doc """
  Take a State of `node_id` at its current recorded position.

  The provenance is derived from the record, never asserted by
  the caller: `transition_refs` are the node's transitions up to
  the position, and `receipt_refs` are those transitions' evidence
  refs — the receipts the State rests on, each of which must
  resolve at read-back. Options: `:taken_by`, `:taken_at`,
  `:ledger` (the seam). Returns `{:ok, state}`, or a refusal —
  `{:error, {:refused, :no_snapshot}}` (no persisted snapshot),
  `{:error, {:refused, :no_transitions}}` (a snapshot with no
  transition record has no position to bind to),
  `{:error, {:refused, :snapshot_bytes_not_reproducible}}`, or
  `{:error, {:provenance_defect, detail}}` when the snapshot and the
  transition record disagree about the node's phase — surfaced,
  never silently resolved. A refusal writes nothing.
  """
  @spec take(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def take(node_id, opts \\ []) do
    seam = Keyword.get(opts, :ledger, default_seam())
    taken_by = Keyword.get(opts, :taken_by, "cosmo-host")
    taken_at = Keyword.get(opts, :taken_at, Continuum.iso_now())

    with {:ok, raw} <- snapshot_bytes(seam, node_id),
         {:ok, content} <- decode_content(raw),
         :ok <- reproducible(raw, content),
         {:ok, rows} <- seam.transitions.(node_id),
         {:ok, position} <- position_of(node_id, rows, content) do
      {:ok,
       %{
         "subject" => node_id,
         "position" => position,
         "phase" => content["value"],
         "content" => content,
         "commitment" => commitment_hex(raw),
         "provenance" => %{
           "receipt_refs" => receipt_refs(rows, position["seq"]),
           "transition_refs" => transition_refs(node_id, rows, position["seq"]),
           "taken_by" => taken_by,
           "taken_at" => taken_at
         }
       }}
    end
  end

  # ------------------------------------------------------------------
  # Read-back

  @doc """
  Read a State back against the record (W2 model §4): resolve the
  position, resolve the receipts, recompute the commitment over the
  content and compare. The position leg binds the whole position —
  the graph named in it must be the subject's own graph, and a row
  at exactly its seq must land on its phase. A fourth leg applies
  when the State sits at the node's latest position: the persisted
  snapshot is the State's own content then, so the commitment over
  the stored bytes must equal the State's commitment (a State
  presented with forged content and a self-consistent forged
  commitment fails here); for an older position the snapshot has
  moved on and the leg does not apply (reported as nil). Returns
  `{:ok, report}` when every applicable leg holds,
  `{:error, {:refused, report}}` otherwise — the report names each
  leg either way, so a refusal says which leg failed. A malformed
  State is refused as such, never raised on.
  """
  @spec read_back(map(), keyword()) :: {:ok, map()} | {:error, term()}
  def read_back(state, opts \\ []) do
    if well_formed_state?(state) do
      do_read_back(state, Keyword.get(opts, :ledger, default_seam()))
    else
      {:error, {:refused, :malformed_state}}
    end
  end

  defp well_formed_state?(state) when is_map(state) do
    match?(%{"graph" => _, "seq" => _}, state["position"]) and
      is_binary(state["subject"]) and is_binary(state["phase"]) and
      is_map(state["content"]) and is_binary(state["commitment"]) and
      match?(%{"receipt_refs" => refs} when is_list(refs), state["provenance"]) and
      Enum.all?(state["provenance"]["receipt_refs"], &is_binary/1)
  end

  defp well_formed_state?(_), do: false

  defp do_read_back(state, seam) do
    subject = state["subject"]
    position = state["position"]

    with {:ok, rows} <- seam.transitions.(subject) do
      position_resolves =
        position["graph"] == Continuum.graph_of(subject) and
          Enum.any?(rows, fn row ->
            row["seq"] == position["seq"] and row["to"] == state["phase"]
          end)

      receipts_resolve =
        Enum.all?(state["provenance"]["receipt_refs"], fn ref ->
          match?({:ok, _}, seam.lookup_evidence.(ref))
        end)

      commitment_matches =
        case safe_content_bytes(state["content"]) do
          {:ok, bytes} -> commitment_hex(bytes) == state["commitment"]
          :error -> false
        end

      snapshot_matches = snapshot_leg(seam, state, rows)

      report = %{
        "accepted" =>
          resolution_accepted(position_resolves, receipts_resolve) and commitment_matches and
            snapshot_matches != false,
        "position_resolves" => position_resolves,
        "receipts_resolve" => receipts_resolve,
        "commitment_matches" => commitment_matches,
        "snapshot_matches" => snapshot_matches
      }

      if report["accepted"], do: {:ok, report}, else: {:error, {:refused, report}}
    end
  end

  # Content that cannot be canonically encoded (a map holding a
  # tuple, a pid, ...) has no commitment: the leg reads false, the
  # read-back refuses — it never raises on presented data.
  defp safe_content_bytes(content) do
    {:ok, Jason.encode!(content)}
  rescue
    _ -> :error
  end

  # The snapshot leg: applicable only at the node's latest
  # position, where the persisted snapshot IS the State's content.
  defp snapshot_leg(_seam, _state, []), do: nil

  defp snapshot_leg(seam, state, rows) do
    if state["position"]["seq"] == List.last(rows)["seq"] do
      case seam.snapshot_bytes.(state["subject"]) do
        {:ok, raw} when is_binary(raw) -> commitment_hex(raw) == state["commitment"]
        _ -> false
      end
    else
      nil
    end
  end

  @doc """
  The relation between two States of one subject: `:equal`,
  `{:supersedes, :a | :b}` (that side is the later State),
  `{:error, {:provenance_defect, detail}}` for same position with
  different commitments, or `:unrelated` (different subjects).
  """
  @spec relation(map(), map()) ::
          :equal | {:supersedes, :a | :b} | {:error, term()} | :unrelated
  def relation(a, b) do
    cond do
      a["subject"] != b["subject"] ->
        :unrelated

      a["position"]["seq"] == b["position"]["seq"] ->
        if a["commitment"] == b["commitment"] do
          :equal
        else
          {:error,
           {:provenance_defect,
            %{
              "subject" => a["subject"],
              "seq" => a["position"]["seq"],
              "commitments" => [a["commitment"], b["commitment"]]
            }}}
        end

      supersedes(a["position"]["seq"], b["position"]["seq"]) ->
        {:supersedes, :a}

      true ->
        {:supersedes, :b}
    end
  end

  # ------------------------------------------------------------------

  defp default_seam do
    %{
      snapshot_bytes: &Ledger.fetch_snapshot_bytes/1,
      transitions: &Ledger.transitions/1,
      lookup_evidence: &Ledger.lookup_evidence/1
    }
  end

  defp snapshot_bytes(seam, node_id) do
    case seam.snapshot_bytes.(node_id) do
      # A NULL snapshot column reads as {:ok, nil} from the
      # ledger: there are no bytes to take a State from — the
      # no_snapshot refusal, never a decode raise on nil.
      {:ok, raw} when is_binary(raw) -> {:ok, raw}
      {:ok, _} -> {:error, {:refused, :no_snapshot}}
      :none -> {:error, {:refused, :no_snapshot}}
      {:error, _} = error -> error
    end
  end

  defp decode_content(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{"value" => value} = content} when is_binary(value) -> {:ok, content}
      _ -> {:error, {:refused, :undecodable_snapshot}}
    end
  end

  defp reproducible(raw, content) do
    if content_bytes(content) == raw,
      do: :ok,
      else: {:error, {:refused, :snapshot_bytes_not_reproducible}}
  end

  # The position is the node's latest transition: its seq, with the
  # record's `to` agreeing with the snapshot's phase. A disagreement
  # is the record and the snapshot contradicting each other — a
  # provenance defect, surfaced as its own outcome.
  defp position_of(_node_id, [], _content), do: {:error, {:refused, :no_transitions}}

  defp position_of(node_id, rows, content) do
    last = List.last(rows)

    if last["to"] == content["value"] do
      {:ok, %{"graph" => Continuum.graph_of(node_id), "seq" => last["seq"]}}
    else
      {:error,
       {:provenance_defect,
        %{
          "subject" => node_id,
          "record_phase" => last["to"],
          "snapshot_phase" => content["value"],
          "seq" => last["seq"]
        }}}
    end
  end

  # The transitions at or before the position are the State's
  # transition provenance: one `node_id@seq` ref per row, each
  # resolvable against Ledger.transitions/1 for the subject.
  defp transition_refs(node_id, rows, seq) do
    rows
    |> Enum.filter(&(&1["seq"] <= seq))
    |> Enum.map(&"#{node_id}@#{&1["seq"]}")
  end

  defp receipt_refs(rows, seq) do
    rows
    |> Enum.filter(&(&1["seq"] <= seq))
    |> Enum.map(& &1["evidence_ref"])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
