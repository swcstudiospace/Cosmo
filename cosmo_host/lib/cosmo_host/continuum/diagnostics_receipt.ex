defmodule CosmoHost.Continuum.DiagnosticsReceipt do
  @moduledoc """
  The diagnostics snapshot receipt (LSP Diagnostics Continuum, W2/U1):
  the pure half — schema, canonical form, content hash, severity
  mapping and projection. Storage and read-back live in
  `CosmoHost.Continuum.DiagnosticsReceipts`, on the ledger's existing
  receipt machinery (`continuum_receipts`, see the U0 annex C1/C2).

  A snapshot is a plain string-keyed map, JSON-encoded into the
  receipt's `detail`. Fields (schema version 1):

    * `schema_version` — 1
    * `workspace` — the canonical resolved path of the workspace root
      (identity is this path only; a moved tree is a different
      workspace and reads as UNKNOWN, never as a false match).
      Canonicalisation itself happens at the ledger write/read
      path (`DiagnosticsReceipts.canonical_workspace/1`), so every
      stored snapshot and every lookup share the one identity
    * `workspace_name` — the name the capture boundary used
    * `revision` — VCS head, else a content fingerprint of the
      coverage set (supplied by the capturer; this module does not
      invent one)
    * `boundary` — `tool_write | gate_run | explicit_request |
      landing_refresh`
    * `actor` — the capturing host component or seat identity
    * `captured_at` — ISO-8601 timestamp (evidence for humans; never
      used for ordering — the per-workspace `seq`, assigned by the
      ledger write path in `DiagnosticsReceipts`, is the only order)
    * `seq` — per-workspace sequence, assigned at write time (absent
      in a not-yet-recorded snapshot)
    * `coverage` — the files the snapshot covers, sorted
    * `outcome` — `complete | partial`; `partial_gap` names the gap
      when partial (a partial picture can never project CLEAN)
    * `diagnostics` — the broker's diagnostics, normalised (below)
      and sorted by (file, range, code)
    * `counts` — severity counts **derived** from the diagnostics,
      never stored from a separate source
    * `content_hash` — `sha256:<hex>` over the canonical form of
      {workspace, revision, boundary, coverage, diagnostics,
      outcome, partial_gap}; the same picture always hashes
      identically. The hash is the idempotency key and the citation
      handle for gating/steering.

  Diagnostics are server-agnostic: every entry carries its `server`
  (typescript-language-server, elixirls, ocamllsp, …) and the shape
  is identical for all of them.

  Severity mapping is the LSP enumeration (1 Error, 2 Warning,
  3 Information, 4 Hint). An unmapped severity is treated as
  error-severity for gating until its mapping is verified from a
  real broker response — fail closed (BUILD-PLAN §3/§5).
  """

  @schema_version 1

  @boundaries ~w(tool_write gate_run explicit_request landing_refresh)

  @severity_names %{1 => "error", 2 => "warning", 3 => "information", 4 => "hint"}

  def schema_version, do: @schema_version
  def boundaries, do: @boundaries

  @doc """
  The severity name for an LSP severity value. Unmapped values
  (outside 1..4, or not an integer) map to `"error"` — fail closed.
  """
  @spec severity_name(term()) :: String.t()
  def severity_name(severity), do: Map.get(@severity_names, severity, "error")

  @doc "True when the severity is error-severity, mapped or unmapped."
  @spec error_severity?(term()) :: boolean()
  def error_severity?(severity), do: severity_name(severity) == "error"

  @doc """
  Build a snapshot (without `seq`/`content_hash`, which the write
  path finalises) from capture attributes:

      %{
        workspace: canonical_path, workspace_name: name,
        revision: rev, boundary: "tool_write", actor: who,
        captured_at: iso8601,
        outcome: "complete" | "partial", partial_gap: nil | text,
        files: [%{file: path, server: id, diagnostics: [broker entries]}]
      }

  Broker entries are the server's verbatim maps (string keys:
  `range`, `severity`, `code`, `message`, optional `source`).
  Returns `{:ok, snapshot}` or `{:error, reason}`.
  """
  @spec build(map()) :: {:ok, map()} | {:error, term()}
  def build(attrs) when is_map(attrs) do
    workspace = attrs[:workspace] || attrs["workspace"]
    boundary = attrs[:boundary] || attrs["boundary"]
    # No default outcome (review F-7 on PR #521): completeness is a
    # claim the capturer must make explicitly. An omitted outcome
    # is an error, never a silent "complete".
    outcome = attrs[:outcome] || attrs["outcome"]
    files = attrs[:files] || attrs["files"] || []

    cond do
      not (is_binary(workspace) and workspace != "") ->
        {:error, :workspace_required}

      boundary not in @boundaries ->
        {:error, {:unknown_boundary, boundary}}

      is_nil(outcome) ->
        {:error, :outcome_required}

      outcome not in ["complete", "partial"] ->
        {:error, {:unknown_outcome, outcome}}

      not is_list(files) ->
        {:error, :files_must_be_a_list}

      true ->
        normalised = Enum.map(files, &normalise_file/1)

        diagnostics =
          normalised
          |> Enum.flat_map(& &1.diagnostics)
          |> sort_diagnostics()

        dropped = normalised |> Enum.map(& &1.dropped) |> Enum.sum()

        # A capture that dropped malformed broker entries is
        # partial by construction, whatever the capturer claimed
        # (review F-7): the gap is named, and a partial picture
        # can never project CLEAN.
        {outcome, partial_gap} =
          downgrade_for_dropped(
            outcome,
            attrs[:partial_gap] || attrs["partial_gap"],
            dropped
          )

        coverage =
          files
          |> Enum.map(&file_path/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.sort()
          |> Enum.uniq()

        snapshot = %{
          "schema_version" => @schema_version,
          "workspace" => workspace,
          "workspace_name" => attrs[:workspace_name] || attrs["workspace_name"],
          "revision" => attrs[:revision] || attrs["revision"],
          "boundary" => boundary,
          "actor" => attrs[:actor] || attrs["actor"],
          "captured_at" => attrs[:captured_at] || attrs["captured_at"],
          "coverage" => coverage,
          "outcome" => outcome,
          "partial_gap" => partial_gap,
          "diagnostics" => diagnostics,
          "counts" => counts(diagnostics)
        }

        {:ok, snapshot}
    end
  end

  def build(_), do: {:error, :invalid_input}

  defp downgrade_for_dropped(outcome, gap, 0), do: {outcome, gap}

  defp downgrade_for_dropped(_outcome, gap, dropped) do
    note = "dropped #{dropped} malformed broker #{if dropped == 1, do: "entry", else: "entries"}"

    {"partial", if(gap, do: gap <> "; " <> note, else: note)}
  end

  defp file_path(%{} = file), do: file[:file] || file["file"] || file[:path] || file["path"]
  defp file_path(_), do: nil

  # Returns %{diagnostics: [...], dropped: n}. A malformed entry
  # (not a map) is dropped, never raised on (review F-3 on
  # PR #521): one bad entry must not crash a whole capture. The
  # drop is counted, and build/1 downgrades the capture to
  # partial on any drop (review F-7) — a dropped entry could have
  # been an error, so the picture is never silently complete.
  defp normalise_file(%{} = file) do
    path = file_path(file)
    server = file[:server] || file["server"]
    entries = file[:diagnostics] || file["diagnostics"] || []
    entries = List.wrap(entries)

    # An entry counts as well-formed only as a map whose `code`
    # is a scalar (string, integer or nil — the LSP shapes). A
    # map/list code would raise in to_string/1 (review round 3
    # F-2 on PR #521); such an entry is malformed and dropped,
    # like any non-map entry.
    {maps, dropped} =
      Enum.split_with(entries, fn
        %{"code" => code} when is_binary(code) or is_integer(code) or is_nil(code) -> true
        %{"code" => _other} -> false
        %{} -> true
        _ -> false
      end)

    diagnostics =
      Enum.map(maps, fn entry ->
        severity = entry["severity"]

        %{
          "file" => path,
          "server" => server,
          "range" => entry["range"],
          "severity" => severity,
          "severity_name" => severity_name(severity),
          "code" => code_string(entry["code"]),
          "message" => entry["message"],
          "source" => entry["source"]
        }
      end)

    %{diagnostics: diagnostics, dropped: length(dropped)}
  end

  # A non-map entry in the files list is itself a dropped unit
  # (review round 3 F-1 on PR #521): it must force the capture
  # partial like any other drop, never vanish silently.
  defp normalise_file(_), do: %{diagnostics: [], dropped: 1}

  defp code_string(nil), do: nil
  defp code_string(code) when is_binary(code), do: code
  defp code_string(code) when is_integer(code), do: Integer.to_string(code)

  @doc """
  Diagnostics sorted by (file, range start, code) — the order the
  canonical form and the content hash are computed over, so two
  captures of the same picture in different publish orders hash
  identically.
  """
  @spec sort_diagnostics([map()]) :: [map()]
  def sort_diagnostics(diagnostics) do
    Enum.sort_by(diagnostics, fn d ->
      # Malformed shapes sort as absent, never raise (review
      # round 5 F-7 on PR #521): range/start/line/character are
      # only read when they are maps/integers of the right shape.
      start =
        case d["range"] do
          %{"start" => %{} = start} -> start
          _ -> %{}
        end

      {
        d["file"] || "",
        if(is_integer(start["line"]), do: start["line"], else: -1),
        if(is_integer(start["character"]), do: start["character"], else: -1),
        if(is_binary(d["code"]), do: d["code"], else: ""),
        if(is_binary(d["message"]), do: d["message"], else: "")
      }
    end)
  end

  @doc "Severity counts derived from the diagnostics list. The only source."
  @spec counts([map()]) :: %{String.t() => non_neg_integer()}
  def counts(diagnostics) do
    base = %{"error" => 0, "warning" => 0, "information" => 0, "hint" => 0, "total" => 0}

    Enum.reduce(diagnostics, base, fn d, acc ->
      name = d["severity_name"] || severity_name(d["severity"])

      acc
      |> Map.update!(name, &(&1 + 1))
      |> Map.update!("total", &(&1 + 1))
    end)
  end

  @doc """
  The canonical form of a snapshot for hashing: the JSON encoding
  (object keys sorted at every depth) of {workspace, revision,
  boundary, coverage sorted, diagnostics sorted, outcome,
  partial_gap}. Volatile fields (actor, timestamps, seq, counts)
  are excluded — counts are derived from the diagnostics, so they
  cannot disagree with the hash.

  `outcome`/`partial_gap` are **inside** the form on purpose
  (review F-1 on PR #521): a partial capture and a complete capture
  of the same diagnostics are different pictures — if they hashed
  identically, the record-only-on-change no-op would swallow the
  partial capture and the workspace would stay projected CLEAN off
  the older complete receipt, breaking the rule that a partial
  picture never projects CLEAN.
  """
  @spec canonical_form(map()) :: String.t()
  def canonical_form(snapshot) do
    %{
      "workspace" => snapshot["workspace"],
      "revision" => snapshot["revision"],
      "boundary" => snapshot["boundary"],
      "coverage" => snapshot["coverage"] |> List.wrap() |> Enum.sort(),
      "diagnostics" => snapshot["diagnostics"] |> List.wrap() |> sort_diagnostics(),
      "outcome" => snapshot["outcome"],
      "partial_gap" => snapshot["partial_gap"]
    }
    |> canonical_encode()
  end

  @doc "`sha256:<lowercase hex>` of the snapshot's canonical form."
  @spec content_hash(map()) :: String.t()
  def content_hash(snapshot) do
    "sha256:" <>
      (:crypto.hash(:sha256, canonical_form(snapshot)) |> Base.encode16(case: :lower))
  end

  @doc "The snapshot with its `content_hash` filled in."
  @spec with_hash(map()) :: map()
  def with_hash(snapshot), do: Map.put(snapshot, "content_hash", content_hash(snapshot))

  @doc """
  The projected state of a workspace from its latest snapshot:

    * `UNKNOWN` — no snapshot, or a partial snapshot carrying no
      diagnostics (a partial picture can never project CLEAN, and
      with nothing recorded it cannot project ADVISORY either)
    * `CLEAN` — a complete snapshot with zero diagnostics
    * `ADVISORY` — diagnostics present, none error-severity
    * `ERROR_PRESENT` — at least one error-severity diagnostic
      (unmapped severities count as error — fail closed)
  """
  @spec projection(map() | nil) :: String.t()
  def projection(nil), do: "UNKNOWN"

  def projection(snapshot) do
    diagnostics = snapshot["diagnostics"] || []

    cond do
      Enum.any?(diagnostics, &error_severity?(&1["severity"])) -> "ERROR_PRESENT"
      diagnostics != [] -> "ADVISORY"
      snapshot["outcome"] == "partial" -> "UNKNOWN"
      true -> "CLEAN"
    end
  end

  # ----------------------------------------------------------------
  # Canonical JSON encoding (keys sorted at every depth). Jason
  # encodes maps in term order, which is not a portable canonical
  # form for maps over the small-map limit; this encoder is the one
  # the hash discipline stands on, so it is explicit and total over
  # the JSON value space the snapshots use.
  @doc false
  @spec canonical_encode(term()) :: String.t()
  def canonical_encode(value) when is_map(value) do
    inner =
      value
      |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
      |> Enum.map_join(",", fn {k, v} ->
        Jason.encode!(to_string(k)) <> ":" <> canonical_encode(v)
      end)

    "{" <> inner <> "}"
  end

  def canonical_encode(value) when is_list(value) do
    "[" <> Enum.map_join(value, ",", &canonical_encode/1) <> "]"
  end

  def canonical_encode(value), do: Jason.encode!(value)
end
