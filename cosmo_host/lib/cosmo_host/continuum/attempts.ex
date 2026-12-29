defmodule CosmoHost.Continuum.Attempts do
  @moduledoc """
  The attempt budget with failure fingerprinting (continuum
  edge-case fixes W2, EC-2): the mechanic that stops a step from
  spinning.

  The census specimen was a reply-drain step retried 11,382 times
  against a target that no longer existed: nothing in the continuum
  counted attempts, so nothing noticed. This module is the counter.

    * Every failed attempt of a step against a node is recorded as
      a ledger receipt (`Ledger.record_attempt/5`, tool
      `continuum.attempts`): `(node, step, fingerprint, attempt n)`.
    * The **fingerprint keys on step + error, never step alone**:
      `fingerprint/2` is the SHA-256 of `step <> <<0>> <> error`
      with the error whitespace-collapsed and downcased, truncated
      to 16 hex chars — byte-identical to the Muse-side core's
      fingerprint (`agent-tasks-sync/continuum.py`, W4), so the
      same failure names the same fingerprint in every layer.
    * Identical fingerprint at the budget (default
      #{25}, the value the 2026-12-30 reply-drain patch proved;
      config `:continuum_attempt_budget`, or `opts[:budget]`)
      **forces a HOLD** through the Driver with the fingerprint in
      the recorded reason. From `proposed` the close verb is STOP
      (HOLD is not a legal step out of proposed); both land in
      `held` with the same reason.
    * A budget hold returns **only via REPROPOSE with a changed
      approach** — existing doctrine as mechanism: the Driver
      refuses RESUME on a budget-held node (`budget_hold?/1` is the
      test), and the attempt counters are ledger history that is
      never cleared, so a "changed approach" that reproduces the
      identical fingerprint re-holds on its next failure. A changed
      error is a changed fingerprint with its own count —
      legitimate retries with different failures are never held by
      an unrelated failure's history.
    * **Sticky terminal (EC-10 interlock):** recording an attempt
      against a `held` or `landed` node is a no-op —
      `{:skipped, state}`, nothing written, nothing incremented.
      A drain or reconcile that keeps meeting a held node cannot
      move its counters; that is what "the hold holds" means here.

  `run/4` is the step-executor surface: it refuses to run the step
  at all on a terminal node, runs it otherwise, and records each
  `{:error, error}` outcome. The Driver also records an attempt for
  every transition step that fails at the mirror
  (`{:mirror_failed, _, _}` — the step was attempted, the node did
  not move), best-effort exactly like refusal recording: an attempt
  record that cannot be written is logged, never allowed to change
  the step's own result.
  """

  require Logger

  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}

  @default_budget 25
  @terminal_phases ["held", "landed"]
  @budget_reason_prefix "attempt budget exhausted"

  @doc "The default attempt budget (identical failures of one step) before a forced HOLD."
  @spec default_budget() :: pos_integer()
  def default_budget do
    case Application.get_env(:cosmo_host, :continuum_attempt_budget, @default_budget) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_budget
    end
  end

  @doc """
  The failure fingerprint of a step: SHA-256 over
  `step <> <<0>> <> normalised_error`, lowercase hex, first 16
  chars. The error is whitespace-collapsed and downcased first, so
  the same failure phrased with different spacing or case is the
  same fingerprint, while a different error — or the same error on
  a different step — is a different one.
  """
  @spec fingerprint(String.t(), term()) :: String.t()
  def fingerprint(step, error) do
    norm = error |> error_string() |> String.split() |> Enum.join(" ") |> String.downcase()

    :crypto.hash(:sha256, to_string(step) <> <<0>> <> norm)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "The recorded reason of a budget hold: it carries the fingerprint, per EC-2."
  @spec budget_reason(String.t(), String.t(), pos_integer()) :: String.t()
  def budget_reason(step, fingerprint, n) do
    "#{@budget_reason_prefix}: step '#{step}' failed #{n} times with identical " <>
      "fingerprint #{fingerprint} (step+error) — HOLD per EC-2; return only via " <>
      "REPROPOSE with a changed approach"
  end

  @doc """
  True iff the machine stands in a budget hold: `held` with a
  budget reason recorded. The Driver refuses RESUME on such a node;
  REPROPOSE is the only way back.
  """
  @spec budget_hold?(Machine.t()) :: boolean()
  def budget_hold?(machine) do
    Machine.state(machine) == "held" and
      String.starts_with?(Machine.context(machine)["holdReason"] || "", @budget_reason_prefix)
  end

  @doc "How many attempts of `(step, error)` are recorded against the node."
  @spec count(String.t(), String.t(), term(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def count(node_id, step, error, opts \\ []) do
    count_fun = Keyword.get(opts, :count, &Ledger.count_attempts/2)
    count_fun.(node_id, fingerprint(step, error))
  end

  @doc """
  Record one failed attempt of `step` against `node_id`.

  Returns:

    * `{:skipped, state}` — the node is `held` or `landed`:
      sticky terminal, nothing written, nothing incremented;
    * `{:ok, n, fingerprint}` — recorded, below budget;
    * `{:budget_exhausted, fingerprint, n, hold_result}` — this
      attempt reached the budget and the forced HOLD (or STOP, from
      `proposed`) was driven through the Driver; `hold_result` is
      the Driver's own result for that close;
    * `{:error, reason}` — the node's state or the ledger could
      not be read/written; nothing was decided on absence.

  Seams (the house pattern): `opts[:read]`, `opts[:count]`,
  `opts[:record]`, `opts[:transition]`, `opts[:budget]`.
  """
  @spec record(String.t(), String.t(), term(), keyword()) ::
          {:ok, pos_integer(), String.t()}
          | {:skipped, String.t()}
          | {:budget_exhausted, String.t(), pos_integer(), term()}
          | {:error, term()}
  def record(node_id, step, error, opts \\ []) do
    case read_machine(node_id, opts) do
      {:ok, machine} ->
        state = Machine.state(machine)

        if state in @terminal_phases do
          {:skipped, state}
        else
          record_counted(node_id, state, step, error, opts)
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Run one step against a node under the budget.

  A `held`/`landed` node is never touched: `{:skipped, state}`
  and `fun` does not run — a drain meeting a held node leaves it,
  and its counters, exactly as they stand. Otherwise `fun.()` runs:
  its result passes through, except `{:error, error}`, which is
  recorded as an attempt and returns the original error — or
  `{:budget_exhausted, fingerprint, n, hold_result}` when that
  attempt reached the budget and forced the HOLD (the hold result
  rides along, so the caller can see whether the close landed). A
  failure to *record* an attempt is logged and never masks the
  step's own error.
  """
  @spec run(String.t(), String.t(), (-> term()), keyword()) :: term()
  def run(node_id, step, fun, opts \\ []) when is_function(fun, 0) do
    case read_machine(node_id, opts) do
      {:ok, machine} ->
        state = Machine.state(machine)

        if state in @terminal_phases do
          {:skipped, state}
        else
          case fun.() do
            {:error, error} ->
              case record(node_id, step, error, opts) do
                {:ok, _n, _fp} ->
                  {:error, error}

                {:budget_exhausted, fp, n, hold} ->
                  # The hold result rides along: a caller told the
                  # budget is exhausted must also learn whether the
                  # forced HOLD actually landed, or was itself
                  # refused/failed (review F-12 on PR #423).
                  {:budget_exhausted, fp, n, hold}

                {:skipped, state} ->
                  # The node turned terminal while the step ran
                  # (review F-24 on PR #423): the step's own error
                  # is the result — the skip is the recorder's
                  # outcome, logged here, never a replacement for
                  # the failure the caller must see.
                  Logger.warning(
                    "continuum attempts: #{step} failed on #{node_id} as it " <>
                      "turned #{state}; the attempt was not counted (EC-2)"
                  )

                  {:error, error}

                {:error, record_error} ->
                  Logger.warning(
                    "continuum attempts: recording a failed #{step} attempt on " <>
                      "#{node_id} failed: #{inspect(record_error)}"
                  )

                  {:error, error}
              end

            other ->
              other
          end
        end

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------

  defp record_counted(node_id, state, step, error, opts) do
    fp = fingerprint(step, error)
    count_fun = Keyword.get(opts, :count, &Ledger.count_attempts/2)
    record_fun = Keyword.get(opts, :record, &Ledger.record_attempt/5)
    budget = Keyword.get(opts, :budget, default_budget())

    with {:ok, already} <- count_fun.(node_id, fp),
         n = already + 1,
         :ok <- record_fun.(node_id, step, fp, error_string(error), n) do
      if n >= budget do
        {:budget_exhausted, fp, n, force_hold(node_id, state, step, fp, n, opts)}
      else
        {:ok, n, fp}
      end
    end
  end

  # The forced close goes through the Driver, so the hold is a
  # recorded transition with the fingerprint in its reason — never
  # a state written behind the machine's back. HOLD is the verb
  # from every live phase except `proposed`, where STOP is the
  # close the machine accepts; both land in `held`.
  #
  # The close is driven with `attempts: false`: if the close itself
  # fails at the mirror, the Driver must NOT record an attempt for
  # it — that recording is what brought us here, and re-entering it
  # from inside the forced close would recurse on a persistent
  # mirror failure until the caller died (review F-1/F-8 on
  # PR #423). A failed forced close is returned to the caller as
  # the hold result, loud and final for this attempt.
  defp force_hold(node_id, state, step, fp, n, opts) do
    verb = if state == "proposed", do: "STOP", else: "HOLD"
    event = %{"type" => verb, "reason" => budget_reason(step, fp, n)}
    transition = Keyword.get(opts, :transition, &Driver.transition/3)
    transition.(node_id, event, Keyword.put(opts, :attempts, false))
  end

  # The node's current machine: the live process when there is one
  # to ask (the step executor's usual case — it is already driving
  # the node), else the persisted snapshot, the projection every
  # surface reads. An unreadable node is an error, never a guess.
  defp read_machine(node_id, opts) do
    case Keyword.get(opts, :read) do
      nil ->
        case Node.read(node_id) do
          {:ok, _machine} = ok ->
            ok

          {:error, _} ->
            if Ledger.enabled?() do
              case Ledger.fetch_snapshot(node_id) do
                {:ok, snapshot} -> {:ok, Machine.from_persisted_snapshot(snapshot)}
                :none -> Node.read(node_id)
                {:error, _} = error -> error
              end
            else
              Node.read(node_id)
            end
        end

      read ->
        read.(node_id)
    end
  end

  defp error_string(error) when is_binary(error), do: error
  defp error_string(error), do: inspect(error)
end
