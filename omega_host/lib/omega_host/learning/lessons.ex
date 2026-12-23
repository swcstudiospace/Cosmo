defmodule OmegaHost.Learning.Lessons do
  @moduledoc """
  Learnt Lessons (design §4): the durable, relational form of
  what a Teachable Moment announces. The moment is the message;
  the lesson is the memory.

  The design's write (§4.1) is a governed Substrate
  `memory_write` (`lesson:<slug>` fact) forwarded to the writer's
  Hindsight bank, with relationship episodes in the relations
  bank. That write **stops at the boundary**
  (`Boundaries.hindsight/0`, inheriting
  `Boundaries.substrate_write/0`): the host's Substrate
  connection admits one anonymous read and presents no token,
  and Hindsight is reachable only through that same write.
  Lessons are therefore minted into the learning layer's own
  tables — `continuum_lessons` + `continuum_lesson_links` —
  carrying `substrate_ref: nil`, `forwarding: "boundary"`, and
  the boundary string in a `learning.lesson.forwarding` receipt,
  so the relay is a mechanical act the day the write is
  admitted, not a redesign.

  The link kinds are the design's four (§4.1), carried as link
  rows with the relations-bank `document_id` shapes
  (`lessonrel:<lesson-id>:from:<episode>` etc.), so the index
  fields and the link episodes agree by construction. The named
  gap stands: the relations extractor's kind vocabulary is
  closed (`import | md-link | phase-dep`), so until the Substrate
  lane lands the proposed extractor extension, recall-time
  joining over these links is by tag — weaker, and labelled as
  such wherever the links are read.

  Minting is per *signal*, never per episode (§4.3): a fail or
  partial close, a gate reject, an owner ruling, a forge
  promotion or retirement. An unsurprising pass mints nothing —
  success without surprise is efficacy data, not a lesson.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning
  alias OmegaHost.Learning.{Boundaries, ContentPolicy, Store}

  @triggers ~w(episode-fail episode-partial gate-reject owner-ruling forge-promote forge-retire manual)
  @task_classes ~w(code-change research review ops forge recall trading-read other)

  # ------------------------------------------------------------------
  # Pure pieces (validation, trust, link shapes)

  @doc """
  Validate a mint request (pure). The body passes the shared
  lesson-content policy; the slug is `lesson:<slug>`; the
  trigger is one of §4.3's closed set; applies-to targets are
  task classes or capability tags.
  """
  def validate(attrs) when is_map(attrs) do
    reasons =
      []
      |> check_slug(attrs["slug"])
      |> check_trigger(attrs["trigger_kind"])
      |> check_trust(attrs)
      |> check_body(attrs["body"])
      |> check_targets(attrs)

    case reasons do
      [] -> {:ok, attrs}
      _ -> {:error, reasons}
    end
  end

  def validate(_other), do: {:error, ["lesson attrs must be a map"]}

  defp check_slug(reasons, slug) when is_binary(slug) do
    if Regex.match?(~r/^lesson:[a-z0-9][a-z0-9-]{2,}$/, slug),
      do: reasons,
      else: ["slug must be lesson:<lowercase-slug>" | reasons]
  end

  defp check_slug(reasons, _slug), do: ["slug must be lesson:<lowercase-slug>" | reasons]

  defp check_trigger(reasons, kind) when kind in @triggers, do: reasons
  defp check_trigger(reasons, _kind), do: ["trigger_kind must be one of §4.3's closed set" | reasons]

  # Supplied trust may only claim `high` for an owner ruling; mint
  # derives the stored trust regardless (see mint/1).
  defp check_trust(reasons, %{"trust" => nil}), do: reasons

  defp check_trust(reasons, %{"trust" => "high", "trigger_kind" => "owner-ruling"}), do: reasons

  # Caller-supplied trust is never stored (mint derives it); any
  # supplied value other than high-for-owner-ruling is refused so a
  # caller cannot even appear to assert standard/low trust.
  defp check_trust(reasons, %{"trust" => trust}) when trust in ["standard", "low"],
    do: ["trust is derived at mint (§4.2) — do not supply standard/low" | reasons]

  defp check_trust(reasons, attrs) do
    if is_map(attrs) and not Map.has_key?(attrs, "trust") do
      reasons
    else
      ["trust must be high (owner-ruling only), standard, or low — mint derives trust" | reasons]
    end
  end

  defp check_body(reasons, body) do
    case ContentPolicy.check_body(body) do
      :ok -> reasons
      {:error, body_reasons} -> body_reasons ++ reasons
    end
  end

  defp check_targets(reasons, attrs) do
    classes = attrs["task_classes"] || []
    tags = attrs["capability_tags"] || []

    cond do
      not is_list(classes) or not Enum.all?(classes, &(&1 in @task_classes)) ->
        ["task_classes must be a subset of the closed task-class list" | reasons]

      not is_list(tags) or not Enum.all?(tags, &(is_binary(&1) and &1 != "")) ->
        ["capability_tags must be non-empty strings" | reasons]

      classes == [] and tags == [] ->
        ["a lesson needs at least one applies-to target (task class or capability tag)" | reasons]

      true ->
        reasons
    end
  end

  @doc """
  The trust rule (§4.2/§4.3, pure): an owner ruling is `high`;
  a lesson whose learned-from episode carries a scored outcome
  is `standard`; a lesson whose episode has no scored outcome is
  `low` by construction — provenance without proof is weak.
  """
  def trust_for("owner-ruling", _episode_scored?), do: "high"
  def trust_for(_trigger, true), do: "standard"
  def trust_for(_trigger, _episode_scored?), do: "low"

  @doc "The relations-bank document_id for one link (§4.1 shapes)."
  def document_id(lesson_id, "learned-from", target), do: "lessonrel:#{lesson_id}:from:#{target}"
  def document_id(lesson_id, "applies-to", target), do: "lessonrel:#{lesson_id}:applies:#{target}"
  def document_id(lesson_id, "supersedes", target), do: "lessonrel:#{lesson_id}:supersedes:#{target}"
  def document_id(lesson_id, "about", target), do: "lessonrel:#{lesson_id}:about:#{target}"

  @doc "Follow a supersedes chain over an in-memory lesson list (pure): newest first, cycle-safe."
  def chain_over(lessons, lesson_id) do
    by_id = Map.new(lessons, &{&1["lesson_id"], &1})
    walk_chain(by_id, lesson_id, MapSet.new())
  end

  defp walk_chain(by_id, id, seen) do
    cond do
      id == nil -> []
      MapSet.member?(seen, id) -> []
      not Map.has_key?(by_id, id) -> []
      true -> [by_id[id] | walk_chain(by_id, by_id[id]["supersedes"], MapSet.put(seen, id))]
    end
  end

  # ------------------------------------------------------------------
  # Mint (§4.1 host-side + §4.3 triggers)

  @doc """
  Mint a lesson: validate, derive trust from the source
  episode's scored state, write the lesson row + its link rows
  (learned-from / applies-to / supersedes / about), and ledger
  the minted receipt plus the forwarding receipt that names the
  Hindsight boundary. The superseded lesson stays readable with
  its chain (§4.2).
  """
  def mint(attrs) do
    if Ledger.enabled?() do
      with {:ok, valid} <- validate(attrs) do
        lesson_id = new_id("les")
        now = Continuum.iso_now()
        scored? = episode_scored?(valid["source_episode_id"])

        lesson = %{
          "lesson_id" => lesson_id,
          "slug" => valid["slug"],
          "minted_at" => now,
          "trigger_kind" => valid["trigger_kind"],
          "source_episode_id" => valid["source_episode_id"],
          "body" => valid["body"],
          "task_classes" => valid["task_classes"] || [],
          "capability_tags" => valid["capability_tags"] || [],
          "artefact_refs" => valid["artefact_refs"] || [],
          "trust" => trust_for(valid["trigger_kind"], scored?),
          "supersedes" => valid["supersedes"],
          "substrate_ref" => nil,
          "forwarding" => "boundary"
        }

        links = link_rows(lesson)

        with :ok <- Store.ensure_tables(),
             :ok <- Store.insert_lesson(lesson),
             :ok <- insert_links(links),
             :ok <-
               Ledger.seed_receipt(
                 lesson_id,
                 "learning.lesson.minted",
                 "minted",
                 Jason.encode!(%{
                   "lesson_id" => lesson_id,
                   "slug" => lesson["slug"],
                   "trigger_kind" => lesson["trigger_kind"],
                   "trust" => lesson["trust"],
                   "links" => Enum.map(links, & &1["document_id"])
                 }),
                 lesson["source_episode_id"] || lesson_id
               ),
             :ok <-
               Ledger.seed_receipt(
                 new_id("fwd"),
                 "learning.lesson.forwarding",
                 "boundary",
                 Boundaries.hindsight(),
                 lesson_id
               ) do
          {:ok, Map.put(lesson, "links", links)}
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp episode_scored?(nil), do: false

  defp episode_scored?(episode_id) do
    case Store.outcomes_for_episode(episode_id) do
      {:ok, outcomes} ->
        # Provenance without proof is low (§4.2): a self-scored
        # outcome is no proof — only verifier/gate/downstream
        # scored outcomes earn standard trust.
        Enum.any?(outcomes, fn o ->
          OmegaHost.Learning.Outcome.scored?(o) and o["scorer_kind"] != "self"
        end)

      _ ->
        false
    end
  end

  defp link_rows(lesson) do
    id = lesson["lesson_id"]
    now = lesson["minted_at"]

    from =
      if lesson["source_episode_id"] do
        [row(id, "learned-from", lesson["source_episode_id"], now)]
      else
        []
      end

    applies =
      Enum.map(lesson["task_classes"] ++ lesson["capability_tags"], &row(id, "applies-to", &1, now))

    supersedes =
      if lesson["supersedes"], do: [row(id, "supersedes", lesson["supersedes"], now)], else: []

    about = Enum.map(lesson["artefact_refs"], &row(id, "about", &1, now))

    from ++ applies ++ supersedes ++ about
  end

  defp row(lesson_id, kind, target, now) do
    %{
      "document_id" => document_id(lesson_id, kind, target),
      "lesson_id" => lesson_id,
      "kind" => kind,
      "target_ref" => target,
      "created_at" => now
    }
  end

  defp insert_links(links) do
    Enum.reduce_while(links, :ok, fn link, :ok ->
      case Store.insert_lesson_link(link) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # The episode-close review (§4.3)

  @doc """
  The outcome-triggered review of one closed episode — the
  Hermes fork (P-HA-1) re-triggered from counters to outcomes.
  A `pass` (or no scored outcome) mints nothing and says so.
  A `fail`/`partial` requires the review `draft` (the closing
  surface's drafted slug/body/targets, validated at mint); when
  a lesson already covers the draft's slug, the review refuses
  and names the covering lesson — the caller supersedes it
  explicitly (pass `supersede: true` in the draft) rather than
  minting a duplicate (§4.2's correction path).
  """
  def review_episode(episode_id, draft \\ nil) do
    if Ledger.enabled?() do
      with {:ok, _episode} <- fetch_episode(episode_id),
           {:ok, effective} <- Learning.effective_outcome(episode_id) do
        case effective do
          %{"verdict" => verdict} when verdict in ["fail", "partial"] ->
            review_failed(episode_id, verdict, draft)

          %{"verdict" => "pass"} ->
            {:no_lesson, :unsurprising_pass}

          _ ->
            {:no_lesson, :no_scored_outcome}
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp fetch_episode(episode_id) do
    case Store.fetch_episode(episode_id) do
      {:ok, ep} -> {:ok, ep}
      :none -> {:error, :episode_not_found}
      {:error, _} = error -> error
    end
  end

  defp review_failed(episode_id, verdict, draft) do
    if draft == nil do
      {:error, :draft_required}
    else
      trigger = if verdict == "fail", do: "episode-fail", else: "episode-partial"

      attrs =
        draft
        |> Map.put("trigger_kind", trigger)
        |> Map.put("source_episode_id", episode_id)

      case Store.fetch_lesson_by_slug(draft["slug"]) do
        {:ok, existing} ->
          if draft["supersede"] == true do
            mint(Map.put(attrs, "supersedes", existing["lesson_id"]))
          else
            {:error, {:covered, existing["lesson_id"]}}
          end

        :none ->
          mint(attrs)

        {:error, _} = error ->
          error
      end
    end
  end

  @doc "Mint from a gate reject (§4.3): the human's reason is the lesson's core — the caller folds it into the draft body."
  def mint_from_gate_reject(draft) do
    mint(Map.put(draft, "trigger_kind", "gate-reject"))
  end

  @doc "Mint from a forge promotion or retirement (§4.3/§5.1): what the artefact is for, or why it was retired."
  def mint_from_forge_event(kind, draft) when kind in ["forge-promote", "forge-retire"] do
    mint(Map.put(draft, "trigger_kind", kind))
  end

  # ------------------------------------------------------------------
  # Reads (§4.2 chain, §4.4 consult)

  @doc "One lesson with its link rows."
  def fetch(lesson_id) do
    case Store.fetch_lesson(lesson_id) do
      {:ok, lesson} ->
        case Store.links_for_lesson(lesson_id) do
          {:ok, links} -> {:ok, Map.put(lesson, "links", links)}
          {:error, _} = error -> error
        end

      other ->
        other
    end
  end

  @doc "The supersedes chain for a lesson, newest first (§4.2: the chain stays readable)."
  def fetch_chain(lesson_id) do
    case Store.list_lessons() do
      {:ok, lessons} -> {:ok, chain_over(lessons, lesson_id)}
      {:error, _} = error -> error
    end
  end

  @doc """
  The lesson leg of the task-start read (§4.4): lessons whose
  applies-to targets intersect the given task classes / capability
  tags, newest first, each with its links. (The full §4.4 order —
  failure_preflight, then this, then efficacy — composes at the
  calling surface; the preflight and Substrate legs are
  Substrate-side at their own admissions.)
  """
  def consult_lessons(tags) when is_list(tags) do
    case Store.list_lessons() do
      {:ok, lessons} ->
        matched =
          lessons
          |> Enum.filter(fn lesson ->
            targets = (lesson["task_classes"] || []) ++ (lesson["capability_tags"] || [])
            Enum.any?(targets, &(&1 in tags))
          end)
          |> Enum.sort_by(& &1["minted_at"], :desc)

        {:ok, matched}

      {:error, _} = error ->
        error
    end
  end

  defp new_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
