defmodule OmegaHost.Learning do
  @moduledoc """
  The Learning Continuum facade (Wave 3 of the Learning Continuum
  programme; design §1–§2 + amendment A-1's host leg).

  The layer above the kernel, never inside it: episodes over the
  host's telemetry, the typed outcome contract, Beta-Bernoulli
  efficacy records, and the read side the SI consults before
  acting. Everything written here is a kernel graph, a receipt in
  `continuum_receipts`, or a row in the learning layer's own
  ledger tables (`OmegaHost.Learning.Store`).

  Standing rules wired in code, not comments:

    * an outcome whose evidence refs do not resolve is written as
      `unverifiable`, with the broken ref named (§1.3.2);
    * a `self` outcome is stored but typed so it can never satisfy
      a guard, promote, or retire (`OmegaHost.Learning.Outcome`);
    * Thompson sampling runs in SHADOW — it records what it would
      select; live selection behaviour is unchanged (§2.3).
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning.{Efficacy, Episodes, Outcome, Store}
  alias OmegaHost.Telemetry

  @default_version "omega-host-0.1.0"
  def default_version, do: @default_version

  # ------------------------------------------------------------------
  # Episodes

  def open_episode(attrs), do: Episodes.open_episode(attrs)
  def close_episode(episode_id, opts \\ []), do: Episodes.close_episode(episode_id, opts)
  def note_invocation(episode_id, tool, outcome), do: Episodes.note_invocation(episode_id, tool, outcome)

  @doc """
  Record a skill invocation (census gap 6: host skills were inert
  data with no invocation telemetry — §2 has no skill feed without
  this). One `tele-` row, tool `skill:<name>`, under the caller's
  correlation — the episode join picks it up like any invocation.
  """
  def record_skill_invocation(skill_name, correlation \\ "") do
    if Ledger.enabled?() do
      # The tele- row is the record; the episode join reads it.
      Telemetry.record("skill:" <> skill_name, "invoked", "skill invocation", correlation)
    else
      # No ledger: the live registry note is the only record.
      if correlation != "", do: Episodes.note_invocation(correlation, "skill:" <> skill_name, "invoked")
      {:ok, "tele-disabled"}
    end
  end

  # ------------------------------------------------------------------
  # Outcomes (§1.3)

  @doc """
  Record one outcome: validate against the contract, resolve its
  evidence refs (any unresolvable ref rewrites the outcome to
  `unverifiable` with the ref named, §1.3.2), write the receipt
  (`tool = "learning.outcome"`, id `outc-<ms>-<hex6>` — the receipt
  id IS the outcome id) and the `continuum_outcomes` row, then
  apply primary efficacy credit when the outcome is *about* an
  artefact and carries a score.

  Returns `{:ok, outcome}` with the final (possibly rewritten)
  verdict/score, or `{:error, reasons}` when the attrs fail the
  contract itself.
  """
  def record_outcome(attrs) do
    outcome_id =
      "outc-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    attrs = Map.put(attrs, "outcome_id", outcome_id)

    with {:ok, validated} <- Outcome.validate(attrs) do
      {verdict, broken} = resolve_or_unverifiable(validated)

      outcome =
        validated
        |> Map.merge(%{
          "verdict" => verdict,
          "score" => Outcome.score_for(verdict),
          "scored_at" => Continuum.iso_now(),
          "node_id" => validated["node_id"],
          "artefact_ref" => validated["artefact_ref"],
          "supersedes" => validated["supersedes"]
        })

      detail =
        Jason.encode!(%{
          "outcome_id" => outcome_id,
          "episode_id" => outcome["episode_id"],
          "scorer_kind" => outcome["scorer_kind"],
          "scorer_id" => outcome["scorer_id"],
          "verdict" => verdict,
          "broken_refs" => broken
        })

      write =
        if Ledger.enabled?() do
          with :ok <- Store.ensure_tables(),
               :ok <- Ledger.seed_receipt(outcome_id, "learning.outcome", verdict, detail, outcome["episode_id"]),
               :ok <- Store.insert_outcome(outcome) do
            :ok
          end
        else
          :ok
        end

      case write do
        :ok ->
          maybe_primary_credit(outcome, attrs)
          {:ok, outcome}

        {:error, _} = error ->
          error
      end
    end
  end

  defp resolve_or_unverifiable(outcome) do
    if Ledger.enabled?() do
      broken =
        Enum.reject(outcome["evidence_refs"], fn ref ->
          Ledger.resolve_evidence(ref) != :unresolvable
        end)

      case broken do
        [] -> {outcome["verdict"], []}
        _ -> {"unverifiable", broken}
      end
    else
      {outcome["verdict"], []}
    end
  end

  defp maybe_primary_credit(outcome, attrs) do
    if Outcome.scored?(outcome) and is_binary(outcome["artefact_ref"]) do
      apply_efficacy(%{
        "artefact_kind" => attrs["artefact_kind"] || "tool",
        "artefact_id" => outcome["artefact_ref"],
        "version" => attrs["artefact_version"] || @default_version,
        "score" => outcome["score"],
        "credit" => :primary,
        "task_class" => attrs["task_class"] || episode_task_class(outcome["episode_id"])
      })
    end

    :ok
  end

  defp episode_task_class(episode_id) do
    case Store.fetch_episode(episode_id) do
      {:ok, ep} -> ep["task_class"]
      _ -> "other"
    end
  end

  @doc "An episode's effective outcome: highest-authority, non-superseded (§1.3.1)."
  def effective_outcome(episode_id) do
    case Store.outcomes_for_episode(episode_id) do
      {:ok, outcomes} -> {:ok, Outcome.effective_outcome(outcomes)}
      {:error, _} = error -> error
    end
  end

  # ------------------------------------------------------------------
  # Efficacy (§2)

  @doc """
  Apply one scored credit to an artefact's efficacy record:
  fetch-or-create (a version change with a known parent version
  inherits at capped strength, §2.2), apply, persist. Called by the
  outcome path (primary) and the episode-close path (support).
  """
  def apply_efficacy(%{
        "artefact_kind" => kind,
        "artefact_id" => id,
        "version" => version,
        "score" => score,
        "credit" => credit,
        "task_class" => task_class
      }) do
    if Ledger.enabled?() do
      now = Continuum.iso_now()

      record =
        case Store.fetch_efficacy(kind, id, version) do
          {:ok, rec} ->
            rec

          :none ->
            case parent_version_record(kind, id, version) do
              {:ok, parent} -> Efficacy.inherit(parent, version, now)
              :none -> Efficacy.new(kind, id, version, now)
            end

          {:error, _} ->
            Efficacy.new(kind, id, version, now)
        end

      updated = Efficacy.apply_outcome(record, score, credit, task_class, now)

      case Store.upsert_efficacy(updated) do
        :ok -> {:ok, updated}
        {:error, _} = error -> error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  # The parent version of an artefact: the existing record for the
  # same (kind, id) with the greatest n — §2.2's inheritance source.
  defp parent_version_record(kind, id, version) do
    case Store.list_efficacy() do
      {:ok, records} ->
        records
        |> Enum.filter(&(&1["artefact_kind"] == kind and &1["artefact_id"] == id and &1["version"] != version))
        |> Enum.sort_by(& &1["n"], :desc)
        |> case do
          [parent | _] -> {:ok, parent}
          [] -> :none
        end

      _ ->
        :none
    end
  end

  @doc """
  The consult read (§2 + §4.4's third leg): every efficacy record
  ranked for one task class by its decayed per-class posterior
  mean, with the Thompson SHADOW selection recorded alongside —
  what the bandit *would* pick, ledgered as a receipt, changing
  nothing about live behaviour.
  """
  def consult(task_class) do
    if Ledger.enabled?() do
      now = Continuum.iso_now()

      case Store.list_efficacy() do
        {:ok, records} ->
          ranked =
            records
            |> Enum.map(fn rec ->
              view = Efficacy.decayed(rec, now)

              %{
                "artefact_kind" => rec["artefact_kind"],
                "artefact_id" => rec["artefact_id"],
                "version" => rec["version"],
                "state" => rec["state"],
                "n" => rec["n"],
                "class_mean" => Efficacy.class_mean(rec, task_class, now),
                "global_mean" => view["decayed_mean"]
              }
            end)
            |> Enum.sort_by(& &1["class_mean"], :desc)

          shadow = Efficacy.shadow_select(records, task_class, now)
          record_shadow(task_class, shadow)

          {:ok, %{"task_class" => task_class, "ranked" => ranked, "shadow_selection" => shadow}}

        {:error, _} = error ->
          error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp record_shadow(task_class, shadow) do
    id =
      "shdw-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    Ledger.seed_receipt(
      id,
      "learning.thompson_shadow",
      "shadow",
      Jason.encode!(shadow),
      "task_class:" <> task_class
    )
  end
end
