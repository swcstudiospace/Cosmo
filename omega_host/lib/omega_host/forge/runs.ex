defmodule OmegaHost.Forge.Runs do
  @moduledoc """
  The autoresearch run ledger for candidate iteration (design
  §5.3), generalised from Omp's autoresearch (census P-OMP-10).

  Inside the forge's `write`/`verify` stages, candidate versions of
  an artefact iterate: each run records
  `{run_id, artefact, candidate_ref, metric_name, metric_value,
  direction, verdict, commit_ref}`; a `keep` commits the candidate
  on the forge branch (here: the candidate's own git repo in the
  forge staging area — never the programme branch), a `discard`
  resets it. The statistics are code, as in Omp's: the best kept
  metric, and a MAD-based spread over kept runs with flagged runs
  excluded.

  The one deliberate departure from P-OMP-10, per the design: the
  model may *propose* a verdict with its metric reading
  (`proposed-keep` / `proposed-discard`), but nothing that leaves
  the forge rests on it — `verify`'s LAND requires the deterministic
  verifier's outcome (the Outcome Contract, §1.3.1 class 1). Inside
  the sandbox of the forge branch, proposed discards are fine (they
  cost nothing); promotion never rests on them.
  """

  @verdicts ~w(keep discard proposed-keep proposed-discard)

  def verdicts, do: @verdicts

  @doc "Build one run record (ids and timestamps filled here)."
  def new_run(attrs) do
    %{
      "run_id" =>
        "frun-" <>
          Integer.to_string(:os.system_time(:millisecond)) <>
          "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower)),
      "graph_id" => attrs["graph_id"],
      "artefact" => attrs["artefact"],
      "candidate_ref" => attrs["candidate_ref"],
      "metric_name" => attrs["metric_name"],
      "metric_value" => attrs["metric_value"],
      "direction" => attrs["direction"] || "higher",
      "verdict" => attrs["verdict"],
      "commit_ref" => attrs["commit_ref"],
      "flagged" => attrs["flagged"] || false,
      "recorded_at" => OmegaHost.Continuum.iso_now()
    }
  end

  @doc "Validate a run record against the ledger's closed shapes."
  def validate(run) do
    errors =
      []
      |> check(run["verdict"] in @verdicts, "verdict must be one of #{inspect(@verdicts)}")
      |> check(run["direction"] in ~w(higher lower), "direction must be higher|lower")
      |> check(is_number(run["metric_value"]), "metric_value must be a number")
      |> check(
        is_binary(run["metric_name"]) and run["metric_name"] != "",
        "metric_name is required"
      )
      |> check(
        is_binary(run["candidate_ref"]) and run["candidate_ref"] != "",
        "candidate_ref is required"
      )

    case errors do
      [] -> {:ok, run}
      _ -> {:error, errors}
    end
  end

  @doc "The kept, unflagged runs for one metric — the population the statistics read."
  def kept(runs, metric_name \\ nil) do
    runs
    |> Enum.filter(&(&1["verdict"] == "keep" and not &1["flagged"]))
    |> Enum.filter(&(is_nil(metric_name) or &1["metric_name"] == metric_name))
  end

  @doc """
  The best kept run for its metric (Omp's `findBestKeptMetric`):
  the maximum metric value when direction is `higher`, the minimum
  when `lower`. Flagged runs never win. Nil when nothing was kept.
  """
  def best_kept(runs, metric_name \\ nil) do
    case kept(runs, metric_name) do
      [] ->
        nil

      [first | _] = kept_runs ->
        if first["direction"] == "lower" do
          Enum.min_by(kept_runs, & &1["metric_value"])
        else
          Enum.max_by(kept_runs, & &1["metric_value"])
        end
    end
  end

  @doc "Median of a list of numbers (nil for the empty list)."
  def median([]), do: nil

  def median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1 do
      Enum.at(sorted, mid) * 1.0
    else
      (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
    end
  end

  @doc "Median absolute deviation — the run ledger's spread statistic (Omp's MAD)."
  def mad([]), do: nil

  def mad(values) do
    med = median(values)
    values |> Enum.map(&abs(&1 - med)) |> median()
  end

  @doc """
  A summary over a graph's run ledger: counts by verdict, the best
  kept run, and the MAD over kept metric values (the confidence
  reading: a tight MAD means the keep/discard line is measured, not
  vibes).
  """
  def summary(runs) do
    kept_runs = kept(runs)
    values = Enum.map(kept_runs, & &1["metric_value"])

    %{
      "runs" => length(runs),
      "kept" => length(kept_runs),
      "discarded" => Enum.count(runs, &(&1["verdict"] in ~w(discard proposed-discard))),
      "best_kept" => best_kept(runs),
      "kept_mad" => mad(values)
    }
  end

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: errors ++ [msg]
end
