defmodule CosmoHost.Agent.Tools.Superpose.Cycle do
  @moduledoc """
  The kernel deliberation cycle, driven (50 logic upgrades, L-17).

  Until this module, `CosmoHost.Native.cycle_new/0` and
  `cycle_step/2` — the Rust kernel twin of this tool's deliberation
  machine (observe → reflect → collapse → emit → archive, with the
  0.92 Truth floor and the absolute Power veto held in the kernel,
  CE §5.1) — had **no Elixir caller outside `native.ex` itself**:
  the machine existed, was conformance-tested in isolation, and
  participated in nothing.

  This module is the caller. On every fresh `superpose` verdict
  with agreed scores, the tool drives one full cycle from the
  judge's own readings:

    * `{:open, %{branches: n}}` for the answered candidates
      (kernel branches are 0-based positions in candidate order;
      the tool's candidate numbers are kept in the trace);
    * one `{:score, …}` per answered candidate — the judge's
      0–100 grain converted to the kernel's 0–1000 grain (×10, so
      the judge's 92 floor is the kernel's 920), Power veto
      carried as the flag it is;
    * the collapse step the tool's own decision names: an
      explicit gate-owner choice goes through
      `{:collapse_choice, …}` (SOUL collapse condition 1), a
      sole-above-floor winner through `:collapse_surge` (the
      kernel picks among its live branches — the pick must be
      the tool's winner);
    * `:emit` and `:archive` behind a taken collapse.

  The kernel takes exactly the tool's own candidate bounds: an
  open with fewer than 3 or more than 9 branches is refused
  (measured against the NIF). Fewer than 3 *answered* branches —
  candidates failed before judging — and the cycle cannot open:
  the trace then records `opened: false` and the deliberation
  stands on the tool's own law; the twin was not driven, and the
  trace never dresses that up as agreement or disagreement.

  ## What the trace is — and is not

  The trace is **recorded, and disagreements are named**: it
  rides the run record (`kernel_cycle`, beside the L-12 archive)
  and one line of the tool's report. Following the Archive
  module's discipline — best-effort, never silent — a kernel
  divergence does not override the tool's SOUL-law result in
  this wiring; it is stated in the record and the report as a
  divergence between the two implementations of the same law,
  which is exactly the class of fact the twin exists to catch.
  Known seams where the two readings genuinely differ, expected
  to surface here rather than be smoothed:

    * the judge's `veto=yes` can veto a branch whose Truth is
      at or above the floor; the kernel score event carries no
      such flag, so the kernel may hold that branch live;
    * the floor boundary: the tool requires Truth **above** 92,
      the kernel refuses a collapse at 919/1000 — a judge Truth
      of exactly 92 (920) sits on the seam between the two
      readings;
    * an explicit gate-owner choice of a below-floor branch:
      SOUL.md's collapse condition 1 lets the owner's choice
      collapse any non-Power-vetoed branch, while the kernel's
      `collapse_choice` refuses a branch under its floor. The
      trace names every such case a divergence — the twin and
      the written law genuinely differ there, and the wiring
      exists to surface exactly that class of fact, not to
      settle it (the A5 collapse-law Decision is the owner's);
    * the surge standing condition: the kernel's
      `:collapse_surge` refuses a branch whose Beauty and Power
      are both low (measured at the NIF: refused at
      800 + 800, accepted at 900 + 900 and at 1000 + 800 — a
      combined Beauty+Power standing bar), while the tool's
      `decide/3` collapses a sole-above-floor winner on Truth
      alone. A low-Beauty/Power sole winner therefore traces
      as a named surge divergence.

  A cycle that cannot be driven at all (the NIF refusing a
  step this module constructed) is returned as an `:error`
  trace — data, never a raise into the tool.
  """

  alias CosmoHost.Native

  @grain 10

  @doc """
  Drive one kernel cycle for a fresh verdict.

  `decision` is the tool's own `decide/3` result, `answered` the
  candidates that answered (maps with `:n`), `scores` the agreed
  judge readings keyed by candidate number. Returns the trace
  map (JSON-safe; stored on the run record):

    * `:stages` — the kernel stages traversed, in order;
    * `:branches` — how many answered branches the cycle was
      opened with;
    * `:opened` — false when the kernel refused the open
      (answered branches outside its 3..9 bounds);
    * `:chosen` — the candidate number the kernel collapsed to,
      or nil;
    * `:deadlocked` — the kernel's deadlock flag after scoring;
    * `:agreement` — `"agrees"`, `"diverges"` or
      `"not_applicable"` (no collapse was the tool's outcome, or
      the cycle never opened — the kernel was not asked);
    * `:divergence` — nil, or the named disagreement;
    * `:unscored` — answered candidates with no agreed score
      (the kernel was never told their scores; they cannot
      collapse kernel-side).
  """
  @spec trace(tuple(), [map()], map()) :: map()
  def trace(decision, answered, scores) do
    ordered = Enum.sort_by(answered, & &1.n)
    index = Map.new(Enum.with_index(ordered), fn {cand, i} -> {cand.n, i} end)
    by_index = Map.new(Enum.with_index(ordered), fn {cand, i} -> {i, cand.n} end)

    unscored =
      ordered
      |> Enum.filter(fn cand -> is_nil(scores[cand.n]) end)
      |> Enum.map(& &1.n)

    cycle = Native.cycle_new()
    # cycle_new/0's documented start: a fresh cycle is in `observe`.
    {cycle, stages, open_step} =
      run_step(cycle, ["observe"], {:open, %{branches: length(ordered)}})

    if open_step.accepted do
      drive_open_cycle(cycle, stages, decision, ordered, index, by_index, scores, unscored)
    else
      %{
        stages: stages,
        branches: length(ordered),
        opened: false,
        chosen: nil,
        deadlocked: false,
        agreement: "not_applicable",
        divergence: nil,
        unscored: unscored
      }
    end
  rescue
    e -> %{error: "kernel cycle could not be driven: #{inspect(e.__struct__)}"}
  end

  defp drive_open_cycle(cycle, stages, decision, ordered, index, by_index, scores, unscored) do
    {cycle, stages, deadlocked} =
      Enum.reduce(ordered, {cycle, stages, false}, fn cand, {cyc, stgs, dl} ->
        case scores[cand.n] do
          nil ->
            {cyc, stgs, dl}

          s ->
            event =
              {:score,
               %{
                 branch: index[cand.n],
                 truth: s.truth * @grain,
                 beauty: s.beauty * @grain,
                 power: s.power * @grain,
                 power_veto: s.power_veto
               }}

            {cyc, stgs, step} = run_step(cyc, stgs, event)
            {cyc, stgs, step.deadlocked}
        end
      end)

    base = %{
      stages: stages,
      branches: length(ordered),
      opened: true,
      chosen: nil,
      deadlocked: deadlocked,
      agreement: "not_applicable",
      divergence: nil,
      unscored: unscored
    }

    collapse(cycle, stages, decision, index, by_index, base)
  end

  # ------------------------------------------------------------------
  # Collapse + emit + archive, per the tool's own decision

  defp collapse(cycle, stages, {:winner, cand, :explicit_choice}, index, _by_index, base) do
    {cycle, stages, step} =
      run_step(cycle, stages, {:collapse_choice, %{branch: index[cand.n]}})

    if step.accepted and step.chosen == index[cand.n] do
      finish_collapse(cycle, stages, %{base | chosen: cand.n, agreement: "agrees"})
    else
      %{
        base
        | agreement: "diverges",
          divergence:
            "kernel refused the explicit choice of candidate #{cand.n} " <>
              "(stage #{step.stage}, chosen #{inspect(step.chosen)})"
      }
    end
  end

  defp collapse(cycle, stages, {:winner, cand, :sole_above_floor}, _index, by_index, base) do
    {cycle, stages, step} = run_step(cycle, stages, :collapse_surge)

    cond do
      step.accepted and by_index[step.chosen] == cand.n ->
        finish_collapse(cycle, stages, %{base | chosen: cand.n, agreement: "agrees"})

      step.accepted ->
        %{
          base
          | chosen: by_index[step.chosen],
            agreement: "diverges",
            divergence:
              "kernel surge collapsed to candidate #{by_index[step.chosen]}, " <>
                "the tool's sole-above-floor winner was candidate #{cand.n}"
        }

      true ->
        %{
          base
          | agreement: "diverges",
            divergence:
              "kernel surge refused (stage #{step.stage}); the tool's winner was candidate #{cand.n}"
        }
    end
  end

  defp collapse(_cycle, _stages, {:all_vetoed, _power?}, _index, _by_index, base) do
    if base.deadlocked do
      %{base | agreement: "agrees"}
    else
      %{
        base
        | agreement: "diverges",
          divergence:
            "the tool found every branch vetoed; the kernel did not deadlock " <>
              "(a judge veto above the floor, or an unscored branch, can account for it)"
      }
    end
  end

  defp collapse(_cycle, _stages, _decision, _index, _by_index, base), do: base

  defp finish_collapse(cycle, stages, base) do
    {cycle, stages, emit_step} = run_step(cycle, stages, :emit)
    {_cycle, stages, archive_step} = run_step(cycle, stages, :archive)

    if emit_step.accepted and archive_step.accepted do
      %{base | stages: stages}
    else
      %{
        base
        | stages: stages,
          agreement: "diverges",
          divergence:
            "kernel collapse taken but emit/archive refused " <>
              "(emit accepted: #{emit_step.accepted}, archive accepted: #{archive_step.accepted})"
      }
    end
  end

  # ------------------------------------------------------------------
  # One kernel step, collecting the stage path. cycle_step never
  # mutates the cycle it is given; a refused step returns the same
  # stage, which is recorded once.

  defp run_step(cycle, stages, event) do
    {accepted, cycle, stage, chosen, deadlocked} = Native.cycle_step(cycle, event)

    stages =
      if stage in stages, do: stages, else: stages ++ [stage]

    {cycle, stages, %{accepted: accepted, stage: stage, chosen: chosen, deadlocked: deadlocked}}
  end

  # ------------------------------------------------------------------
  # The report line

  @doc """
  The one-line account of a trace for the tool's report, or ""
  when there is no trace (no agreed scores — nothing was driven).
  """
  @spec line(map() | nil) :: String.t()
  def line(nil), do: ""

  def line(%{error: error}), do: "\n\nkernel cycle: " <> error

  def line(%{opened: false, branches: branches}) do
    "\n\nkernel cycle: not opened — #{branches} answered branch(es) is outside " <>
      "the kernel's 3..9; the twin was not driven and the deliberation stands " <>
      "on the tool's own law"
  end

  def line(trace) do
    chosen =
      case trace.chosen do
        nil -> "no collapse"
        n -> "chose candidate #{n}"
      end

    deadlock = if trace.deadlocked, do: "; deadlocked", else: ""

    divergence =
      case trace.divergence do
        nil -> ""
        text -> "; divergence: " <> text
      end

    "\n\nkernel cycle: " <>
      Enum.join(trace.stages, " → ") <>
      "; " <> chosen <> deadlock <> "; agreement: " <> trace.agreement <> divergence
  end
end
