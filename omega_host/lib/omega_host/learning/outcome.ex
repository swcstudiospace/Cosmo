defmodule OmegaHost.Learning.Outcome do
  @moduledoc """
  The Outcome Contract (Learning Continuum design §1.3) — the typed,
  scored, evidence-cited judgement the census found missing
  everywhere. This module is the contract's pure core: the closed
  vocabularies, the derived score, the scorer authority order, and
  the predicates every guard in the estate consults.

  Authority order (highest first): `verifier > gate > downstream >
  self`. The rule the whole design turns on, stated once and
  enforced here: **a `self` outcome is stored, but it can never
  satisfy a guard, promote an artefact, or retire one** — the model
  proposes; deterministic evidence disposes (the census's
  autoresearch correction, P-OMP-10).

  Score is derived from the verdict, never free-entered:
  `pass = 1.0`, `partial = 0.5`, `fail = 0.0`; `refused` and
  `unverifiable` carry `score = nil` and are excluded from every
  aggregate — a refusal is a gate event, not a quality signal, and
  an unverifiable outcome is a debt, not a zero.
  """

  @verdicts ~w(pass partial fail refused unverifiable)
  @scorer_kinds ~w(verifier gate downstream self)
  @authority %{"verifier" => 0, "gate" => 1, "downstream" => 2, "self" => 3}
  @guard_scorers ~w(verifier gate)

  def verdicts, do: @verdicts
  def scorer_kinds, do: @scorer_kinds
  def authority_rank(kind), do: Map.fetch!(@authority, kind)

  @doc "The derived score for a verdict (nil for refused/unverifiable)."
  def score_for("pass"), do: 1.0
  def score_for("partial"), do: 0.5
  def score_for("fail"), do: 0.0
  def score_for(verdict) when verdict in ["refused", "unverifiable"], do: nil

  @doc "True when the outcome carries a usable quality signal."
  def scored?(outcome), do: not is_nil(score_for(outcome["verdict"]))

  @doc """
  Validate raw outcome attributes against the closed contract.
  Returns `{:ok, attrs}` with the derived score filled in, or
  `{:error, [reasons]}`. An outcome must cite at least one evidence
  ref (the resolution check itself lives in the writer — an outcome
  whose refs do not resolve is written as `unverifiable`, §1.3.2).
  """
  def validate(attrs) do
    errors =
      []
      |> check(attrs["verdict"] in @verdicts, "verdict must be one of #{inspect(@verdicts)}")
      |> check(
        attrs["scorer_kind"] in @scorer_kinds,
        "scorer_kind must be one of #{inspect(@scorer_kinds)}"
      )
      |> check(
        is_binary(attrs["scorer_id"]) and attrs["scorer_id"] != "",
        "scorer_id is required"
      )
      |> check(
        is_binary(attrs["episode_id"]) and attrs["episode_id"] != "",
        "episode_id is required"
      )
      |> check(
        is_list(attrs["evidence_refs"]) and attrs["evidence_refs"] != [],
        "evidence_refs must cite at least one ref"
      )

    case errors do
      [] -> {:ok, Map.put(attrs, "score", score_for(attrs["verdict"]))}
      _ -> {:error, errors}
    end
  end

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: errors ++ [msg]

  @doc """
  The episode's *effective* outcome (§1.3.1): the highest-authority,
  non-superseded outcome. An outcome is superseded when another
  outcome's `supersedes` names it. Ties break toward the latest
  `scored_at`.
  """
  def effective_outcome([]), do: nil

  def effective_outcome(outcomes) do
    superseded_ids =
      outcomes
      |> Enum.map(& &1["supersedes"])
      |> Enum.reject(&(&1 in [nil, ""]))
      |> MapSet.new()

    live = Enum.reject(outcomes, &MapSet.member?(superseded_ids, &1["outcome_id"]))

    case live do
      [] ->
        nil

      _ ->
        best_rank = live |> Enum.map(&authority_rank(&1["scorer_kind"])) |> Enum.min()

        live
        |> Enum.filter(&(authority_rank(&1["scorer_kind"]) == best_rank))
        |> Enum.max_by(&(&1["scored_at"] || ""), fn -> nil end)
    end
  end

  @doc """
  The A-1 guard predicate (design §1.4): an outcome satisfies an
  outcome-typed LAND guard only when its verdict is `pass` AND its
  scorer is `verifier` or `gate`. A `self` pass never satisfies it;
  neither does a `partial`, however scored.
  """
  def satisfies_land_guard?(outcome) do
    outcome["verdict"] == "pass" and outcome["scorer_kind"] in @guard_scorers
  end

  @doc "Promotion of a forged artefact rests on the same authority rule as the LAND guard."
  def can_promote?(outcome), do: satisfies_land_guard?(outcome)

  @doc "Retirement likewise: a `self` outcome can never retire an artefact."
  def can_retire?(outcome), do: satisfies_land_guard?(outcome)

  @doc "True when this outcome's scorer class is `self` — permitted, never sufficient."
  def self_scored?(outcome), do: outcome["scorer_kind"] == "self"
end
