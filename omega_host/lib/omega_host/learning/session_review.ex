defmodule OmegaHost.Learning.SessionReview do
  @moduledoc """
  Skills-from-sessions (design §9/W6): the Hermes background
  review fork (census P-HA-1) and its lesson policy (P-HA-2),
  adapted to the estate and re-triggered from Hermes' iteration
  counters to episode *outcomes* — this programme's core upgrade
  of that pattern (design §4.3/§9).

  Hermes' fork replays a finished session and, under an explicit
  preference order, patches the loaded skill, patches the
  umbrella skill, adds a support file, or creates a new
  class-level skill. The estate's skills are single carried
  files with no umbrella/support-file structure, so the order
  collapses honestly to its two estate-meaningful steps —
  **patch the loaded skill first; create a new skill only when
  no loaded skill is the thing to fix** — and every candidate
  the review produces is a *forge proposal* (§5 pipeline via
  `Forge.propose_job`), never a direct write. The forge's
  gates, not the review, decide what lands.

  One review pass, two artefact legs, both outcome-triggered:

    * the **lesson leg** (W5's `Lessons.review_episode/2`)
      receives a deterministically drafted lesson for a
      fail/partial close — the draft is built from the episode
      record itself (class, verdict, invocation shape), so the
      review needs no model call to run at the seam; a covering
      lesson surfaces as coverage, never a duplicate (§4.2);
    * the **skill leg** (this module's `decide/3`, pure):
        - fail/partial + a skill was invoked → **patch** the
          invoked skill with the weakest measured efficacy
          (Hermes preference 1: the loaded skill is the first
          suspect);
        - fail/partial + no skill invoked → no candidate: the
          failure is tool-side, and the lesson leg carries the
          learning;
        - pass + no skill invoked + ≥3 distinct tools → **create**
          a skill whose outline is the episode's own invocation
          sequence — the procedure that worked, captured while
          it is still ledgered fact (Hermes' create case);
        - pass + a skill invoked → no candidate: the skill
          performed; its reward is efficacy data (§2), not a
          rewrite;
        - no scored outcome → nothing to review against.

  The review is wired at the episode-close seam
  (`Episodes` calls `review_episode/2` fail-soft on every
  close — the R-W5-6 entry point this wave owns) and can be run
  over the whole closed-episode history with
  `review_closed_episodes/1`. Every review — candidate or not —
  ledgers a `learning.session_review` receipt naming the
  decision and its reasons, so "the review ran and found
  nothing" is as auditable as a proposal.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.{Forge, Learning}
  alias OmegaHost.Learning.{Efficacy, Lessons, Store}

  # ------------------------------------------------------------------
  # The decision (pure)

  @doc """
  Decide one closed episode's review (pure over the episode
  row, its effective outcome, and the efficacy records).
  Returns `%{"lesson" => :mint | :none, "lesson_reason" => _,
  "skill_candidate" => candidate | nil, "skill_reason" => _}`
  where a candidate is `%{"action" => "patch" | "create",
  "skill" => name, "job" => forge_job}`.
  """
  def decide(episode, effective_outcome, efficacy_records) do
    verdict = effective_outcome && effective_outcome["verdict"]
    invocations = episode["invocations"] || []

    skills_invoked =
      invocations
      |> Enum.filter(&String.starts_with?(&1["tool"] || "", "skill:"))
      |> Enum.map(&String.trim_leading(&1["tool"], "skill:"))

    tools_invoked =
      invocations
      |> Enum.reject(&String.starts_with?(&1["tool"] || "", "skill:"))
      |> Enum.map(& &1["tool"])

    %{
      "lesson" => if(verdict in ["fail", "partial"], do: :mint, else: :none),
      "lesson_reason" => lesson_reason(verdict),
      "skill_candidate" =>
        skill_candidate(episode, verdict, skills_invoked, tools_invoked, efficacy_records),
      "skill_reason" => skill_reason(verdict, skills_invoked, tools_invoked)
    }
  end

  defp lesson_reason(verdict) when verdict in ["fail", "partial"],
    do: "effective outcome #{verdict} — §4.3 mints on fail/partial closes"

  defp lesson_reason("pass"), do: "unsurprising pass — success without surprise is efficacy data, not a lesson (§4.3)"
  defp lesson_reason(_other), do: "no scored outcome — nothing to mint against (§4.3)"

  defp skill_reason(verdict, skills, tools) do
    cond do
      verdict in ["fail", "partial"] and skills != [] ->
        "patch: a loaded skill is the first suspect when its episode fails (Hermes preference 1)"

      verdict in ["fail", "partial"] ->
        "tool-side failure — no skill was loaded; the lesson leg carries the learning"

      verdict == "pass" and skills == [] and length(Enum.uniq(tools)) >= 3 ->
        "create: a multi-tool procedure closed with a pass and no skill captured it (Hermes create case)"

      verdict == "pass" and skills != [] ->
        "the loaded skill performed — efficacy data only, no rewrite"

      verdict == "pass" ->
        "a pass over fewer than three distinct tools is not yet a procedure worth a skill"

      true ->
        "no scored outcome — nothing to review against"
    end
  end

  defp skill_candidate(episode, verdict, skills_invoked, _tools_invoked, efficacy_records)
       when verdict in ["fail", "partial"] and skills_invoked != [] do
    skill = weakest_skill(skills_invoked, efficacy_records)

    %{
      "action" => "patch",
      "skill" => skill,
      "job" => patch_job(episode, skill, verdict)
    }
  end

  defp skill_candidate(episode, "pass", [], tools_invoked, _efficacy_records) do
    if length(Enum.uniq(tools_invoked)) >= 3 do
      name = create_name(episode, tools_invoked)

      %{
        "action" => "create",
        "skill" => name,
        "job" => create_job(episode, name, tools_invoked)
      }
    end
  end

  defp skill_candidate(_episode, _verdict, _skills, _tools, _efficacy), do: nil

  # The invoked skill with the weakest measured efficacy
  # (decayed global mean; an unmeasured skill ranks below every
  # measured one — no evidence is weaker than bad evidence).
  defp weakest_skill(skills, efficacy_records) do
    now = Continuum.iso_now()

    Enum.min_by(skills, fn skill ->
      case Enum.find(efficacy_records, &(&1["artefact_kind"] == "skill" and &1["artefact_id"] == skill)) do
        nil -> -1.0
        record -> Efficacy.decayed(record, now)["decayed_mean"]
      end
    end)
  end

  defp patch_job(episode, skill, verdict) do
    %{
      "kind" => "skill",
      "name" => skill,
      "capability" =>
        "Patch the skill #{skill}: it was loaded in episode #{episode["episode_id"]}, which closed with effective outcome #{verdict}; the revision answers that episode's evidence.",
      "answers_gap" => "session-review:" <> episode["episode_id"],
      "risk_class" => "R0",
      "contract" => %{
        "frontmatter" => %{
          "name" => skill,
          "description" =>
            "Revision proposed by the session review of episode #{episode["episode_id"]} (closed #{verdict}): patch the loaded skill where the episode's evidence points, per the Hermes preference order."
        },
        "body_outline" => [
          "the failure shape the source episode recorded",
          "the revised step sequence",
          "how the revision is verified against the episode shape"
        ]
      },
      "verification_plan" => Forge.Spec.skill_checks()
    }
  end

  defp create_name(episode, tools_invoked) do
    class = episode["task_class"] || "other"

    dominant =
      tools_invoked
      |> Enum.frequencies()
      |> Enum.sort_by(fn {tool, count} -> {-count, tool} end)
      |> Enum.map(fn {tool, _count} -> tool end)
      |> Enum.find(List.first(tools_invoked), &String.starts_with?(&1, class <> "."))

    stem =
      dominant
      |> String.split(".")
      |> List.last()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    name = class <> "-" <> stem <> "-procedure"
    if Regex.match?(~r/^[a-z][a-z0-9-]{2,63}$/, name), do: name, else: class <> "-episode-procedure"
  end

  defp create_job(episode, name, tools_invoked) do
    steps =
      (episode["invocations"] || [])
      |> Enum.map(fn inv ->
        outcomes = inv["outcomes"] || %{}
        summary = outcomes |> Map.keys() |> Enum.sort() |> Enum.join("/")
        "run #{inv["tool"]} (#{summary})"
      end)

    %{
      "kind" => "skill",
      "name" => name,
      "capability" =>
        "Capture the procedure episode #{episode["episode_id"]} proved: #{length(Enum.uniq(tools_invoked))} distinct tools closed with a verifier pass and no skill yet holds this shape.",
      "answers_gap" => "session-review:" <> episode["episode_id"],
      "risk_class" => "R0",
      "contract" => %{
        "frontmatter" => %{
          "name" => name,
          "description" =>
            "Procedure distilled by the session review from episode #{episode["episode_id"]}: the tool sequence that closed with a verifier pass, captured as a reusable skill (Hermes create case)."
        },
        "body_outline" => steps ++ ["record the outcome against the episode that uses the skill"]
      },
      "verification_plan" => Forge.Spec.skill_checks()
    }
  end

  # ------------------------------------------------------------------
  # The lesson draft (deterministic, from the episode record)

  @doc """
  Draft the §4.3 lesson for a fail/partial episode (pure):
  trigger, action and outcome stated from the episode record
  itself, in the content policy's shape. The slug names the
  primary artefact the episode exercised, so a repeat of the
  same failure shape meets the covering lesson (§4.2) instead
  of minting a twin.
  """
  def draft_lesson(episode, effective_outcome) do
    verdict = effective_outcome["verdict"]
    tools = Enum.map(episode["invocations"] || [], & &1["tool"])
    primary = List.first(tools) || "the episode's work"

    # The lesson contract's task-class list is closed (§1.2);
    # episode classes outside it (e.g. the forge's trial class)
    # map to "other" rather than refusing the mint.
    classes = [
      if(episode["task_class"] in ~w(code-change research review ops forge recall trading-read other),
        do: episode["task_class"],
        else: "other"
      )
    ]

    tags =
      (episode["task_shape"] || %{})["capability_tags"] ||
        (episode["task_shape"] || %{})[:capability_tags] || []

    %{
      "slug" => "lesson:session-review-" <> slug(primary),
      "body" => %{
        "trigger" =>
          "when a #{episode["task_class"]} episode exercising #{primary} closes with effective outcome #{verdict}",
        "action" =>
          "consult this lesson and the artefact's efficacy record before repeating the same shape of work unchanged",
        "outcome" =>
          "episode #{episode["episode_id"]} closed #{verdict} after invoking #{Enum.join(tools, ", ")}"
      },
      "task_classes" => classes,
      "capability_tags" => tags,
      "artefact_refs" => tools
    }
  end

  defp slug(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 48)
  end

  # ------------------------------------------------------------------
  # The review (live)

  @doc """
  Review one closed episode (live): the lesson leg through
  W5's review (with this module's deterministic draft), the
  skill leg into the forge as a proposal when `decide/3` finds
  a candidate, and a `learning.session_review` receipt over
  the whole decision. Returns `{:ok, record}`.
  """
  def review_episode(episode_id, _opts \\ []) do
    if Ledger.enabled?() do
      with {:ok, episode} <- fetch_episode(episode_id),
           {:ok, effective} <- Learning.effective_outcome(episode_id),
           {:ok, efficacy_records} <- Store.list_efficacy() do
        decision = decide(episode, effective, efficacy_records)
        # Each leg is contained separately: a raising leg (e.g. a
        # MatchError from Forge.propose_job) is recorded in that
        # leg's result map, so the review receipt below is still
        # seeded instead of the whole review vanishing silently.
        lesson_result = safe_leg(fn -> run_lesson_leg(episode, effective, decision) end)
        skill_result = safe_leg(fn -> run_skill_leg(decision) end)
        record = %{
          "episode_id" => episode_id,
          "verdict" => effective && effective["verdict"],
          "decision" => %{
            "lesson" => to_string(decision["lesson"]),
            "lesson_reason" => decision["lesson_reason"],
            "skill_action" => decision["skill_candidate"] && decision["skill_candidate"]["action"],
            "skill_reason" => decision["skill_reason"]
          },
          "lesson_result" => lesson_result,
          "skill_result" => skill_result,
          "reviewed_at" => Continuum.iso_now()
        }

        Ledger.seed_receipt(
          receipt_id("srev"),
          "learning.session_review",
          record["decision"]["skill_action"] || "no-candidate",
          Jason.encode!(record),
          episode_id
        )

        {:ok, record}
      end
    else
      {:error, :ledger_disabled}
    end
  end

  # Contain one review leg: a raise/exit becomes that leg's
  # recorded error so the session_review receipt still lands.
  defp safe_leg(fun) do
    fun.()
  rescue
    e -> %{"error" => "leg raised: #{Exception.message(e)}"}
  catch
    kind_, reason -> %{"error" => "leg exited: #{kind_} #{inspect(reason)}"}
  end

  defp fetch_episode(episode_id) do
    case Store.fetch_episode(episode_id) do
      {:ok, ep} -> {:ok, ep}
      :none -> {:error, :episode_not_found}
      {:error, _} = error -> error
    end
  end

  defp run_lesson_leg(episode, effective, decision) do
    if decision["lesson"] == :mint do
      draft = draft_lesson(episode, effective)

      case Lessons.review_episode(episode["episode_id"], draft) do
        {:ok, lesson} -> %{"minted" => lesson["lesson_id"], "slug" => lesson["slug"]}
        {:error, {:covered, lesson_id}} -> %{"covered_by" => lesson_id}
        {:no_lesson, why} -> %{"no_lesson" => to_string(why)}
        {:error, reason} -> %{"error" => inspect(reason)}
      end
    else
      %{"skipped" => decision["lesson_reason"]}
    end
  end

  defp run_skill_leg(decision) do
    case decision["skill_candidate"] do
      nil ->
        %{"skipped" => decision["skill_reason"]}

      candidate ->
        case Forge.propose_job(candidate["job"]) do
          {:ok, result} ->
            %{"action" => candidate["action"], "skill" => candidate["skill"], "forge" => result}

          {:gated, result} ->
            %{"action" => candidate["action"], "skill" => candidate["skill"], "forge" => Map.put(result, "gated", true)}

          # Forge.propose_job never returns {:refused, _} (it
          # returns {:ok,_}/{:gated,_}/{:error,_}); an already-
          # proposed candidate comes back {:ok, %{already_proposed:
          # true}} above. Anything else is a real error — surface it.
          {:refused, why} ->
            %{"action" => candidate["action"], "skill" => candidate["skill"], "error" => inspect(why)}

          {:error, reason} ->
            %{"action" => candidate["action"], "skill" => candidate["skill"], "error" => inspect(reason)}
        end
    end
  end

  @doc """
  The review pass over the closed-episode history (live): every
  closed episode reviewed in open order, each result receipted
  by `review_episode/2` itself. Returns `{:ok, [record]}`.
  """
  def review_closed_episodes(_opts \\ []) do
    if Ledger.enabled?() do
      case Store.list_episodes() do
        {:ok, episodes} ->
          records =
            episodes
            |> Enum.filter(&String.starts_with?(&1["state"] || "", "closed"))
            |> Enum.sort_by(& &1["opened_at"])
            |> Enum.map(fn ep ->
              case review_episode(ep["episode_id"]) do
                {:ok, record} -> record
                {:error, reason} -> %{"episode_id" => ep["episode_id"], "error" => inspect(reason)}
              end
            end)

          {:ok, records}

        {:error, _} = error ->
          error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp receipt_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
