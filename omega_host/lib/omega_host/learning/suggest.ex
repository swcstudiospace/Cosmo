defmodule OmegaHost.Learning.Suggest do
  @moduledoc """
  Self-suggestion (design §6): the SI names the capability it
  lacks *before* the stall, as continuum state — never as an
  auto-action.

  The detector runs at two moments, both event-driven (no
  polling — continuum, not loop): **episode open** (the Plume
  shape: the gap is named before the work starts) and **episode
  close** (the outcome-triggered pass, §1.3.3's third feedback
  edge). `Episodes` calls `on_episode_open/1` /
  `on_episode_close/1` at those seams; both are fail-soft — a
  detector failure can never fail an episode.

  Detection rules (§6.1, v1, deliberately small), implemented in
  the pure `detect/5` over an inventory snapshot
  (`Learning.Inventory`), the efficacy ledger, and the moments
  the episode consulted:

    * **missing capability** — a `capability_tag` with no
      inventory match and no word covering it → a forge
      suggestion (sketch only), unless a registered word covers
      the tag, in which case the proposal is to *invoke the
      word* — the discoverability fix: the capability existed,
      the surface just didn't bind it;
    * **weak capability** — a match whose per-class posterior
      mean is < 0.5 with n ≥ 5 scored outcomes for the
      episode's task class → an improvement suggestion against
      the incumbent (a forge update job where the incumbent is
      forgeable; a named host-change where it is a kept tool —
      kept names are reserved and cannot be forged over);
    * **stale lesson** — a consulted Teachable Moment whose
      `reverify_after` has passed → a review suggestion (never
      a forge job). Host lessons carry no `reverify_after` in
      the W5 schema, so the rule runs over moments — the
      artefact that carries the field; named here, not hidden.

  A fourth source feeds the close pass: the episode's own
  refusal telemetry — an invocation refused for a name the
  inventory does not hold is a missing-capability draft for
  that name. (The remaining §6 sources — consult misses and
  owner prompts — are served by the same detector: consult's
  ranked list is inventory input at open, and owner prompts
  enter through the Magic Words parser, whose inert-word
  near-matches are the prompt-side suggestion leg.)

  Risk classes (§6.3) are assigned by `classify_tag/1` from the
  tag's registered shape — a table in this module, changed only
  by a gated code change, never improvised per detection:
  read-shaped tags are R0; write/send/execute-shaped tags are
  R1; anything touching credentials, payments, or trading
  *execution* is R2 — the detector records the gap but does not
  sketch a tool for it. An unclassified shape defaults to R1
  (conservative: its forge proposal gates at propose).

  A raised suggestion is a node on graph `lc-suggest-<episode_id>`,
  landed on the detector's own verifier outcome — the detector
  is deterministic code over a hashed inventory snapshot, so
  its "gap verified present" is a verifier-class judgement with
  the snapshot receipt as evidence (the same shape the forge's
  spec validator uses at propose). The suggestion payload is
  ledgered as a `learning.suggestion` receipt before the node
  lands. **Nothing auto-promotes, at any class** (§6.3): a
  suggestion becomes work only through `to_forge_proposal/1`,
  which opens a forge graph whose own gates then govern —
  R0 proposals land their propose stage on the forge validator,
  R1 proposals stop at the propose gate for a human answer.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.{Forge, Harness, Learning}
  alias OmegaHost.Learning.{Efficacy, Inventory, Store}

  @gap_kinds ~w(missing-capability weak-capability stale-lesson)

  @read_suffixes [".read", ".scan", ".search", ".list", ".status", ".get", ".describe", ".recall"]
  @write_markers [
    ".write",
    ".send",
    ".deploy",
    ".execute",
    ".create",
    ".update",
    ".delete",
    ".mint",
    ".publish",
    ".post"
  ]
  @r2_markers [
    "trading.execute",
    "trade.execute",
    ".payment",
    "payment.",
    "credential",
    "secret",
    "wallet",
    "withdraw"
  ]

  def gap_kinds, do: @gap_kinds

  # ------------------------------------------------------------------
  # Risk classification (§6.3 — the registered table)

  @doc """
  The risk class of one capability tag (pure). R2 markers win
  over everything (a tag naming execution over money is R2 even
  if it also reads); read-shaped suffixes are R0; write-shaped
  markers are R1; an unclassified shape is R1 — the detector
  never grants an unknown shape the R0 fast path.
  """
  def classify_tag(tag) when is_binary(tag) do
    down = String.downcase(tag)

    cond do
      Enum.any?(@r2_markers, &String.contains?(down, &1)) -> "R2"
      Enum.any?(@read_suffixes, &String.ends_with?(down, &1)) -> "R0"
      Enum.any?(@write_markers, &String.contains?(down, &1)) -> "R1"
      true -> "R1"
    end
  end

  # ------------------------------------------------------------------
  # Detection (pure)

  @doc """
  Run the §6.1 rules over one episode (pure). Inputs: the
  episode map (open or closed — closed episodes carry
  `invocations`), an inventory snapshot, the efficacy records,
  the consulted moments (full moment maps), and `now` (ISO).
  Returns suggestion drafts in the §6.2 payload shape, minus
  the node/receipt fields the raiser adds.
  """
  def detect(episode, snapshot, efficacy_records, consulted_moments, now) do
    tags = capability_tags(episode)
    task_class = episode["task_class"] || "other"

    missing_and_weak =
      Enum.flat_map(tags, fn tag ->
        case Inventory.match_tag(snapshot, tag) do
          :none ->
            [missing_draft(episode, snapshot, tag)]

          # A tag matched only by a registered word is a
          # routable gap: no tool or skill provides it, but
          # the word routes to the capability — the suggestion
          # proposes invoking the word, never a forge job.
          {:ok, %{"kind" => "word"} = entry} ->
            [
              %{
                "gap_kind" => "missing-capability",
                "capability_tag" => tag,
                "task_shape_ref" => episode["episode_id"],
                "incumbent" => nil,
                "proposed_forge_job" => nil,
                "proposed_action" => "invoke-word:" <> entry["id"],
                "risk_class" => classify_tag(tag),
                "evidence" => ["inventory:" <> snapshot["hash"]]
              }
            ]

          {:ok, entry} ->
            weak_draft(episode, tag, entry, efficacy_records, task_class, now)
        end
      end)

    (missing_and_weak ++
       stale_drafts(episode, consulted_moments, now) ++ refusal_drafts(episode, snapshot))
    |> Enum.uniq_by(&{&1["gap_kind"], &1["capability_tag"]})
  end

  defp capability_tags(episode) do
    shape = episode["task_shape"] || %{}
    tags = shape["capability_tags"] || shape[:capability_tags] || []
    Enum.filter(tags, &(is_binary(&1) and &1 != ""))
  end

  defp missing_draft(episode, snapshot, tag) do
    risk = classify_tag(tag)

    %{
      "gap_kind" => "missing-capability",
      "capability_tag" => tag,
      "task_shape_ref" => episode["episode_id"],
      "incumbent" => nil,
      "proposed_forge_job" =>
        if(risk == "R2",
          do: nil,
          else: %{
            "kind" => "tool",
            "name" => tool_name_for(tag),
            "sketch" =>
              "tool answering the #{tag} capability (#{risk} shape, sketched by the §6 detector)",
            "risk_class" => risk
          }
        ),
      "proposed_action" => if(risk == "R2", do: "record-only", else: "forge"),
      "risk_class" => risk,
      "evidence" => ["inventory:" <> snapshot["hash"]]
    }
  end

  defp weak_draft(episode, tag, entry, efficacy_records, task_class, now) do
    record =
      Enum.find(efficacy_records, fn rec ->
        rec["artefact_kind"] == entry["kind"] and rec["artefact_id"] == entry["id"]
      end)

    case record && Efficacy.class_view(record, task_class) do
      %{"n" => n} = view when n >= 5 ->
        mean = Efficacy.class_mean(record, task_class, now)

        if mean < 0.5 do
          [
            %{
              "gap_kind" => "weak-capability",
              "capability_tag" => tag,
              "task_shape_ref" => episode["episode_id"],
              "incumbent" => %{
                "artefact_ref" => entry["ref"],
                "efficacy_ref" => "efficacy:#{entry["kind"]}/#{entry["id"]}@#{record["version"]}",
                "class_mean" => mean,
                "class_n" => view["n"]
              },
              "proposed_forge_job" => weak_job(entry),
              "proposed_action" => if(entry["state"] == "kept", do: "host-change", else: "forge"),
              "risk_class" => if(entry["kind"] == "skill", do: "R0", else: "R1"),
              "evidence" => ["efficacy:#{entry["kind"]}/#{entry["id"]}@#{record["version"]}"]
            }
          ]
        else
          []
        end

      _ ->
        []
    end
  end

  defp weak_job(%{"kind" => "skill", "id" => id}) do
    %{
      "kind" => "skill",
      "name" => id,
      "sketch" =>
        "improvement job against the incumbent skill (session evidence in the suggestion)",
      "risk_class" => "R0"
    }
  end

  defp weak_job(%{"state" => "kept"}), do: nil

  defp weak_job(%{"kind" => "tool", "id" => id}) do
    %{
      "kind" => "tool",
      "name" => id,
      "sketch" =>
        "improvement job against the incumbent forged tool (session evidence in the suggestion)",
      "risk_class" => "R1"
    }
  end

  defp weak_job(_entry), do: nil

  defp stale_drafts(episode, consulted_moments, now) do
    Enum.flat_map(consulted_moments, fn moment ->
      reverify = moment["reverify_after"]

      if is_binary(reverify) and reverify < now do
        tag =
          case get_in(moment, ["lesson", "applicability", "capability_tags"]) do
            [first | _] -> first
            _ -> "teachable:" <> (moment["slug"] || moment["moment_id"])
          end

        [
          %{
            "gap_kind" => "stale-lesson",
            "capability_tag" => tag,
            "task_shape_ref" => episode["episode_id"],
            "incumbent" => %{"artefact_ref" => "moment:" <> moment["moment_id"]},
            "proposed_forge_job" => nil,
            "proposed_action" => "review",
            "risk_class" => "R0",
            "evidence" => ["moment:" <> moment["moment_id"], "reverify_after:" <> reverify]
          }
        ]
      else
        []
      end
    end)
  end

  defp refusal_drafts(episode, snapshot) do
    (episode["invocations"] || [])
    |> Enum.filter(fn inv ->
      outcomes = inv["outcomes"] || %{}
      (outcomes["refused"] || 0) > 0
    end)
    |> Enum.flat_map(fn inv ->
      case Inventory.match_tag(snapshot, inv["tool"]) do
        :none -> [missing_draft(episode, snapshot, inv["tool"])]
        {:ok, _entry} -> []
      end
    end)
  end

  @doc "The tool name a missing-capability sketch proposes for a tag (pure): `market-data.read` → `market_data_read`."
  def tool_name_for(tag) do
    name =
      tag
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")

    name = if String.match?(name, ~r/^[a-z]/), do: name, else: "gap_" <> name
    String.slice(name, 0, 64)
  end

  # ------------------------------------------------------------------
  # Raising (live): drafts become continuum nodes

  @doc "The suggestion graph for an episode."
  def graph_id(episode_id), do: "lc-suggest-" <> episode_id

  @doc """
  Detect over one episode and raise every new draft as a
  suggestion node (live). Drafts already raised for this
  episode (same gap kind + capability tag) are not re-raised —
  the close pass re-runs detection over the open pass's episode,
  and the continuum records a gap once. Returns
  `{:ok, [raised]}` where each raised entry carries the draft
  plus `graph_id`, `node_id`, `receipt_id`, `outcome_id`.
  """
  def raise_for_episode(episode, phase \\ :close) do
    if Ledger.enabled?() do
      episode_id = episode["episode_id"]
      snapshot = Inventory.snapshot()
      {:ok, efficacy_records} = Store.list_efficacy()
      moments = consulted_moments(episode)
      drafts = detect(episode, snapshot, efficacy_records, moments, Continuum.iso_now())
      already = already_raised(episode_id)

      fresh =
        Enum.reject(drafts, fn draft ->
          {draft["gap_kind"], draft["capability_tag"]} in already
        end)

      if fresh == [] do
        {:ok, []}
      else
        graph = graph_id(episode_id)

        with :ok <- Store.ensure_tables(),
             :ok <-
               Ledger.register_graph(
                 graph,
                 "Suggestions for episode " <> episode_id,
                 "omega-host-learning"
               ),
             {:ok, snapshot_receipt} <- seed_snapshot(graph, snapshot, phase) do
          raised =
            fresh
            |> Enum.with_index(1)
            |> Enum.map(fn {draft, idx} ->
              raise_one(graph, episode_id, draft, snapshot, snapshot_receipt, idx, phase)
            end)

          {:ok, raised}
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp consulted_moments(episode) do
    shape = episode["task_shape"] || %{}

    (shape["consulted"] || [])
    |> Enum.map(fn
      "moment:" <> id -> id
      id when is_binary(id) -> id
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(fn id ->
      case Store.fetch_teachable(id) do
        {:ok, moment} -> moment
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp already_raised(episode_id) do
    case Ledger.receipts_for_correlation(graph_id(episode_id), 200) do
      {:ok, rows} ->
        rows
        |> Enum.filter(&(&1["tool"] == "learning.suggestion"))
        |> Enum.map(fn row ->
          case Jason.decode(row["detail"] || "") do
            {:ok, payload} -> {payload["gap_kind"], payload["capability_tag"]}
            _ -> nil
          end
        end)
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  end

  defp seed_snapshot(graph, snapshot, phase) do
    id = receipt_id("snap")

    detail =
      Jason.encode!(%{
        "hash" => snapshot["hash"],
        "sources" => snapshot["sources"],
        "tags" => snapshot["tags"],
        "phase" => to_string(phase)
      })

    case Ledger.seed_receipt(id, "learning.inventory_snapshot", "recorded", detail, graph) do
      :ok -> {:ok, id}
      {:error, _} = error -> error
    end
  end

  defp raise_one(graph, _episode_id, draft, snapshot, snapshot_receipt, idx, phase) do
    node_name =
      "suggest-" <>
        slug(draft["gap_kind"]) <>
        "-" <> slug(draft["capability_tag"]) <> "-" <> Integer.to_string(idx)

    node_id = graph <> "/" <> node_name
    receipt = receipt_id("sugg")

    payload =
      Map.merge(draft, %{
        "graph_id" => graph,
        "node_id" => node_id,
        "phase" => to_string(phase),
        "inventory_hash" => snapshot["hash"]
      })

    with :ok <-
           Ledger.seed_receipt(
             receipt,
             "learning.suggestion",
             draft["gap_kind"],
             Jason.encode!(payload),
             graph
           ),
         {:ok, outcome} <-
           Learning.record_outcome(%{
             # The outcome's home is the suggestion graph, not the
             # work episode (the forge's stage-outcome shape): a
             # detector pass must never rewrite the episode's own
             # effective outcome.
             "episode_id" => graph,
             "node_id" => node_id,
             "scorer_kind" => "verifier",
             "scorer_id" => "learning.suggest.detector",
             "verdict" => "pass",
             "evidence_refs" => [
               "ledger://receipts/" <> receipt,
               "ledger://receipts/" <> snapshot_receipt
             ]
           }),
         {:ok, _} <-
           Harness.propose(
             graph,
             node_name,
             "Suggestion: " <> draft["gap_kind"] <> " " <> draft["capability_tag"],
             "omega-host-learning"
           ),
         {:ok, _} <- Harness.activate(node_id),
         {:ok, _} <- Harness.land(node_id, "ledger://receipts/" <> outcome["outcome_id"]) do
      Map.merge(payload, %{
        "receipt_id" => receipt,
        "outcome_id" => outcome["outcome_id"],
        "state" => "landed"
      })
    else
      {:refused, why} ->
        Map.merge(payload, %{"receipt_id" => receipt, "state" => "refused: " <> why})

      {:error, reason} ->
        Map.merge(payload, %{"receipt_id" => receipt, "state" => "error: " <> inspect(reason)})
    end
  end

  # ------------------------------------------------------------------
  # The forge conversion: a suggestion becomes a proposal (§6 → §5)

  @doc """
  Convert one raised suggestion into a forge proposal (live).
  Only drafts whose `proposed_action` is `"forge"` convert —
  R2 gaps are record-only, word-covered gaps propose invoking
  the word, stale gaps propose a review, and each of those
  refusals is returned as itself, not approximated. The forge
  job is built from the sketch: the full contract and
  verification plan are the detector's defaults for the shape
  (a read contract for read tools; the kind's full check list),
  refined at the forge's write stage, never here. R0 jobs land
  their propose stage on the forge validator; R1 jobs return
  `{:gated, _}` with the propose gate open. Either way the
  conversion is ledgered against the suggestion node.
  """
  def to_forge_proposal(suggestion) do
    cond do
      suggestion["proposed_action"] != "forge" ->
        {:error, {:not_forgeable, suggestion["proposed_action"]}}

      not is_map(suggestion["proposed_forge_job"]) ->
        {:error, :no_sketch}

      true ->
        job = forge_job(suggestion)

        case Forge.propose_job(job) do
          {:ok, _} = ok ->
            note_conversion(suggestion, job, "proposed")
            ok

          {:gated, _} = gated ->
            note_conversion(suggestion, job, "gated")
            gated

          {:error, _} = error ->
            error
        end
    end
  end

  defp forge_job(suggestion) do
    sketch = suggestion["proposed_forge_job"]
    tag = suggestion["capability_tag"]
    episode_id = suggestion["task_shape_ref"]
    answers_gap = "suggestion:" <> (suggestion["node_id"] || suggestion["graph_id"] || episode_id)

    case sketch["kind"] do
      "skill" ->
        %{
          "kind" => "skill",
          "name" => sketch["name"],
          "capability" =>
            "Improvement of the incumbent skill #{sketch["name"]}: its per-class efficacy for the suggesting episode's task class fell below the §6.1 weak-capability line.",
          "answers_gap" => answers_gap,
          "risk_class" => sketch["risk_class"] || "R0",
          "contract" => %{
            "frontmatter" => %{
              "name" => sketch["name"],
              "description" =>
                "Improved under a §6 weak-capability suggestion from episode #{episode_id}: the incumbent's measured efficacy, not preference, is the reason for the revision."
            },
            "body_outline" => [
              "what the efficacy evidence shows about the incumbent",
              "the revised procedure",
              "how the revision is verified"
            ]
          },
          "verification_plan" => Forge.Spec.skill_checks()
        }

      _tool ->
        %{
          "kind" => "tool",
          "name" => sketch["name"],
          "capability" =>
            "Answer the #{tag} capability gap detected in episode #{episode_id}: the inventory held no artefact for this tag when the episode needed it.",
          "answers_gap" => answers_gap,
          "risk_class" => sketch["risk_class"] || suggestion["risk_class"] || "R0",
          "category" => category_for(suggestion),
          "contract" => %{
            "inputs" => [%{"name" => "query", "type" => "string"}],
            "outputs" => [%{"name" => "results", "type" => "list"}]
          },
          "verification_plan" => Forge.Spec.tool_checks()
        }
    end
  end

  defp category_for(suggestion) do
    tag = String.downcase(suggestion["capability_tag"] || "")

    cond do
      String.contains?(tag, ".send") ->
        "send"

      String.contains?(tag, ".deploy") ->
        "deploy"

      String.contains?(tag, ".execute") ->
        "execute"

      String.contains?(tag, ".write") or String.contains?(tag, ".create") or
          String.contains?(tag, ".update") ->
        "write"

      true ->
        "read"
    end
  end

  defp note_conversion(suggestion, job, how) do
    if Ledger.enabled?() do
      Ledger.seed_receipt(
        receipt_id("s2f"),
        "learning.suggestion.forge_proposal",
        how,
        Jason.encode!(%{
          "suggestion_node" => suggestion["node_id"],
          "forge_graph" => Forge.graph_id(job),
          "job_name" => job["name"],
          "risk_class" => job["risk_class"]
        }),
        suggestion["graph_id"] || ""
      )
    end

    :ok
  end

  # ------------------------------------------------------------------
  # The episode seams (fail-soft by design)

  @doc "Episode-open hook (§6.1): detect over the opening episode's shape. Fail-soft — returns the raise result or an error tuple, never raises."
  def on_episode_open(episode) do
    safe(fn -> raise_for_episode(episode, :open) end)
  end

  @doc "Episode-close hook (§6.1 + §1.3.3): detect over the closed episode, invocations and consulted moments included. Fail-soft."
  def on_episode_close(episode) do
    safe(fn -> raise_for_episode(episode, :close) end)
  end

  defp safe(fun) do
    fun.()
  rescue
    error -> {:error, {:suggest_hook_failed, Exception.message(error)}}
  end

  defp slug(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 48)
  end

  defp receipt_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
