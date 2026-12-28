defmodule CosmoHost.Board.Logic do
  @moduledoc """
  Pure board read-model logic: the console's `server/src/logic.ts`,
  plus its activity, liveness and call-tree derivations. The patterns
  spell out the JavaScript semantics: ASCII digits and word characters,
  `.` stops at any line terminator, and `$` means end of body.

  Entries and waves are `CosmoHost.Board.Ledger` rows (atom keys), and
  recorded instants are their ISO-8601 strings.
  """

  @type status :: String.t()

  @type wave_aggregate :: %{
          total: non_neg_integer(),
          done: non_neg_integer(),
          running: non_neg_integer(),
          blocked: non_neg_integer(),
          first_blocked_position: integer() | nil,
          current_position: integer() | nil
        }

  @type transition :: %{
          position: non_neg_integer(),
          title: String.t(),
          wave_id: non_neg_integer() | nil,
          from: String.t(),
          to: String.t()
        }

  @statuses ~w(waiting running blocked done)

  # Minutes: the SLA of a task that sets none, and the silence after
  # which a running task's feed reads as dark.
  @global_sla_limit_minutes 120
  @feed_dark_after_minutes 30
  @summary_chars 180

  # Anchored to END OF BODY with a greedy title, so only a trailing
  # transition parses (PR #135 review F-107, round 2 F-6).
  defp with_id,
    do:
      ~r/Wave\s+([0-9]+)\s+—\s+([^\n\r\x{2028}\x{2029}]+)\s+\[#([0-9]+)\]:\s+([A-Za-z0-9_]+)\s+→\s+([A-Za-z0-9_]+)\s*\z/u

  defp legacy,
    do:
      ~r/Wave\s+([0-9]+)\s+—\s+([^\n\r\x{2028}\x{2029}]+):\s+([A-Za-z0-9_]+)\s+→\s+([A-Za-z0-9_]+)\s*\z/u

  @doc "Parse the canonical wave transition that trails `body`, or `nil`."
  @spec parse_wave_transition(String.t()) :: transition() | nil
  def parse_wave_transition(body) do
    # JS `$` (no /m) also matches just before one final line terminator;
    # Elixir `\z` does not. Strip at most one trailing terminator
    # (`\r\n` counts as one) first so trailing-newline bodies parse alike.
    body = Regex.replace(~r/(?:\r\n|\n|\r|\x{2028}|\x{2029})\z/u, body, "")

    case Regex.run(with_id(), body, capture: :all_but_first) do
      [position, title, wave_id, from, to] ->
        transition(position, title, String.to_integer(wave_id), from, to)

      nil ->
        case Regex.run(legacy(), body, capture: :all_but_first) do
          [position, title, from, to] -> transition(position, title, nil, from, to)
          nil -> nil
        end
    end
  end

  defp transition(position, title, wave_id, from, to) do
    %{
      position: String.to_integer(position),
      title: title,
      wave_id: wave_id,
      from: from,
      to: to
    }
  end

  @doc "A transition belongs to a wave by id when it carries one, else by position."
  @spec wave_transition_matches?(map(), %{id: integer(), position: integer()}) :: boolean()
  def wave_transition_matches?(%{wave_id: nil, position: position}, wave),
    do: position == wave.position

  def wave_transition_matches?(%{wave_id: wave_id}, wave), do: wave_id == wave.id

  @doc "Replace runs of control characters with one space, so text cannot forge lines."
  @spec flatten_note_text(String.t()) :: String.t()
  def flatten_note_text(text), do: Regex.replace(~r/[\x00-\x1f\x7f]+/, text, " ")

  @doc """
  Disarm caller text before it goes into a structured status entry: no
  transition arrow, `[#id]` token or task-override phrase survives, so it
  cannot parse as a record (F-110).
  """
  @spec sanitize_structured_text(String.t()) :: String.t()
  def sanitize_structured_text(text) do
    text = text |> flatten_note_text() |> String.replace("→", "->") |> String.replace("[#", "[ #")
    Regex.replace(~r/(task)(\s+status)/iu, text, "\\1\u200B\\2")
  end

  @doc """
  Parse a task status override entry. Only the canonical phrase at the
  START of the body counts (round 2, F-7).
  """
  @spec parse_task_status_override(String.t()) :: %{
          is_override_entry: boolean(),
          override: status() | nil
        }
  def parse_task_status_override(body) do
    head = String.trim_leading(body)

    if String.starts_with?(String.downcase(head), "task status back to wave-derived") do
      %{is_override_entry: true, override: nil}
    else
      with [word] <-
             Regex.run(~r/\ATask status set to\s+([A-Za-z0-9_]+)/iu, head,
               capture: :all_but_first
             ),
           value = String.downcase(word),
           true <- value in @statuses do
        %{is_override_entry: true, override: value}
      else
        _ -> %{is_override_entry: false, override: nil}
      end
    end
  end

  @doc "The wave tallies of one task."
  @spec wave_aggregate([%{status: String.t(), position: integer()}]) :: wave_aggregate()
  def wave_aggregate(waves) do
    Enum.reduce(waves, empty_wave_aggregate(), fn %{status: status, position: position}, agg ->
      agg = %{agg | total: agg.total + 1}

      agg =
        case status do
          "done" ->
            %{agg | done: agg.done + 1}

          "running" ->
            %{agg | running: agg.running + 1}

          "blocked" ->
            %{
              agg
              | blocked: agg.blocked + 1,
                first_blocked_position: lowest(agg.first_blocked_position, position)
            }

          _pending ->
            agg
        end

      if status == "done",
        do: agg,
        else: %{agg | current_position: lowest(agg.current_position, position)}
    end)
  end

  @spec empty_wave_aggregate() :: wave_aggregate()
  def empty_wave_aggregate do
    %{
      total: 0,
      done: 0,
      running: 0,
      blocked: 0,
      first_blocked_position: nil,
      current_position: nil
    }
  end

  defp lowest(nil, position), do: position
  defp lowest(current, position), do: min(current, position)

  @doc "Derived task status and status line, with the console's wording."
  @spec derive_status_from_wave_aggregate(status() | nil, wave_aggregate()) :: map()
  def derive_status_from_wave_aggregate(status_override, agg) do
    %{total: total, done: done, running: running, blocked: blocked} = agg
    ticked = "#{done} of #{total} wave#{plural(total)} ticked"
    complete = "All #{total} wave#{plural(total)} complete"

    {status, line} =
      cond do
        status_override != nil ->
          line =
            if status_override == "done" and total > 0 and done == total,
              do: complete,
              else: "#{String.upcase(status_override)} — #{ticked}"

          {status_override, line}

        total > 0 and done == total ->
          {"done", complete}

        blocked > 0 ->
          position = agg.first_blocked_position || agg.current_position || "?"
          {"blocked", "Wave #{position} of #{total} BLOCKED — #{ticked}"}

        running > 0 or done > 0 ->
          line =
            if total == 0,
              do: "No waves yet",
              else: "Wave #{agg.current_position || total} of #{total} RUNNING — #{ticked}"

          {"running", line}

        true ->
          {"waiting", if(total == 0, do: "No waves yet", else: "WAITING — #{ticked}")}
      end

    %{
      status: status,
      manual: status_override != nil,
      status_line: line,
      done: done,
      running: running,
      blocked: blocked,
      total: total
    }
  end

  @doc """
  The entry id at which a wave claim's support window opens, looking below
  `cutoff`: the wave's latest non-done transition, else the task's first
  prompt entry, else its earliest entry, else 0. Never a timestamp (F-104).
  """
  @spec claim_window_start([map()], %{id: integer(), position: integer()}, integer()) ::
          non_neg_integer()
  def claim_window_start(entries, wave, cutoff) do
    before = Enum.filter(entries, &(&1.id < cutoff))

    opened =
      for %{kind: "status"} = entry <- before,
          parsed = parse_wave_transition(entry.body),
          parsed != nil and parsed.to != "done" and wave_transition_matches?(parsed, wave),
          reduce: 0 do
        latest -> max(latest, entry.id)
      end

    if opened > 0 do
      opened
    else
      prompts = for %{kind: "prompt", id: id} <- before, do: id

      Enum.min(prompts, fn -> nil end) ||
        before |> Enum.map(& &1.id) |> Enum.min(fn -> 0 end)
    end
  end

  @doc "The entry ids at which a task entered blocked and done (F-105)."
  @spec find_entered_statuses([%{entry_id: integer(), before: status(), after: status()}]) ::
          %{blocked_entry_ids: [integer()], done_entry_ids: [integer()]}
  def find_entered_statuses(steps) do
    %{blocked_entry_ids: entered(steps, "blocked"), done_entry_ids: entered(steps, "done")}
  end

  defp entered(steps, status) do
    for %{entry_id: id, before: before, after: ^status} <- steps, before != status, do: id
  end

  @doc """
  The before/after steps of one task's status entries in `(from, to]`, in
  id order. `replay.(through_entry_id, at)` returns the status from exactly
  the entries with an id up to `through_entry_id`, so entries sharing a
  millisecond cannot leak into each other.
  """
  @spec build_entered_status_steps(
          [map()],
          DateTime.t(),
          DateTime.t(),
          (integer(), DateTime.t() -> status())
        ) :: [%{entry_id: integer(), before: status(), after: status()}]
  def build_entered_status_steps(task_entries, from, to, replay) do
    for %{kind: "status", id: id, created_at: created_at} <- Enum.sort_by(task_entries, & &1.id),
        at = datetime(created_at),
        DateTime.after?(at, from) and not DateTime.after?(at, to) do
      %{entry_id: id, before: replay.(id - 1, at), after: replay.(id, at)}
    end
  end

  @doc "The zero thread-entry tallies of one task."
  @spec empty_entry_aggregate(integer()) :: map()
  def empty_entry_aggregate(task_id) do
    %{
      task_id: task_id,
      entries_total: 0,
      updates_count: 0,
      replies_count: 0,
      status_changes_count: 0,
      first_created_at: nil,
      last_created_at: nil,
      last_completed_at: nil,
      last_heartbeat_at: nil,
      call_total: 0,
      call_ok: 0,
      call_error: 0,
      call_running: 0,
      duration_sum_ms: 0,
      duration_count: 0,
      duration_max_ms: nil
    }
  end

  @doc "Tool-call statistics; average and maximum are nil when no duration was recorded."
  @spec tool_call_stats_from_aggregate(map()) :: map()
  def tool_call_stats_from_aggregate(agg) do
    timed? = agg.duration_count > 0

    %{
      total: agg.call_total,
      ok: agg.call_ok,
      error: agg.call_error,
      running: agg.call_running,
      total_duration_ms: agg.duration_sum_ms,
      avg_duration_ms: if(timed?, do: round(agg.duration_sum_ms / agg.duration_count)),
      max_duration_ms: if(timed?, do: agg.duration_max_ms)
    }
  end

  @doc "The latest instant the tallies record, no earlier than the task's `updated_at`."
  @spec last_activity_from_aggregate(String.t(), map()) :: String.t()
  def last_activity_from_aggregate(task_updated_at, agg) do
    [agg.last_created_at, agg.last_completed_at, agg.last_heartbeat_at]
    |> Enum.reduce(task_updated_at, fn
      nil, latest ->
        latest

      at, latest ->
        if DateTime.after?(datetime(at), datetime(latest)), do: at, else: latest
    end)
  end

  @doc """
  Call and error counts over `buckets` equal slices of the calls' active
  span. `has_data` is false without two distinct instants.
  """
  @spec sparkline_buckets([%{at: String.t(), is_error: boolean()}], pos_integer()) :: %{
          call_counts: [non_neg_integer()],
          error_counts: [non_neg_integer()],
          has_data: boolean()
        }
  def sparkline_buckets(calls, buckets) do
    timed = Enum.map(calls, &{DateTime.to_unix(datetime(&1.at), :millisecond), &1.is_error})

    {first, last} =
      timed |> Enum.map(&elem(&1, 0)) |> Enum.min_max(fn -> {0, 0} end)

    {placed, has_data} =
      if last > first do
        span = last - first

        {Enum.map(timed, fn {t, error?} ->
           {min(buckets - 1, trunc((t - first) / span * buckets)), error?}
         end), true}
      else
        {[], false}
      end

    %{
      call_counts: bucket_counts(Enum.map(placed, &elem(&1, 0)), buckets),
      error_counts: bucket_counts(for({index, true} <- placed, do: index), buckets),
      has_data: has_data
    }
  end

  defp bucket_counts(indexes, buckets) do
    counts = Enum.frequencies(indexes)
    for index <- 0..(buckets - 1)//1, do: Map.get(counts, index, 0)
  end

  @doc "The newest running tool call of a thread, or nil."
  @spec current_activity([map()]) ::
          %{
            entry_id: integer(),
            tool_name: String.t(),
            summary: String.t(),
            started_at: String.t(),
            last_heartbeat: String.t()
          }
          | nil
  def current_activity(entries) do
    running = for %{kind: "tool_call", tool_status: "running"} = entry <- entries, do: entry

    case Enum.max_by(running, & &1.id, fn -> nil end) do
      nil ->
        nil

      call ->
        %{
          entry_id: call.id,
          tool_name: call.tool_name || "tool",
          summary: truncate(call.call_summary || call.body),
          started_at: call.started_at || call.created_at,
          last_heartbeat: call.heartbeat_at || call.started_at || call.created_at
        }
    end
  end

  defp truncate(text) do
    case String.split_at(text, @summary_chars) do
      {_, ""} -> text
      {head, _} -> head <> "…"
    end
  end

  @doc """
  Liveness of a task with derived `status`. Only a running task has one:
  `"live"` while its running call's heartbeat is fresh, else by the age of
  its last activity `"quiet"`, `"feed-dark"`, or `"stalled"` past its SLA.
  """
  @spec liveness(
          %{:sla_limit_minutes => integer() | nil, optional(atom()) => any()},
          status(),
          String.t(),
          %{:last_heartbeat => String.t(), optional(atom()) => any()} | nil,
          DateTime.t()
        ) :: %{
          state: String.t(),
          age_minutes: non_neg_integer(),
          limit_minutes: integer(),
          feed_dark_after_minutes: pos_integer()
        }
  def liveness(task, status, last_activity_at, current, now) do
    limit = task.sla_limit_minutes || @global_sla_limit_minutes
    age_minutes = div(age_ms(now, last_activity_at), 60_000)

    state =
      cond do
        status != "running" -> "n/a"
        # An abandoned call falls through to the age states (F-23).
        current != nil and fresh?(now, current.last_heartbeat) -> "live"
        age_minutes <= @feed_dark_after_minutes -> "quiet"
        age_minutes <= limit -> "feed-dark"
        true -> "stalled"
      end

    %{
      state: state,
      age_minutes: age_minutes,
      limit_minutes: limit,
      feed_dark_after_minutes: @feed_dark_after_minutes
    }
  end

  defp age_ms(now, at), do: max(0, DateTime.diff(now, datetime(at), :millisecond))

  defp fresh?(now, at),
    do: DateTime.diff(now, datetime(at), :millisecond) <= @feed_dark_after_minutes * 60_000

  @doc """
  The call tree of a thread (entries in id order, waves in position
  order). A call sits under the wave named by the latest wave status entry
  before it, or under Pre-wave; within a group, calls group by session.
  """
  @spec call_groups([map()], [map()]) :: [
          %{
            key: String.t(),
            label: String.t(),
            sub: String.t(),
            sessions: [
              %{key: String.t(), label: String.t(), calls: [map()], errors: non_neg_integer()}
            ],
            total: non_neg_integer(),
            errors: non_neg_integer()
          }
        ]
  def call_groups(entries, waves) do
    {_current, placed} =
      Enum.reduce(entries, {"pre", []}, fn
        %{kind: "status", body: body}, {current, placed} ->
          {wave_boundary(body) || current, placed}

        %{kind: "tool_call"} = call, {current, placed} ->
          {current, [{current, call} | placed]}

        _entry, acc ->
          acc
      end)

    placed = Enum.reverse(placed)
    calls = Enum.group_by(placed, &elem(&1, 0), &elem(&1, 1))

    pre =
      if Map.has_key?(calls, "pre"),
        do: [call_group("pre", "Pre-wave", "Calls before the first wave status change", calls)],
        else: []

    listed =
      for wave <- waves do
        by_id = "wave-id-#{wave.id}"
        key = if Map.has_key?(calls, by_id), do: by_id, else: "wave-#{wave.position}"

        call_group(
          key,
          "Wave #{wave.position} — #{wave.title}",
          "Wave status: #{wave.status}",
          calls
        )
      end

    known = MapSet.new(["pre" | Enum.map(listed, & &1.key)])

    removed =
      for key <- placed |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
          not MapSet.member?(known, key) do
        label =
          case key do
            "wave-id-" <> id -> "Wave #" <> id
            "wave-" <> position -> "Wave " <> position
          end

        call_group(key, label, "Named by a status entry; no longer on the wave TODO", calls)
      end

    pre ++ listed ++ removed
  end

  # The wave id when the entry records one (F-45), else the position.
  defp wave_boundary(body) do
    with [position] <- Regex.run(~r/Wave\s+([0-9]+)\s+—/u, body, capture: :all_but_first) do
      case Regex.run(~r/\[#([0-9]+)\]/, body, capture: :all_but_first) do
        [id] -> "wave-id-#{String.to_integer(id)}"
        nil -> "wave-#{String.to_integer(position)}"
      end
    end
  end

  defp call_group(key, label, sub, calls_by_key) do
    calls = Map.get(calls_by_key, key, [])
    by_session = Enum.group_by(calls, & &1.session_id)

    sessions =
      for session <- calls |> Enum.map(& &1.session_id) |> Enum.uniq() do
        in_session = Map.fetch!(by_session, session)

        %{
          key: session || "__unattributed",
          label: if(session, do: "Session #{session}", else: "Unattributed session"),
          calls: in_session,
          errors: error_count(in_session)
        }
      end

    %{
      key: key,
      label: label,
      sub: sub,
      sessions: sessions,
      total: length(calls),
      errors: error_count(calls)
    }
  end

  defp error_count(calls), do: Enum.count(calls, &(&1.tool_status == "error"))

  # Rows were validated as ISO-8601 before they were stored.
  defp datetime(iso) do
    {:ok, at, _offset} = DateTime.from_iso8601(iso)
    at
  end

  defp plural(1), do: ""
  defp plural(_), do: "s"
end
