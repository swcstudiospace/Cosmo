defmodule CosmoHost.Learning.Efficacy do
  @moduledoc """
  Efficacy records (Learning Continuum design §2): one Beta-Bernoulli
  record per `(artefact_kind, artefact_id, version)`, generalised
  from Substrate's recall bandit (census P-ES-12).

  Rules, exactly as designed:

    * prior `alpha = beta = 1` (uniform) at first sight of a version;
    * **primary credit** — the artefact an outcome is *about* — takes
      the full graded reward; **supporting credit** — artefacts
      invoked along the way — takes a fractional share, factor 0.25;
    * a **new version** inherits its parent's posterior mean with a
      capped prior strength of 10 (`alpha = 1 + 9m`), and starts
      `provisional` until its own `n >= 5`;
    * **decay is lazy, at read** — a 30-day half-life pulls stale
      parameters toward the prior; stored values are never rewritten
      by decay;
    * `refused`/`unverifiable` outcomes carry no score and never
      update a record (they are excluded upstream, in
      `CosmoHost.Learning.Outcome`).

  Thompson sampling lives here too — for *selection only* (§2.3).
  Promotion and retirement are gates over posterior summaries, never
  samples; the sampler's live use in this wave is SHADOW (§2.3's
  discipline): it records what it would select and changes nothing.
  """

  @support_factor 0.25
  @half_life_days 30.0
  @established_n 5
  @retire_mean 0.35
  @retire_n 10

  def support_factor, do: @support_factor

  @doc "A fresh record at the uniform prior."
  def new(kind, id, version, now \\ nil) do
    %{
      "artefact_kind" => kind,
      "artefact_id" => id,
      "version" => version,
      "alpha" => 1.0,
      "beta" => 1.0,
      "n" => 0,
      "n_shadow" => 0,
      "last_used_at" => now,
      "last_scored_at" => nil,
      "state" => "provisional",
      "per_class" => %{}
    }
  end

  @doc """
  A new version's record, inheriting the parent version's posterior
  mean at capped strength (§2.2): `alpha = 1 + 9m`,
  `beta = 1 + 9(1 - m)` — an effective prior sample of 10 however
  long the parent's history.
  """
  def inherit(parent, new_version, now \\ nil) do
    m = mean(parent)

    new(parent["artefact_kind"], parent["artefact_id"], new_version, now)
    |> Map.merge(%{"alpha" => 1.0 + 9.0 * m, "beta" => 1.0 + 9.0 * (1.0 - m)})
  end

  @doc "The posterior mean of a record (stored parameters)."
  def mean(%{"alpha" => a, "beta" => b}), do: a / (a + b)

  @doc """
  Apply one scored outcome. `credit` is `:primary` (full reward) or
  `:support` (0.25 share). Updates the global parameters, the
  per-`task_class` triple, `n`, `last_scored_at`, and the lifecycle
  state (§2.4: provisional → established at n >= 5;
  retire-candidate when the mean falls below 0.35 at n >= 10).
  Archiving is never done here — retirement is a gated node.
  """
  def apply_outcome(record, score, credit, task_class, now)
      when is_number(score) and score >= 0 and score <= 1 do
    factor = if credit == :primary, do: 1.0, else: @support_factor
    da = factor * score
    db = factor * (1.0 - score)

    per_class =
      Map.update(
        record["per_class"] || %{},
        task_class,
        %{"alpha" => 1.0 + da, "beta" => 1.0 + db, "n" => 1},
        fn t ->
          %{"alpha" => t["alpha"] + da, "beta" => t["beta"] + db, "n" => t["n"] + 1}
        end
      )

    updated = %{
      record
      | "alpha" => record["alpha"] + da,
        "beta" => record["beta"] + db,
        "n" => record["n"] + 1,
        "last_used_at" => now,
        "last_scored_at" => now,
        "per_class" => per_class
    }

    %{updated | "state" => lifecycle(updated)}
  end

  @doc "Record a shadow/probation invocation (counted, never scored)."
  def note_shadow(record, now) do
    %{record | "n_shadow" => (record["n_shadow"] || 0) + 1, "last_used_at" => now}
  end

  @doc "The §2.4 lifecycle state for a record's stored parameters."
  def lifecycle(record) do
    cond do
      record["state"] == "archived" -> "archived"
      record["n"] >= @retire_n and mean(record) < @retire_mean -> "retire-candidate"
      record["n"] >= @established_n -> "established"
      true -> "provisional"
    end
  end

  @doc """
  Lazy decay at read (§2.2): effective parameters pulled toward the
  prior with a 30-day half-life on the evidence's age. Returns the
  record with decayed `alpha`/`beta` plus `decayed_mean`. Stored
  values are never rewritten — this is a read-side view.
  """
  def decayed(record, now_iso) do
    age_days = age_days(record["last_scored_at"] || record["last_used_at"], now_iso)
    factor = :math.pow(2, -age_days / @half_life_days)

    a = 1.0 + (record["alpha"] - 1.0) * factor
    b = 1.0 + (record["beta"] - 1.0) * factor

    record
    |> Map.merge(%{"alpha" => a, "beta" => b})
    |> Map.put("decayed_mean", a / (a + b))
    |> Map.put("decay_factor", factor)
  end

  @doc "The per-class view of a record: `{alpha, beta, n}` for one task class (prior when unseen)."
  def class_view(record, task_class) do
    case (record["per_class"] || %{})[task_class] do
      nil -> %{"alpha" => 1.0, "beta" => 1.0, "n" => 0}
      triple -> triple
    end
  end

  @doc "Decayed per-class mean — the number §6's detector and the consult read rank by."
  def class_mean(record, task_class, now_iso) do
    triple = class_view(record, task_class)
    age_days = age_days(record["last_scored_at"] || record["last_used_at"], now_iso)
    factor = :math.pow(2, -age_days / @half_life_days)
    a = 1.0 + (triple["alpha"] - 1.0) * factor
    b = 1.0 + (triple["beta"] - 1.0) * factor
    a / (a + b)
  end

  defp age_days(nil, _now), do: 0.0

  defp age_days(from_iso, now_iso) do
    with {:ok, from, _} <- DateTime.from_iso8601(from_iso),
         {:ok, now, _} <- DateTime.from_iso8601(now_iso) do
      max(DateTime.diff(now, from, :second), 0) / 86_400.0
    else
      _ -> 0.0
    end
  end

  # ------------------------------------------------------------------
  # Thompson sampling (§2.3 — selection only)

  @doc """
  Sample once from Beta(alpha, beta) via the gamma-ratio method
  (Marsaglia–Tsang). Deterministic under a seeded `:rand` state,
  which the tests use.
  """
  def beta_sample(alpha, beta) when alpha > 0 and beta > 0 do
    x = gamma_sample(alpha)
    y = gamma_sample(beta)
    if x + y == 0, do: 0.5, else: x / (x + y)
  end

  defp gamma_sample(shape) when shape < 1 do
    # Boost: Gamma(s) = Gamma(s+1) * U^(1/s)
    u = max(:rand.uniform(), 1.0e-12)
    gamma_sample(shape + 1) * :math.pow(u, 1 / shape)
  end

  defp gamma_sample(shape) do
    d = shape - 1 / 3
    c = 1 / :math.sqrt(9 * d)

    Stream.repeatedly(fn -> marsaglia_step(d, c) end)
    |> Enum.find_value(fn
      {:accept, v} -> v
      :reject -> nil
    end)
  end

  defp marsaglia_step(d, c) do
    x = :rand.normal()
    v = :math.pow(1 + c * x, 3)

    if v <= 0 do
      :reject
    else
      u = max(:rand.uniform(), 1.0e-12)
      x2 = x * x

      accept =
        u < 1 - 0.0331 * x2 * x2 or
          :math.log(u) < 0.5 * x2 + d * (1 - v + :math.log(v))

      if accept, do: {:accept, d * v}, else: :reject
    end
  end

  @doc """
  Shadow selection (§2.3): sample each candidate's per-class
  posterior and report which artefact *would* be selected. The
  caller records the result; live selection behaviour is unchanged
  in shadow mode. A small floor keeps a fresh artefact from being
  starved: candidates are sampled from their real posteriors, and
  the uniform prior IS the floor for unseen artefacts.
  """
  def shadow_select(candidates, task_class, now_iso) do
    sampled =
      Enum.map(candidates, fn record ->
        triple = class_view(record, task_class)
        age = age_days(record["last_scored_at"] || record["last_used_at"], now_iso)
        factor = :math.pow(2, -age / @half_life_days)
        a = 1.0 + (triple["alpha"] - 1.0) * factor
        b = 1.0 + (triple["beta"] - 1.0) * factor

        %{
          "artefact_id" => record["artefact_id"],
          "version" => record["version"],
          "sample" => beta_sample(a, b),
          "class_mean" => a / (a + b),
          "n" => triple["n"]
        }
      end)

    selected = Enum.max_by(sampled, & &1["sample"], fn -> nil end)

    %{
      "mode" => "shadow",
      "task_class" => task_class,
      "selected" => if(selected, do: selected["artefact_id"]),
      "samples" => sampled
    }
  end
end
