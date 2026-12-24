defmodule CosmoHost.Board.Logic do
  @moduledoc """
  Pure board read-model logic: the status-derivation subset of the
  console's `server/src/logic.ts` (console migration T1). The patterns
  spell out the JavaScript semantics: ASCII digits and word characters,
  `.` stops at any line terminator, and `$` means end of body.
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

  defp plural(1), do: ""
  defp plural(_), do: "s"
end
