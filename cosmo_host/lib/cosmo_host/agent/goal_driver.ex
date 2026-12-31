defmodule CosmoHost.Agent.GoalDriver do
  @moduledoc """
  The goal continuation driver (A-05): a goal bound to a session is a
  continuum node, and this module is its driver.

  `CosmoHost.Agent.Goals` already continues a goal session across turns
  (a judge verdict per completed turn, reminders and waits through the
  scheduler, goal state persisted in the scheduler store). What it did
  not have is the continuum shape the register specifies: the goal's
  lifecycle expressed in Graph Phase Continuum phases — proposed,
  active, gated, held, landed — with the session journal as the
  persistence of record.

  Every phase transition is a `goal_phase` record appended to the
  session's journal (the ledger is appended to, not rewritten). The
  goal's current phase is derived from those records by folding them
  through the continuum transition table, so a restart rebuilds the
  phase from the journal alone; nothing here keeps phase state of its
  own. The driver advances one phase per lifecycle event — there is no
  loop construct and no polling: `Goals` calls in at set, verdict and
  clear, and the record is written then.

  The transition table is the continuum's, whole:

  | From     | Event        | To       |
  | -------- | ------------ | -------- |
  | (none)   | propose      | proposed |
  | proposed | activate     | active   |
  | active   | gate         | gated    |
  | gated    | gate_approve | active   |
  | gated    | gate_reject  | held     |
  | active   | land         | landed   |
  | active   | hold         | held     |
  | gated    | hold         | held     |
  | held     | resume       | the phase it was held from |
  | held     | repropose    | proposed |

  No other transition exists; a refused transition appends nothing.

  Gates stay owner questions, never self-approved: the `needs_user`
  verdict moves the goal to `gated` with the verdict's reason as the
  gate question, and `record/4` refuses the `gate_approve` and
  `gate_reject` events outright — the transition table keeps them so a
  gate answer recorded by an operator surface still folds, but this
  driver never writes one. Answering a gate is the operator's act,
  taken up outside the driver, never by the driver itself. `land`
  likewise refuses to fire without evidence: the
  landing record carries the judge's verdict and turn as its evidence
  reference into the journal.

  A goal re-set under a new epoch starts a new node incarnation: the
  fold restarts at that epoch's first record, and the earlier epoch's
  records stay in the journal as its history.
  """

  alias CosmoHost.Agent.Journal

  @kind "goal_phase"

  @phases ["proposed", "active", "gated", "held", "landed"]

  # ------------------------------------------------------------------
  # The transition table (pure)

  @doc "The continuum phases a goal node can stand in."
  @spec phases() :: [String.t()]
  def phases, do: @phases

  @doc """
  One transition of the table. `state` is the fold state
  (`%{"phase" => _, "held_from" => _, "epoch" => _}` or `nil` before
  the first record). Returns `{:ok, state}` or `:refused`.
  `land` without evidence is refused, as the continuum requires.
  """
  @spec transition(map() | nil, String.t(), map()) :: {:ok, map()} | :refused
  def transition(state, event, record \\ %{})

  def transition(nil, "propose", _record),
    do: {:ok, %{"phase" => "proposed", "held_from" => nil}}

  def transition(%{"phase" => "proposed"}, "activate", _record),
    do: {:ok, %{"phase" => "active", "held_from" => nil}}

  def transition(%{"phase" => "active"}, "gate", _record),
    do: {:ok, %{"phase" => "gated", "held_from" => nil}}

  def transition(%{"phase" => "gated"}, "gate_approve", _record),
    do: {:ok, %{"phase" => "active", "held_from" => nil}}

  def transition(%{"phase" => "gated"}, "gate_reject", _record),
    do: {:ok, %{"phase" => "held", "held_from" => "gated"}}

  def transition(%{"phase" => "active"}, "land", %{"evidence" => evidence})
      when is_binary(evidence) and evidence != "",
      do: {:ok, %{"phase" => "landed", "held_from" => nil}}

  def transition(%{"phase" => from}, "hold", _record) when from in ["active", "gated"],
    do: {:ok, %{"phase" => "held", "held_from" => from}}

  def transition(%{"phase" => "held", "held_from" => from}, "resume", _record)
      when from in ["active", "gated"],
      do: {:ok, %{"phase" => from, "held_from" => nil}}

  def transition(%{"phase" => "held"}, "repropose", _record),
    do: {:ok, %{"phase" => "proposed", "held_from" => nil}}

  def transition(_state, _event, _record), do: :refused

  # ------------------------------------------------------------------
  # Derivation from journal records (pure)

  @doc "The `goal_phase` records among `records`, in journal order."
  @spec records([map()]) :: [map()]
  def records(records), do: Enum.filter(records, &(&1["kind"] == @kind))

  @doc """
  The goal's fold state derived from journal `records`: the latest
  epoch's transitions folded through the table. A record whose
  transition the table refuses is skipped (it cannot have been written
  by `record/4`, and a foreign one must not move the node). An epoch
  change restarts the fold only at the new epoch's `propose` record;
  a foreign record of another epoch is skipped, never a reset — the
  standing node is kept. Returns `nil` when the journal carries no
  goal records.
  """
  @spec phase_of([map()]) :: map() | nil
  def phase_of(records) do
    records
    |> records()
    |> Enum.reduce(nil, fn record, state ->
      cond do
        state == nil ->
          fold(state, record)

        record["epoch"] == state["epoch"] ->
          fold(state, record)

        record["event"] == "propose" ->
          fold(nil, record)

        true ->
          state
      end
    end)
  end

  defp fold(state, record) do
    case transition(state, record["event"], record) do
      {:ok, next} -> Map.put(next, "epoch", record["epoch"])
      :refused -> state
    end
  end

  # ------------------------------------------------------------------
  # Recording transitions in the journal

  @doc """
  The record one transition appends. `from` is the phase the node
  stood in (`nil` for `propose`).
  """
  @spec entry(String.t() | nil, String.t(), String.t(), keyword()) :: map()
  def entry(epoch, event, from, opts \\ []) do
    %{
      "kind" => @kind,
      "epoch" => epoch,
      "event" => event,
      "from" => from,
      "reason" => Keyword.get(opts, :reason),
      "evidence" => Keyword.get(opts, :evidence)
    }
  end

  @doc """
  Append one transition to the session's journal. The node's current
  fold is read from the journal first; a transition the table refuses
  appends nothing and returns `{:error, :refused}`. The gate answers
  (`gate_approve`, `gate_reject`) are the operator's alone and are
  refused here with `{:error, :gate_answers_are_the_operators}`.
  """
  @spec record(String.t(), String.t(), keyword(), module()) ::
          {:ok, map()} | {:error, term()}
  def record(session_id, event, opts \\ [], journal \\ Journal.default())

  def record(_session_id, event, _opts, _journal)
      when event in ["gate_approve", "gate_reject"],
      do: {:error, :gate_answers_are_the_operators}

  def record(session_id, event, opts, journal) do
    epoch = Keyword.get(opts, :epoch)

    with {:ok, existing} <- journal.load(session_id) do
      state = phase_of(existing)

      cond do
        state != nil and epoch != nil and state["epoch"] != epoch and event != "propose" ->
          {:error, :stale_epoch}

        true ->
          # A propose under a new epoch starts a new incarnation: the
          # transition is tried from no node, as in the fold.
          effective =
            if state != nil and epoch != nil and state["epoch"] != epoch,
              do: nil,
              else: state

          case transition(effective, event, %{"evidence" => Keyword.get(opts, :evidence)}) do
            {:ok, next} ->
              record =
                entry(
                  epoch || (state && state["epoch"]),
                  event,
                  effective && effective["phase"],
                  opts
                )

              record = Map.put(record, "to", next["phase"])

              case append(journal, session_id, [record], existing) do
                :ok -> {:ok, record}
                {:error, _} = error -> error
              end

            :refused ->
              {:error, :refused}
          end
      end
    end
  end

  @doc """
  A goal was bound under `epoch`: propose the node, then activate it.
  A held node re-bound under the same epoch is reproposed first, per
  the table; a bind under a new epoch proposes a new incarnation.
  Best-effort by design — the caller (`Goals`) keeps the goal either
  way; a failure is logged, never raised.
  """
  @spec bound(String.t(), String.t(), module()) :: :ok | {:error, term()}
  def bound(session_id, epoch, journal \\ Journal.default()) do
    with {:ok, existing} <- journal.load(session_id) do
      case phase_of(existing) do
        %{"phase" => "active", "epoch" => ^epoch} ->
          :ok

        %{"phase" => "proposed", "epoch" => ^epoch} ->
          with {:ok, _} <- record(session_id, "activate", [epoch: epoch], journal),
               do: :ok

        %{"phase" => "held", "epoch" => ^epoch} ->
          with {:ok, _} <- record(session_id, "repropose", [epoch: epoch], journal),
               {:ok, _} <- record(session_id, "activate", [epoch: epoch], journal),
               do: :ok

        _ ->
          with {:ok, _} <- record(session_id, "propose", [epoch: epoch], journal),
               {:ok, _} <- record(session_id, "activate", [epoch: epoch], journal),
               do: :ok
      end
    end
  end

  @doc "The session goal's current phase, read from its journal."
  @spec phase(String.t(), module()) :: {:ok, map()} | {:error, term()}
  def phase(session_id, journal \\ Journal.default()) do
    with {:ok, existing} <- journal.load(session_id) do
      case phase_of(existing) do
        nil -> {:error, :no_goal}
        state -> {:ok, state}
      end
    end
  end

  @doc "The session goal's phase history: its `goal_phase` records."
  @spec history(String.t(), module()) :: {:ok, [map()]} | {:error, term()}
  def history(session_id, journal \\ Journal.default()) do
    with {:ok, existing} <- journal.load(session_id), do: {:ok, records(existing)}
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
