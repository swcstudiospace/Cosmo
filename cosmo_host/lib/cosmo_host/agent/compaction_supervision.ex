defmodule CosmoHost.Agent.CompactionSupervision do
  @moduledoc """
  Supervision of compaction outcomes (A-06).

  Every compaction the session journals — a model summary or the
  deterministic digest that replaces a failed one — gains a
  `compaction_supervision` record beside it, stating what was compacted,
  what was kept verbatim and the outcome verdict:

      %{
        "kind" => "compaction_supervision",
        "through" => seq,
        "arm" => "threshold" | "overflow" | "empty_reply" | "refusal" |
                 "requested" | nil,
        "outcome" => "summarised" | "digest",
        "verdict" => "ok" | "degraded",
        "summary_bytes" => n,
        "compacted" => %{"records" => n, "bytes" => n,
                         "kinds" => %{kind => n},
                         "from_seq" => seq | nil, "to_seq" => seq | nil},
        "kept" => %{"records" => n, "bytes" => n},
        "transcript_bytes" => n,
        "limit" => n
      }

  The compacted range is what the new summary covers: the transcript
  records after the previous summary's `through`, up to the new plan's
  `through`. The kept range is everything after it. Byte counts use the
  prompt's own measure (`Compaction.size/1` over `Compaction.messages/2`),
  so a supervision record is comparable with the budget that triggered
  the compaction. A model summary is verdict `ok`; the fallback digest
  is `degraded` — the range was covered, but not by the model.

  The verdict and the ranges are what `CosmoHost.Agent.RefineGate`
  judges. This module only records; it never decides.
  """

  alias CosmoHost.Agent.{Compaction, Journal}

  @history ["input", "assistant", "tool_result"]

  @type outcome :: :model | :fallback

  @doc "The transcript kinds a supervision record counts."
  @spec history_kinds() :: [String.t()]
  def history_kinds, do: @history

  @doc """
  The supervision record for a compaction. `records` is the session's
  journal (oldest first) *before* the summary is appended; `plan` is the
  `Compaction.plan/4` the summary answers; `summary` is the summary
  record being journalled; `outcome` is `:model` or `:fallback`.
  Options: `:arm` — the compaction trigger, when the caller knows it.
  """
  @spec entry([map()], Compaction.plan(), map(), outcome(), keyword()) :: map()
  def entry(records, plan, summary, outcome, opts \\ []) do
    previous = latest_summary(records)
    covered_from = if previous, do: previous["through"], else: -1

    compacted =
      Enum.filter(records, fn record ->
        is_integer(record["seq"]) and record["seq"] > covered_from and
          record["seq"] <= plan.through and record["kind"] in @history
      end)

    kept =
      Enum.filter(records, fn record ->
        is_integer(record["seq"]) and record["seq"] > plan.through and
          record["kind"] in @history
      end)

    %{
      "kind" => "compaction_supervision",
      "through" => plan.through,
      "arm" => arm_name(Keyword.get(opts, :arm)),
      "outcome" => outcome_name(outcome),
      "verdict" => verdict(outcome),
      "summary_bytes" => byte_size(summary["text"] || ""),
      "compacted" => %{
        "records" => length(compacted),
        "bytes" => transcript_bytes(compacted),
        "kinds" => kind_counts(compacted),
        "from_seq" => first_seq(compacted),
        "to_seq" => last_seq(compacted)
      },
      "kept" => %{"records" => length(kept), "bytes" => transcript_bytes(kept)},
      "transcript_bytes" => plan.bytes,
      "limit" => plan.limit
    }
  end

  @doc "Every supervision record in a journal, oldest first."
  @spec supervisions([map()]) :: [map()]
  def supervisions(records) do
    records
    |> Enum.sort_by(&(&1["seq"] || 0))
    |> Enum.filter(&(&1["kind"] == "compaction_supervision"))
  end

  @doc "The newest supervision record in a journal, or `nil`."
  @spec latest([map()]) :: map() | nil
  def latest(records), do: records |> supervisions() |> List.last()

  @doc """
  Append the supervision record for a compaction to a session's journal
  (the out-of-session counterpart of the session's own journalling).
  `records` is the journal as loaded, before the summary was appended.
  """
  @spec record(
          String.t(),
          [map()],
          Compaction.plan(),
          map(),
          outcome(),
          keyword(),
          module()
        ) :: :ok | {:error, term()}
  def record(
        session_id,
        records,
        plan,
        summary,
        outcome,
        opts \\ [],
        journal \\ Journal.default()
      ) do
    entry = entry(records, plan, summary, outcome, opts)

    case append(journal, session_id, [entry], records ++ [summary]) do
      :ok -> :ok
      {:error, _} = error -> error
    end
  end

  defp verdict(:model), do: "ok"
  defp verdict(:fallback), do: "degraded"
  defp verdict(_other), do: "degraded"

  defp outcome_name(:model), do: "summarised"
  defp outcome_name(:fallback), do: "digest"
  defp outcome_name(_other), do: "digest"

  defp arm_name(arm) when arm in [:threshold, :overflow, :empty_reply, :refusal, :requested],
    do: Atom.to_string(arm)

  defp arm_name(_arm), do: nil

  defp latest_summary(records) do
    records |> Enum.reverse() |> Enum.find(&(&1["kind"] == "summary"))
  end

  defp transcript_bytes(records), do: records |> Compaction.messages() |> Compaction.size()

  defp kind_counts(records) do
    Enum.reduce(records, %{}, fn record, counts ->
      Map.update(counts, record["kind"], 1, &(&1 + 1))
    end)
  end

  defp first_seq([]), do: nil
  defp first_seq(records), do: records |> Enum.map(& &1["seq"]) |> Enum.min()

  defp last_seq([]), do: nil
  defp last_seq(records), do: records |> Enum.map(& &1["seq"]) |> Enum.max()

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
