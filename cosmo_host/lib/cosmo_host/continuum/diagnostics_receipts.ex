defmodule CosmoHost.Continuum.DiagnosticsReceipts do
  @moduledoc """
  The ledger write/read path for diagnostics snapshot receipts
  (LSP Diagnostics Continuum, W2/U1) — the single writer of this
  receipt class, on the host's existing receipt machinery: rows in
  `continuum_receipts` written by `CosmoHost.Continuum.Ledger.seed_receipt/5`,
  the snapshot JSON in `detail` (the representation every existing
  receipt class uses — U0 annex C2). No parallel store, no new table.

  Receipt identity:

    * `tool` is `"lsp.diagnostics_snapshot"`;
    * `outcome` is the projected state (`CLEAN`, `ADVISORY`,
      `ERROR_PRESENT`, `UNKNOWN`) so the receipt check's
      tool+outcome validation holds;
    * `correlation_id` is the workspace digest (below);
    * `receipt_id` is
      `lsp-diag-<workspace digest, 24 hex>-<seq, zero-padded 10>-<content hash, 8 hex>`.
      The id is unique per snapshot, so `seed_receipt`'s
      `REPLACE INTO` never overwrites an earlier snapshot — the
      class is append-only in effect, supersede is by recency only.
      The hash suffix also means two concurrent writers cannot
      collapse into one row (the attempts class's F-4 lesson); if
      two writers ever race the same `seq`, both rows survive and
      `latest/1` resolves deterministically (highest seq, then
      latest `ts`, then receipt id).

  The per-workspace `seq` is assigned **here**, at the ledger write
  path — the only order gating trusts (timestamps never order).
  Assignment is read-then-write over the workspace's existing
  receipts; the ledger has no transaction surface (no existing
  receipt class has one either), and the id discipline above keeps
  a race from losing a snapshot.

  Idempotency / record-only-on-change: a write whose content hash
  equals the latest receipt's hash for the workspace is a no-op
  returning `{:ok, :unchanged, latest}`.

  Read-back is ledger-only — no broker session opens on the read
  path. Three shapes: `latest/1`, `history/2`, `by_hash/1`.
  Publication on JetStream (`Continuum.Flow.publish_event/2`) is
  the capture unit's step (W2/U2), not this core's.
  """

  alias CosmoHost.Continuum.{DiagnosticsReceipt, Ledger}

  @tool "lsp.diagnostics_snapshot"
  @id_prefix "lsp-diag-"

  def tool, do: @tool

  @doc "The workspace digest: sha256 of the canonical path, first 24 hex chars."
  @spec workspace_digest(String.t()) :: String.t()
  def workspace_digest(workspace) when is_binary(workspace) do
    :crypto.hash(:sha256, workspace) |> Base.encode16(case: :lower) |> binary_part(0, 24)
  end

  @doc "The receipt id for one snapshot of a workspace at a sequence."
  @spec receipt_id(String.t(), non_neg_integer(), String.t()) :: String.t()
  def receipt_id(workspace, seq, content_hash) do
    hash_part =
      content_hash
      |> String.trim_leading("sha256:")
      |> binary_part(0, 8)

    @id_prefix <>
      workspace_digest(workspace) <>
      "-" <> String.pad_leading(Integer.to_string(seq), 10, "0") <> "-" <> hash_part
  end

  @doc """
  The canonical form of a workspace identity (review round 4
  F-3 on PR #521): the broker's own canonicalisation
  (`CosmoHost.Lsp.canonical/1` — Path.expand plus a bounded
  symlink walk over **every** path component, intermediate
  directories included; review round 5 F-6/F-9: a final-component
  link read does not resolve intermediate symlinks and is not
  used). Receipt identity and broker identity are therefore the
  same resolution by construction. When canonicalisation refuses
  (link-hop budget exhausted), the lexically expanded path is
  used; it can never collide with the resolved form of a
  different existing workspace.
  """
  @spec canonical_workspace(String.t()) :: String.t()
  # An empty workspace stays empty (review round 6 F-1 on
  # PR #521): Path.expand("") is the current working directory,
  # and canonicalising before validation would launder a
  # missing workspace into a real one, defeating
  # DiagnosticsReceipt.build/1's :workspace_required check.
  # The empty case is its own clause so the construct is
  # unambiguous at the cited location.
  def canonical_workspace(""), do: ""

  def canonical_workspace(path) when is_binary(path) do
    if String.trim(path) == "" do
      ""
    else
      # CosmoHost.Lsp.canonical/1 already expands lexically
      # before its symlink walk, so its result is the canonical
      # identity; it returns nil only when the link-hop budget is
      # exhausted, in which case the unexpanded input is kept —
      # no second expansion fallback exists here by design.
      CosmoHost.Lsp.canonical(path) || path
    end
  end

  @doc """
  Record one snapshot. `attrs` is the capture map
  `DiagnosticsReceipt.build/1` accepts. Returns:

    * `{:ok, receipt}` — written; `receipt` is the decoded snapshot
      plus `receipt_id`, `seq` and `projection`;
    * `{:ok, :unchanged, receipt}` — the latest receipt for the
      workspace already carries this exact picture (same content
      hash); nothing was written;
    * `{:error, reason}` — the snapshot was invalid or the ledger
      could not be written.
  """
  @spec record(map()) :: {:ok, map()} | {:ok, :unchanged, map()} | {:error, term()}
  def record(attrs) do
    attrs = canonicalise_attrs(attrs)

    with {:ok, snapshot} <- DiagnosticsReceipt.build(attrs),
         snapshot = DiagnosticsReceipt.with_hash(snapshot),
         {:ok, latest} <- latest(snapshot["workspace"]) do
      if latest && latest["content_hash"] == snapshot["content_hash"] do
        {:ok, :unchanged, latest}
      else
        seq = if latest, do: (latest["seq"] || 0) + 1, else: 1
        write_checked(snapshot, seq, 3)
      end
    end
  end

  # Write, then verify (review round 5 F-8 on PR #521): seq
  # assignment is read-then-write and the ledger has no CAS, so a
  # concurrent writer can land the same seq. Because receipt ids
  # carry the content hash, both rows survive; the verify re-reads
  # the latest receipt and, if a *different* receipt holds this
  # seq, retries at the next seq — a stale capture therefore
  # cannot silently win the sequence. Bounded at 3 attempts; on
  # exhaustion the write stands and the collision is visible in
  # history (never hidden).
  defp write_checked(snapshot, seq, attempts_left) do
    case write(snapshot, seq) do
      {:ok, receipt} ->
        raced? =
          case latest(snapshot["workspace"]) do
            {:ok, %{"seq" => ^seq, "receipt_id" => winner}} -> winner != receipt["receipt_id"]
            _ -> false
          end

        if raced? and attempts_left > 1 do
          write_checked(snapshot, seq + 1, attempts_left - 1)
        else
          {:ok, receipt}
        end

      {:error, _} = error ->
        error
    end
  end

  defp write(snapshot, seq) do
    snapshot = Map.put(snapshot, "seq", seq)
    id = receipt_id(snapshot["workspace"], seq, snapshot["content_hash"])
    detail = DiagnosticsReceipt.canonical_encode(snapshot)
    projection = DiagnosticsReceipt.projection(snapshot)

    case Ledger.seed_receipt(
           id,
           @tool,
           projection,
           detail,
           workspace_digest(snapshot["workspace"])
         ) do
      :ok -> {:ok, present(snapshot, id)}
      {:error, _} = error -> error
    end
  end

  @doc """
  The latest receipt for a workspace (highest seq), decoded, or
  `{:ok, nil}` when the workspace has no receipt (its picture is
  UNKNOWN). Ledger only.
  """
  @spec latest(String.t()) :: {:ok, map() | nil} | {:error, term()}
  def latest(workspace) when is_binary(workspace) do
    case history(canonical_workspace(workspace), 1) do
      {:ok, [first | _]} -> {:ok, first}
      {:ok, []} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  def latest(_), do: {:error, :invalid_input}

  @doc "The workspace's receipts, newest first (seq descending)."
  @spec history(String.t(), pos_integer()) :: {:ok, [map()]} | {:error, term()}
  def history(workspace, limit \\ 20)

  def history(workspace, limit) when is_binary(workspace) and is_integer(limit) and limit > 0 do
    prefix = @id_prefix <> workspace_digest(canonical_workspace(workspace)) <> "-"

    # Receipt ids embed the zero-padded seq, so lexicographic
    # order on receipt_id IS seq order: the ledger query orders
    # and limits exactly, with no fetch cap that could hide the
    # highest seq (review round 6 F-2 on PR #521). The prefix is
    # hex + dashes only, safe inside the LIKE by construction;
    # limit is a validated integer.
    sql =
      "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
        "FROM continuum_receipts WHERE tool = '#{@tool}' " <>
        "AND receipt_id LIKE '#{prefix}%' ORDER BY receipt_id DESC LIMIT #{limit}"

    case Ledger.query(sql) do
      {:ok, rows} ->
        receipts =
          rows
          |> Enum.map(&decode_row/1)
          |> Enum.reject(&is_nil/1)

        {:ok, receipts}

      {:error, _} = error ->
        error
    end
  end

  def history(_, _), do: {:error, :invalid_input}

  @doc """
  One receipt by its content hash (`sha256:<64 hex>`), or
  `{:ok, nil}`. The same picture can be recorded again after a
  different picture intervened (a new seq, the same hash); the
  by-hash read returns the **newest** such receipt (highest seq),
  deterministically. The hash is validated against its exact shape
  before it reaches the SQL, so the lookup is safe by construction.
  """
  @spec by_hash(String.t()) :: {:ok, map() | nil} | {:error, term()}
  def by_hash("sha256:" <> hex = hash) when byte_size(hex) == 64 do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, hex) do
      # No LIMIT and an explicit ORDER BY (review F-6 on PR #521):
      # a capped, unordered pre-filter could drop the newest true
      # match before the seq comparison ever saw it. Matches for
      # one exact hash string are few by construction, and the
      # authoritative ordering (highest seq) is applied in Elixir
      # over the verified set below.
      sql =
        "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
          "FROM continuum_receipts WHERE tool = '#{@tool}' " <>
          "AND detail LIKE '%\"content_hash\":\"#{hash}\"%' ORDER BY ts DESC"

      case Ledger.query(sql) do
        {:ok, rows} ->
          # The LIKE is a coarse pre-filter over attacker-influenced
          # text (diagnostic messages can embed the hash-shaped
          # string); the decoded receipt's own content_hash must
          # equal the requested hash before the row counts as a
          # match (review F-5 on PR #521) — verified again on the
          # selected receipt before it is returned.
          newest =
            rows
            |> Enum.map(&decode_row/1)
            |> Enum.reject(&is_nil/1)
            |> Enum.filter(&(&1["content_hash"] == hash))
            |> Enum.max_by(fn r -> r["seq"] || 0 end, fn -> nil end)

          if newest && newest["content_hash"] == hash do
            {:ok, newest}
          else
            {:ok, nil}
          end

        {:error, _} = error ->
          error
      end
    else
      {:error, :invalid_hash}
    end
  end

  def by_hash(_), do: {:error, :invalid_hash}

  @doc "The projected state for a workspace, from its latest receipt."
  @spec projected_state(String.t()) :: {:ok, String.t()} | {:error, term()}
  def projected_state(workspace) do
    case latest(workspace) do
      {:ok, nil} -> {:ok, "UNKNOWN"}
      {:ok, receipt} -> {:ok, DiagnosticsReceipt.projection(receipt)}
      {:error, _} = error -> error
    end
  end

  # ----------------------------------------------------------------

  defp canonicalise_attrs(attrs) when is_map(attrs) do
    workspace = attrs[:workspace] || attrs["workspace"]

    if is_binary(workspace) do
      attrs
      |> Map.delete(:workspace)
      |> Map.put("workspace", canonical_workspace(workspace))
    else
      attrs
    end
  end

  defp canonicalise_attrs(attrs), do: attrs

  defp decode_row([id, ts, _correlation, _caller, _tool, _outcome, detail]) do
    case Jason.decode(detail) do
      {:ok, snapshot} -> present(snapshot, id, ts)
      _ -> nil
    end
  end

  defp decode_row(_), do: nil

  # The ledger row's `ts` rides along as `ts` (review F-2 on
  # PR #521): history's documented ordering is (seq, then latest
  # ts, then receipt id), and the tie-break can only use a ts the
  # decoded receipt actually carries.
  defp present(snapshot, receipt_id, ts \\ nil) do
    snapshot
    |> Map.put("receipt_id", receipt_id)
    |> Map.put("ts", ts)
    |> Map.put("projection", DiagnosticsReceipt.projection(snapshot))
  end
end
