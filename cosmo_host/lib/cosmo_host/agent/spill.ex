defmodule CosmoHost.Agent.Spill do
  @moduledoc """
  Tool-output spill with reference re-injection (A-07).

  A tool result larger than `:agent_spill_bytes` (default 16_384) does
  not enter the journal as its full body, and is not truncated either:
  the full bytes go to the spill store (the host's content-addressed
  `CosmoHost.Agent.BlobStore`, the data plane the journal already
  uses), and the journal record carries a bounded *reference* in its
  place — a head preview, the byte count and the reference digest:

      %{
        "kind" => "tool_result",
        "content" => "<512-byte preview>\\n[spilled tool output: …]",
        "spill" => %{"sha256" => digest, "bytes" => n, "kept_bytes" => k}
      }

  Beside it the session journals a structured reference record:

      %{"kind" => "spill", "ref" => digest, "bytes" => n,
        "name" => tool, "call_id" => id, "kept_bytes" => k}

  so every spill in a journal can be enumerated (`references/1`)
  without reading bodies.

  Re-injection happens through the context assembly path
  (`Compaction.messages/2`), under a size budget: a spilled result
  enters the prompt as its reference text, unless a later journal
  record recalls it —

      %{"kind" => "spill_recall", "ref" => digest}

  — in which case the stored bytes are re-injected for that assembly,
  clipped to what remains of the assembly's re-injection budget
  (`:reinject_budget` option, else `:agent_spill_reinject_bytes`,
  default 16_384 bytes per assembly, shared across recalls in journal
  order). A recall whose budget is spent stays a reference. The full
  bytes remain in the store and in `history_search` throughout; spill
  changes what the prompt carries, never what the record holds.

  This is distinct from `CosmoHost.Agent.ToolResult`, which shapes a
  result once at the kernel boundary (head/tail kept, full text in an
  unindexed spillover file named in the truncated body), and from
  `BlobStore` externalization, which stores a record's bytes but
  restores them in full at assembly. Spill is the journal-level
  reference: structured, enumerable, recallable, budgeted.
  """

  alias CosmoHost.Agent.{BlobStore, Journal}

  @default_threshold 16_384
  @default_reinject 16_384
  @preview 512

  @doc "The size above which a tool result spills to a reference."
  @spec threshold() :: non_neg_integer()
  def threshold do
    case Application.get_env(:cosmo_host, :agent_spill_bytes) do
      n when is_integer(n) and n >= 0 -> n
      _other -> @default_threshold
    end
  end

  @doc "The per-assembly re-injection budget in bytes."
  @spec reinject_budget() :: non_neg_integer()
  def reinject_budget do
    case Application.get_env(:cosmo_host, :agent_spill_reinject_bytes) do
      n when is_integer(n) and n >= 0 -> n
      _other -> @default_reinject
    end
  end

  @doc "Whether a journal record is a spilled reference."
  @spec reference?(map()) :: boolean()
  def reference?(%{"spill" => %{"sha256" => sha}}), do: BlobStore.digest?(sha)
  def reference?(_record), do: false

  @doc "The reference digest a record spills to, or `nil`."
  @spec ref_of(map()) :: String.t() | nil
  def ref_of(%{"spill" => %{"sha256" => sha}}), do: sha
  def ref_of(%{"kind" => "spill", "ref" => sha}), do: sha
  def ref_of(_record), do: nil

  @doc """
  Spill a tool-result record whose effective content (blob-restored)
  exceeds the threshold (`:threshold` option overrides). Returns
  `{record, spill_record}`; an unspilled record returns `{record, nil}`.
  A record already spilled and a non-tool-result return the record
  unchanged with a `nil` spill record. A store failure also returns a
  `nil` spill record, but the record is marked `"spill_failed"` and the
  failure is logged: the body is journalled inline, visibly, rather
  than silently indistinguishable from a result under the threshold.
  """
  @spec maybe_spill(map(), keyword()) :: {map(), map() | nil}
  def maybe_spill(entry, opts \\ [])

  def maybe_spill(%{"kind" => "tool_result"} = entry, opts) do
    threshold = Keyword.get(opts, :threshold, threshold())
    content = BlobStore.content(entry)

    cond do
      reference?(entry) ->
        {entry, nil}

      not is_binary(content) or byte_size(content) <= threshold ->
        {entry, nil}

      true ->
        case store(entry, content) do
          {:ok, sha, bytes} ->
            text = reference_text(content, sha, bytes)

            spilled =
              entry
              |> Map.delete("blob")
              |> Map.put("content", text)
              |> Map.put("spill", %{
                "sha256" => sha,
                "bytes" => bytes,
                "kept_bytes" => byte_size(text)
              })

            spill_record = %{
              "kind" => "spill",
              "ref" => sha,
              "bytes" => bytes,
              "name" => entry["name"],
              "call_id" => entry["id"],
              "kept_bytes" => byte_size(text)
            }

            {spilled, spill_record}

          {:error, reason} ->
            # Fail-open, but never silently: the entry is journalled
            # inline (the alternative is stalling the turn on a store
            # fault) and marked, so the retained body is visible and
            # countable rather than indistinguishable from a result
            # that was never a spill candidate.
            require Logger

            Logger.warning(
              "agent spill: store failed (#{inspect(reason)}); " <>
                "tool result #{entry["id"] || "?"} journalled inline"
            )

            {Map.put(entry, "spill_failed", true), nil}
        end
    end
  end

  def maybe_spill(entry, _opts), do: {entry, nil}

  # A blobbed record already names its digest and bytes; reuse them.
  defp store(%{"blob" => %{"sha256" => sha, "bytes" => bytes}}, _content),
    do: {:ok, sha, bytes}

  defp store(_entry, content) do
    case BlobStore.put(content) do
      {:ok, %{"sha256" => sha, "bytes" => bytes}} -> {:ok, sha, bytes}
      {:error, _} = error -> error
    end
  end

  @doc "The bounded reference text a spilled record carries."
  @spec reference_text(binary(), String.t(), non_neg_integer()) :: String.t()
  def reference_text(content, sha, bytes) do
    preview = whole_head(binary_part(content, 0, min(@preview, byte_size(content))))

    preview <>
      "\n[spilled tool output: #{bytes} bytes in the spill store, ref sha256:#{sha}; " <>
      "the full output re-enters context only when recalled]"
  end

  @doc "The stored bytes of a reference, when the store holds them."
  @spec fetch(String.t()) :: {:ok, binary()} | {:error, term()}
  def fetch(sha), do: BlobStore.get(sha)

  @doc """
  Every spill reference in a journal, oldest first, one per digest:
  the `spill` records and the spilled entries they describe, merged.
  """
  @spec references([map()]) :: [map()]
  def references(records) do
    records
    |> Enum.sort_by(&(&1["seq"] || 0))
    |> Enum.reduce([], fn record, acc ->
      case ref_of(record) do
        nil ->
          acc

        sha ->
          case Enum.find_index(acc, &(&1["ref"] == sha)) do
            nil ->
              acc ++ [reference(record, sha)]

            index ->
              List.replace_at(acc, index, Map.merge(Enum.at(acc, index), reference(record, sha)))
          end
      end
    end)
  end

  defp reference(%{"kind" => "spill"} = record, sha) do
    %{
      "ref" => sha,
      "bytes" => record["bytes"],
      "name" => record["name"],
      "call_id" => record["call_id"],
      "kept_bytes" => record["kept_bytes"]
    }
  end

  defp reference(%{"spill" => spill} = record, sha) do
    %{
      "ref" => sha,
      "bytes" => spill["bytes"],
      "name" => record["name"],
      "call_id" => record["id"],
      "kept_bytes" => spill["kept_bytes"]
    }
  end

  @doc "The record that recalls a reference into context."
  @spec recall_entry(String.t()) :: map()
  def recall_entry(sha), do: %{"kind" => "spill_recall", "ref" => sha}

  @doc """
  Recall a reference in a session: appends the recall record when the
  reference is one of the session's spills and the store holds it.
  """
  @spec recall(String.t(), String.t(), module()) :: :ok | {:error, term()}
  def recall(session_id, sha, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id),
         true <- Enum.any?(references(records), &(&1["ref"] == sha)) || {:error, :unknown_ref},
         {:ok, _bytes} <- fetch(sha) do
      case append(journal, session_id, [recall_entry(sha)], records) do
        :ok -> :ok
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  The context-assembly transform: records (oldest first) with recalled
  spills re-injected under the budget. A spilled record whose reference
  a later `spill_recall` record names is replaced by one carrying the
  stored bytes, clipped to the budget remaining at that point
  (`:reinject_budget` option); its `"spill"` field is replaced by
  `"recalled" => ref`. Every other record passes through unchanged —
  an unrecalled spill keeps its bounded reference text.
  """
  @spec assemble([map()], keyword()) :: [map()]
  def assemble(records, opts \\ []) do
    budget = Keyword.get(opts, :reinject_budget, reinject_budget())
    recalled = recalled_refs(records)

    # The budget is charged once per digest, as references/1 counts:
    # duplicate records of one spill (identical tool outputs share a
    # digest) re-enter with the same injected bytes at no extra charge,
    # so duplicates are treated alike instead of the second being
    # clipped or left a reference.
    {assembled, _spent} =
      Enum.map_reduce(records, {0, %{}}, fn record, {spent, injected} ->
        sha = ref_of(record)

        cond do
          not reference?(record) ->
            {record, {spent, injected}}

          not MapSet.member?(recalled, sha) ->
            {record, {spent, injected}}

          Map.has_key?(injected, sha) ->
            entry =
              record
              |> Map.delete("spill")
              |> Map.put("content", Map.fetch!(injected, sha))
              |> Map.put("recalled", sha)

            {entry, {spent, injected}}

          spent >= budget ->
            {record, {spent, injected}}

          true ->
            case fetch(sha) do
              {:ok, bytes} ->
                room = budget - spent
                body = clip(bytes, room)

                entry =
                  record
                  |> Map.delete("spill")
                  |> Map.put("content", body)
                  |> Map.put("recalled", sha)

                {entry, {spent + byte_size(body), Map.put(injected, sha, body)}}

              {:error, _reason} ->
                {record, {spent, injected}}
            end
        end
      end)

    assembled
  end

  # A recall counts only for a spill at or before it in the journal.
  defp recalled_refs(records) do
    {_seen, recalled} =
      Enum.reduce(records, {MapSet.new(), MapSet.new()}, fn record, {seen, recalled} ->
        cond do
          reference?(record) or record["kind"] == "spill" ->
            {MapSet.put(seen, ref_of(record)), recalled}

          record["kind"] == "spill_recall" and MapSet.member?(seen, record["ref"]) ->
            {seen, MapSet.put(recalled, record["ref"])}

          true ->
            {seen, recalled}
        end
      end)

    recalled
  end

  @doc """
  What a spilled record contributes to the prompt: its bounded
  reference text. An unspilled record contributes its stored content.
  Assembly uses this; storage-level readers (history search) use
  `BlobStore.content/1`, which resolves the reference to the full bytes.
  """
  @spec context_content(map()) :: binary()
  def context_content(%{"spill" => _spill, "content" => content}) when is_binary(content),
    do: content

  def context_content(record), do: BlobStore.content(record)

  defp clip(text, max) when byte_size(text) <= max, do: text

  # The result never exceeds `max`: when the budget cannot hold the
  # body plus the marker, the marker itself is truncated to the
  # budget rather than appended whole past it.
  defp clip(text, max) do
    marker = "\n[re-injection clipped to the assembly budget]"

    if max < byte_size(marker) do
      binary_part(marker, 0, max(max, 0))
    else
      room = max - byte_size(marker)
      whole_head(binary_part(text, 0, min(room, byte_size(text)))) <> marker
    end
  end

  defp whole_head(""), do: ""

  defp whole_head(part) do
    if String.valid?(part), do: part, else: whole_head(binary_part(part, 0, byte_size(part) - 1))
  end

  # The warden's append pattern, as in Checkpoints: seq continues from
  # the journal's last record; the file lease is released after an
  # out-of-session write.
  defp append(journal, session_id, entries, records) do
    first = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1

    stamp = %{
      "turn" => (records |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    stamped =
      Enum.with_index(entries, fn entry, at ->
        stamp |> Map.merge(entry) |> Map.put("seq", first + at)
      end)

    result = journal.append(session_id, stamped)
    if journal in [Journal.File, Journal.Tee], do: Journal.File.close(session_id)
    result
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
