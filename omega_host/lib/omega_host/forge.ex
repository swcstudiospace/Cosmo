defmodule OmegaHost.Forge do
  @moduledoc """
  The tool-forge (Learning Continuum design §5) — how the SI
  writes tools and skills, as a continuum graph per artefact:
  `lc-forge-<kind>-<name>`, born `evidence_policy: "outcome-typed"`
  (amendment A-1 applies from birth), whose nodes are the pipeline
  stages of the Factory-formalism spec (`OmegaHost.Forge.Spec`):

      propose → write → verify → register (shadow) → promote / retire

  Discipline, wired in code:

    * a malformed job is rejected by write-time validation before
      any graph exists (§5.2);
    * R1/R2 jobs gate at `propose` — the write stage cannot open
      until the gate is answered (§6.3); R0 proceeds;
    * candidate iteration inside `write`/`verify` rides the
      autoresearch run ledger (`OmegaHost.Forge.Runs`) on the
      candidate's own git repo in the forge staging area —
      commit-on-keep, reset-on-discard, never on the programme
      branch (§5.3);
    * `verify` LANDs only on the deterministic verifier's outcome
      (§5.1) — the model proposes; deterministic evidence disposes;
    * `register` puts a tool in **shadow** behind its §7.4 category
      gate: discoverable, invocable only through the trial path,
      §7.4-per-use (§5.4). A skill's registration completes in
      Substrate's propose→PR pipeline (human merge) — the host leg
      registers it in shadow and **holds** the register node on
      that named external gate;
    * `promote` and `retire` are GATE nodes over evidence
      (the shadow outcome set + the efficacy record). Nothing
      auto-promotes; retirement is never automatic (§2.4, Q6).

  Stage outcomes cite the stage node (`node_id`) and the forge
  graph (`episode_id` = graph id); `artefact_ref` credit begins at
  `register`, where the artefact's efficacy record is born (§5.1's
  birth rule) — pre-registration stages earn the artefact no
  credit, only evidence.
  """

  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Harness
  alias OmegaHost.Learning
  alias OmegaHost.Learning.{Efficacy, Outcome}
  alias OmegaHost.Learning.Store, as: LStore
  alias OmegaHost.Forge.{Registry, Runs, Spec, Store, Verifier}
  alias OmegaHost.Telemetry

  @max_verify_entries 3

  # ------------------------------------------------------------------
  # Forge area layout

  @doc "The forge area root (staging, promoted artefacts, forged skills)."
  def root do
    Application.get_env(:omega_host, __MODULE__, [])
    |> Keyword.get(:root)
    |> case do
      nil -> System.get_env("OMEGA_FORGE_ROOT") || Path.join(System.user_home!(), ".omega-forge")
      root -> root
    end
  end

  def staging_root, do: Path.join(root(), "staging")
  def promoted_root, do: Path.join(root(), "promoted")
  def skills_root, do: Path.join(root(), "skills")

  @doc "The staging directory of one forge graph's candidate."
  def staging_dir(graph_id), do: Path.join(staging_root(), graph_id)

  @doc "The forge graph id for a job: `lc-forge-<kind>-<name>`."
  def graph_id(%{"kind" => kind, "name" => name}), do: "lc-forge-" <> kind <> "-" <> name

  def stage_node(graph_id, stage), do: graph_id <> "/" <> stage

  # ------------------------------------------------------------------
  # Pure stage logic (unit-tested)

  @doc """
  Stage-order guard (pure): may `stage` open, given the stage
  nodes' current states? The pipeline is linear with one branch —
  `retire` joins from `register` like `promote` does.
  """
  def stage_ready?(states, stage) do
    case stage do
      "propose" -> true
      "write" ->
        states["propose"] == "landed" and states["verify"] != "landed" and
          states["register"] != "landed"
      "verify" -> states["write"] == "active"
      "register" -> states["verify"] == "landed"
      "promote" -> states["register"] == "landed"
      "retire" -> states["register"] == "landed"
      _ -> false
    end
  end

  @doc """
  The promote gate's evidence assessment (pure, §5.1): at least
  **3 shadow episodes with scored outcomes** (outcomes about the
  artefact, scored at or after its shadow registration), and the
  artefact's efficacy `established` (§2.4: own `n >= 5`) — or the
  gate actor's explicit waiver, ledgered by the caller.
  """
  def assess_promotion(outcomes, efficacy_rec, waiver, registered_at) do
    scored =
      outcomes
      |> Enum.filter(&Outcome.scored?/1)
      |> Enum.filter(&(is_nil(registered_at) or (&1["scored_at"] || "") >= registered_at))

    established = is_number(efficacy_rec["n"]) and efficacy_rec["n"] >= 5

    evidence = %{
      "shadow_outcomes" => Enum.map(scored, & &1["outcome_id"]),
      "shadow_count" => length(scored),
      "efficacy_n" => efficacy_rec["n"],
      "efficacy_state" => efficacy_rec["state"],
      "established" => established,
      "waiver" => nil
    }

    cond do
      length(scored) < 3 ->
        {:error, :insufficient_shadow_outcomes, evidence}

      established ->
        {:ok, evidence}

      valid_waiver?(waiver) ->
        {:ok, %{evidence | "waiver" => waiver}}

      true ->
        {:error, :waiver_required, evidence}
    end
  end

  defp valid_waiver?(waiver) do
    is_map(waiver) and is_binary(waiver["by"]) and String.trim(waiver["by"] || "") != "" and
      is_binary(waiver["reason"]) and String.trim(waiver["reason"] || "") != ""
  end

  # ------------------------------------------------------------------
  # propose (§5.1)

  @doc """
  Open a forge job: validate the pipeline spec and the job
  (write-time validation — a malformed job is refused, with the
  refusal ledgered, before any graph or code exists), register the
  forge graph born outcome-typed, propose the six stage nodes, and
  land `propose` — directly for R0 (the validator is the stage's
  deterministic verifier), through the HITL gate for R1/R2
  (§6.3: the gate is answered before `write` may open).
  """
  def propose_job(job, _opts \\ []) do
    with {:ok, _} <- Spec.validate_pipeline(Spec.pipeline()),
         {:ok, job} <- Spec.validate_job(job) do
      if Ledger.enabled?() do
        do_propose(job)
      else
        {:error, :ledger_disabled}
      end
    else
      {:error, errors} when is_list(errors) ->
        refuse_proposal(job, errors)
        {:error, errors}

      {:error, _} = error ->
        error
    end
  end

  defp refuse_proposal(job, errors) do
    if Ledger.enabled?() do
      graph_id = if is_binary(job["kind"]) and is_binary(job["name"]), do: graph_id(job), else: "lc-forge-invalid"

      seed(
        "fref",
        "learning.forge.propose",
        "refused",
        Jason.encode!(%{"job" => job, "errors" => errors}),
        graph_id
      )
    end

    :ok
  end

  defp do_propose(job) do
    graph_id = graph_id(job)

    with :ok <- Store.ensure_tables(),
         :ok <- LStore.ensure_tables(),
         :ok <- Ledger.register_graph(graph_id, "Forge #{job["kind"]} #{job["name"]}", "omega-forge"),
         :ok <- LStore.declare_policy(graph_id, "outcome-typed"),
         {:ok, spec_id} <- seed("fspec", "learning.forge.spec", "recorded", Jason.encode!(job), graph_id),
         {:ok, val_id} <-
           seed("fval", "learning.forge.validate", "pass", "Factory write-time validation passed (spec + job)", graph_id),
         :ok <- propose_stage_nodes(graph_id) do
      evidence = ["ledger://receipts/" <> spec_id, "ledger://receipts/" <> val_id]
      node = stage_node(graph_id, "propose")

      # Re-proposal of an existing job (the graph is
      # one-per-artefact): the proposal already stands — answer
      # with its current state instead of re-driving the
      # machine, whose ACTIVATE from `landed` is refused by
      # design. (Wave 6: the session review re-proposes a
      # candidate on every pass over the history; the first
      # version of this code crashed that pass with a
      # MatchError.)
      case Harness.node(node) do
        {:ok, %{"state" => "landed"}} ->
          {:ok, %{"graph_id" => graph_id, "stage" => "propose", "state" => "landed", "already_proposed" => true}}

        {:ok, %{"state" => "gated"}} ->
          {:gated, %{"graph_id" => graph_id, "stage" => "propose", "node_id" => node, "already_proposed" => true}}

        _ ->
          do_propose_fresh(job, graph_id, node, evidence)
      end
    end
  end

  defp do_propose_fresh(job, graph_id, node, evidence) do
    with {:ok, _} <- Harness.activate(node) do
      if (job["risk_class"] || "R0") == "R0" do
        with {:ok, outcome} <-
               record_stage_outcome(graph_id, "propose", "verifier", "forge-spec-validator", "pass", evidence),
             {:ok, _} <- Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"]) do
          {:ok, %{"graph_id" => graph_id, "stage" => "propose", "state" => "landed", "outcome_id" => outcome["outcome_id"]}}
        end
      else
        question =
          "Forge propose gate (#{job["risk_class"]}): approve opening the write stage for " <>
            "#{job["kind"]} #{job["name"]} (capability: #{job["capability"]})?"

        case Harness.gate(node, question) do
          {:ok, gated} ->
            {:gated, %{"graph_id" => graph_id, "stage" => "propose", "node_id" => node, "relay_receipt" => gated["relay_receipt"]}}

          other ->
            other
        end
      end
    end
  end

  defp propose_stage_nodes(graph_id) do
    Enum.reduce_while(Spec.stage_names(), :ok, fn stage, :ok ->
      case Harness.propose(graph_id, stage, "Forge stage: " <> stage, "omega-forge") do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
        {:refused, why} -> {:halt, {:error, why}}
      end
    end)
  end

  @doc "Consume the propose gate's answer (R1/R2 jobs): approve lands `propose`; reject leaves it held."
  def approve_propose(graph_id, decision, note \\ "") do
    node = stage_node(graph_id, "propose")

    case Harness.answer_gate(node, decision, note) do
      {:ok, _} ->
        if decision == "approve" do
          with {:ok, ref} <- answer_receipt_ref(node),
               {:ok, outcome} <-
                 record_stage_outcome(graph_id, "propose", "gate", "hitl-relay/forge-propose", "pass", [ref]),
               {:ok, _} <- Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"]) do
            {:ok, %{"graph_id" => graph_id, "stage" => "propose", "state" => "landed", "outcome_id" => outcome["outcome_id"]}}
          end
        else
          {:held, %{"graph_id" => graph_id, "stage" => "propose", "state" => "held"}}
        end

      other ->
        other
    end
  end

  # ------------------------------------------------------------------
  # write (§5.1) + the autoresearch iteration (§5.3)

  @doc """
  Stage a candidate: write its files into the forge staging area
  (the candidate's own git repo — initialised here), activate the
  `write` node, and ledger the artefact receipt (the artefact + its
  content hash, §5.1's write evidence). Iteration is separate acts:
  `keep/2` commits a candidate, `discard/2` resets it.
  """
  def write(graph_id, files, _opts \\ []) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "write"),
         :ok <- require_not_verified(graph_id) do
      case validate_file_set(job, files) do
        :ok ->
          dir = Path.expand(staging_dir(graph_id))

          # Re-check every path component immediately before
          # writing it: a symlink planted after validate_file_set/2
          # (as a parent component or the staging root itself)
          # refuses the write instead of being followed (F-88).
          write_result =
            Enum.reduce_while(files, :ok, fn {rel, content}, :ok ->
              path = Path.join(dir, rel)

              cond do
                symlinked_component?(dir, rel) ->
                  {:halt, {:error, "candidate path escapes staging via a symlinked component: #{rel}"}}

                true ->
                  File.mkdir_p!(dir)
                  File.mkdir_p!(Path.dirname(path))

                  if symlinked_component?(dir, rel) do
                    {:halt, {:error, "candidate path escapes staging via a symlinked component: #{rel}"}}
                  else
                    File.write!(path, content)
                    {:cont, :ok}
                  end
              end
            end)

          with :ok <- write_result,
               # A pre-existing .git with no kept commit is untrusted
               # candidate-controlled metadata (hooks/config git
               # executes): replace it with a fresh forge-owned repo.
               # A repo holding a kept commit is forge history from
               # earlier iterations of this candidate — re-initialising
               # it would destroy the history discard/2 resets to.
               :ok <- (ensure_candidate_repo(dir); :ok),
               :ok <-
                 if(states["write"] == "proposed",
                   do: activate_or_error(stage_node(graph_id, "write")),
                   else: :ok) do
            ref = Verifier.candidate_ref(dir)

            with {:ok, receipt_id} <-
                   seed(
                     "fart",
                     "learning.forge.artefact",
                     "staged",
                     Jason.encode!(%{"candidate_ref" => ref, "files" => files |> Map.keys() |> Enum.sort()}),
                     graph_id
                   ) do
              {:ok, %{"candidate_ref" => ref, "dir" => dir, "artefact_receipt" => receipt_id}}
            end
          end

        {:error, _} = error ->
          error
      end
    end
  end

  defp validate_file_set(job, files) do
    cond do
      not is_map(files) or files == %{} ->
        {:error, "the candidate file set is empty"}

      Enum.any?(Map.keys(files), &bad_candidate_path?/1) ->
        {:error, "candidate paths must be relative, inside the staging area, and carry no .git component"}

      Enum.any?(Map.values(files), fn content ->
        not (is_binary(content) or (is_list(content) and valid_iodata?(content)))
      end) ->
        {:error, "candidate file contents must be binary or iodata"}

      job["kind"] == "tool" and not Map.has_key?(files, job["name"] <> ".ex") ->
        {:error, "a tool candidate must stage its module file #{job["name"]}.ex"}

      job["kind"] == "skill" and not Map.has_key?(files, "SKILL.md") ->
        {:error, "a skill candidate must stage SKILL.md"}

      true ->
        if symlink_escape?(job, files) do
          {:error, "candidate path escapes staging via a symlinked component"}
        else
          :ok
        end
    end
  end

  # True when the staging dir itself or any existing component of
  # `rel` under it (each parent, and the final path when present)
  # is a symlink. Checked at validation and re-checked at write
  # time, immediately before mkdir/write, so a symlink planted
  # between the two checks is refused rather than followed.
  defp symlinked_component?(dir, rel) do
    staging_is_symlink? =
      match?({:ok, %File.Stat{type: :symlink}}, File.lstat(dir))

    component_is_symlink? =
      rel
      |> String.split("/")
      |> Enum.scan(dir, fn part, acc_dir -> Path.join(acc_dir, part) end)
      |> Enum.any?(fn p ->
        match?({:ok, %File.Stat{type: :symlink}}, File.lstat(p))
      end)

    staging_is_symlink? or component_is_symlink?
  end

  defp symlink_escape?(job, files) do
    dir = Path.expand(staging_dir(graph_id(job)))

    Enum.any?(Map.keys(files), fn rel ->
      target = Path.expand(Path.join(dir, rel))
      prefix_ok? = String.starts_with?(target, dir <> "/")
      not prefix_ok? or symlinked_component?(dir, rel)
    end)
  end

  @doc """
  Keep the staged candidate (§5.3): commit it on the candidate's
  own git repo and record the run in the autoresearch ledger.
  `metric` = %{"metric_name", "metric_value", "direction"} — a
  measurement the caller actually took (e.g. the candidate's test
  count, via `OmegaHost.Forge.Verifier.candidate_tests/1`).
  """
  def keep(graph_id, metric), do: settle_candidate(graph_id, metric, "keep")

  @doc """
  Discard the staged candidate (§5.3): reset the candidate's repo
  to its last kept commit (untracked candidate files are cleaned)
  and record the run. The discard is the caller's act — inside the
  forge sandbox a proposed discard costs nothing (§5.3).
  """
  def discard(graph_id, metric) do
    with {:ok, dir} <- confined_staging_dir(graph_id),
         {:ok, job} <- job_for(graph_id),
         {:ok, _probe} <- validate_metric(graph_id, job, metric),
         {:ok, ref_before_reset} <- {:ok, Verifier.candidate_ref(dir)},
         :ok <- reset_candidate(dir) do
      settle_candidate(graph_id, metric, "discard", ref_before_reset)
    end
  end

  # Before the first keep HEAD is unborn: reset --hard HEAD fails.
  # Skip the reset then; cleaning untracked files is the discard.
  defp reset_candidate(dir) do
    case git(dir, ["rev-parse", "--verify", "-q", "HEAD"]) do
      {:ok, _} ->
        with {:ok, _} <- git(dir, ["reset", "--hard", "-q", "HEAD"]),
             {:ok, _} <- git(dir, ["clean", "-fdq"]),
             do: :ok

      {:error, _} ->
        with {:ok, _} <- git(dir, ["clean", "-fdq"]), do: :ok
    end
  end

  defp ensure_candidate_repo(dir) do
    git_dir = Path.join(dir, ".git")

    kept? =
      File.dir?(git_dir) and
        match?({:ok, _}, git(dir, ["rev-parse", "--verify", "-q", "HEAD"]))

    if kept? do
      {:ok, _} = git(dir, ["init", "-q"])
      :ok
    else
      if File.exists?(git_dir), do: File.rm_rf!(git_dir)
      {:ok, _} = git(dir, ["init", "-q"])
      :ok
    end
  end

  defp bad_candidate_path?(path) when is_binary(path) do
    String.starts_with?(path, "/") or String.contains?(path, "\\") or
      Enum.any?(String.split(path, "/"), &(&1 in ["", "..", ".git"]))
  end

  defp bad_candidate_path?(_path), do: true

  defp valid_iodata?(iodata) when is_list(iodata),
    do: Enum.all?(iodata, &valid_iodata?/1)

  defp valid_iodata?(byte) when is_integer(byte), do: byte in 0..255
  defp valid_iodata?(bin) when is_binary(bin), do: true
  defp valid_iodata?(_other), do: false

  defp maybe_commit(_dir, _job, "discard"), do: :ok

  defp maybe_commit(dir, job, _verdict) do
    with {:ok, status} <- git(dir, ["status", "--porcelain"]) do
      if String.trim(status) == "" do
        :ok
      else
        with {:ok, _} <- git(dir, ["add", "-A"]),
             {:ok, _} <-
               git(dir, [
                 "-c",
                 "user.email=forge@omega-host.local",
                 "-c",
                 "user.name=omega-forge",
                 "commit",
                 "-q",
                 "-m",
                 "forge candidate: " <> job["name"]
               ]),
             do: :ok
      end
    end
  end

  defp settle_candidate(graph_id, metric, verdict, ref_override \\ nil) do
    # Validate the metric and the full run record BEFORE any
    # commit: an invalid metric (or a non-map metric) must leave
    # the candidate uncommitted with no run-ledger row, exactly
    # as discard/2 already validated first.
    with {:ok, job} <- job_for(graph_id),
         {:ok, _probe} <- validate_metric(graph_id, job, metric) do
      dir = staging_dir(graph_id)

      probe_run =
        Runs.new_run(%{
          "graph_id" => graph_id,
          "artefact" => job["name"],
          "candidate_ref" => ref_override || Verifier.candidate_ref(dir),
          "metric_name" => metric["metric_name"],
          "metric_value" => metric["metric_value"],
          "direction" => metric["direction"] || "higher",
          "verdict" => verdict,
          "commit_ref" => nil
        })

      with {:ok, _validated} <- Runs.validate(probe_run),
           :ok <- maybe_commit(dir, job, verdict) do
        commit_ref =
          case git(dir, ["rev-parse", "HEAD"]) do
            {:ok, out} -> String.trim(out)
            {:error, _} -> nil
          end

        run = Map.put(probe_run, "commit_ref", commit_ref)

        with :ok <-
               if(verdict == "keep" and not (is_binary(commit_ref) and commit_ref != ""),
                 do: {:error, {:keep_without_commit, graph_id}},
                 else: :ok
               ),
             {:ok, run} <- Runs.validate(run),
             :ok <- Store.insert_run(run),
             {:ok, _} <-
               seed("frun", "learning.forge.run", verdict, Jason.encode!(run), graph_id) do
          {:ok, run}
        end
      end
    end
  end

  # ------------------------------------------------------------------
  # verify (§5.1)

  @doc """
  Run the job's verification plan against the staged candidate
  (the deterministic join, `OmegaHost.Forge.Verifier`), record the
  verifier outcome, and — on pass — land `write` and `verify` on
  that outcome (A-1). On fail, both nodes stay active and the
  candidate may iterate (the spec's bounded cycle: at most
  #{@max_verify_entries} verify entries; beyond that the stage
  holds for an owner decision).
  """
  def verify(graph_id, _opts \\ []) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "verify") do
      attempts = count_receipts(graph_id, "learning.forge.verify")

      if attempts >= @max_verify_entries do
        reason = "verify attempts exhausted (spec max_entries=#{@max_verify_entries}) — owner decision required"
        _ = Harness.hold(stage_node(graph_id, "write"), reason)
        _ = Harness.hold(stage_node(graph_id, "verify"), reason)
        {:error, :verify_attempts_exhausted}
      else
        if states["verify"] == "proposed" do
          _ = Harness.activate(stage_node(graph_id, "verify"))
        end

        report = safe_verify_candidate(job, staging_dir(graph_id))

        {:ok, report_id} =
          seed("fver", "learning.forge.verify", report["verdict"], Jason.encode!(report), graph_id)

        {:ok, outcome} =
          record_stage_outcome(graph_id, "verify", "verifier", "forge-verify", report["verdict"], [
            "ledger://receipts/" <> report_id
          ])

        run =
          Runs.new_run(%{
            "graph_id" => graph_id,
            "artefact" => job["name"],
            "candidate_ref" => report["candidate_ref"],
            "metric_name" => "verify_checks_passed",
            "metric_value" => Enum.count(report["checks"], &(&1["status"] == "pass")),
            "direction" => "higher",
            "verdict" => if(report["verdict"] == "pass", do: "keep", else: "proposed-discard"),
            "commit_ref" => nil
          })

        with {:ok, _} <- Runs.validate(run),
             :ok <- Store.insert_run(run) do
          if report["verdict"] == "pass" do
            ref = "ledger://receipts/" <> outcome["outcome_id"]

            with :ok <- land_or_error(stage_node(graph_id, "write"), ref),
                 :ok <- land_or_error(stage_node(graph_id, "verify"), ref) do
              {:ok, outcome, report}
            end
          else
            {:verify_failed, outcome, report}
          end
        end
      end
    end
  end

  # ------------------------------------------------------------------
  # register (§5.1) — shadow

  @doc """
  Register a verified candidate in **shadow**.

  Tool: the register node is gated on the tool's §7.4 category
  (the answer completes registration — `register_answer/3`).

  Skill: the host leg completes here — the candidate is filed in
  the forge skills area and the registry in shadow — and the
  register node is **held** on the design's external gate: a
  skill's registration completes in Substrate's propose→PR
  pipeline, merged by a human (§5.1). Held is a state, not a
  failure; the handoff receipt names the gate.
  """
  def register(graph_id, _opts \\ []) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "register"),
         {:ok, verified_ref} <- verified_ref_for(graph_id),
         :ok <- ensure_stage_active(graph_id, "register", states) do
      node = stage_node(graph_id, "register")

      if job["kind"] == "skill" do
        dir = staging_dir(graph_id)
        target = Path.join([skills_root(), job["name"], "SKILL.md"])
        File.mkdir_p!(Path.dirname(target))
        File.cp!(Path.join(dir, "SKILL.md"), target)

        now = OmegaHost.Continuum.iso_now()

        :ok =
          Store.upsert_registry(%{
            "artefact_kind" => "skill",
            "artefact_id" => job["name"],
            "version" => job["version"],
            "state" => "shadow",
            "graph_id" => graph_id,
            "category" => job["category"],
            "risk_class" => job["risk_class"] || "R0",
            "content_sha256" => verified_ref,
            "note" =>
              "host leg registered in shadow; registration completes in Substrate's propose→PR pipeline (human merge) — design §5.1",
            "registered_at" => now,
            "updated_at" => now
          })

        :ok = birth_efficacy(job)

        {:ok, handoff_id} =
          seed(
            "fhand",
            "learning.forge.skill_handoff",
            "pending-external-gate",
            "skill #{job["name"]} filed at #{target}; registration completes in Substrate's propose→PR pipeline (human merge)",
            graph_id
          )

        case Harness.hold(
               node,
               "pending external gate: skill registration completes in Substrate's propose→PR pipeline (human merge) — design §5.1"
             ) do
          {:ok, _} ->
            {:held_external_gate,
             %{
               "graph_id" => graph_id,
               "node_id" => node,
               "stage" => "register",
               "state" => "held",
               "registry_state" => "shadow",
               "handoff_receipt" => handoff_id,
               "external_handoff_receipt" => handoff_id
             }}

          other ->
            other
        end
      else
        question =
          "§7.4 registration (category #{job["category"]}, risk #{job["risk_class"] || "R0"}): register forged tool " <>
            "#{job["name"]} v#{job["version"]} in SHADOW — discoverable in the forge registry, invocable only " <>
            "through the forge trial path, §7.4-per-use until promotion. Approve?"

        case Harness.gate(node, question) do
          {:ok, gated} -> {:gated, %{"graph_id" => graph_id, "node_id" => node, "relay_receipt" => gated["relay_receipt"]}}
          other -> other
        end
      end
    end
  end

  @doc "Consume the register gate's answer (tools): approve registers in shadow and lands the stage; reject leaves it held, unregistered."
  def register_answer(graph_id, decision, note \\ "") do
    with {:ok, job} <- job_for(graph_id),
         :ok <-
           case {decision, verified_ref_for(graph_id)} do
             {"approve", {:ok, _}} -> :ok
             {"approve", {:error, _} = error} -> error
             _other -> :ok
           end do
      node = stage_node(graph_id, "register")

      case Harness.answer_gate(node, decision, note) do
        {:ok, _} ->
          if decision == "approve" do
            with {:ok, verified_ref} <- verified_ref_for(graph_id),
                 {:ok, ref} <- answer_receipt_ref(node),
                 {:ok, outcome} <-
                   record_stage_outcome(graph_id, "register", "gate", "hitl-relay/§7.4-register", "pass", [ref]),
                 {:ok, _} <-
                   Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"]) do
              now = OmegaHost.Continuum.iso_now()

              :ok =
                Store.upsert_registry(%{
                  "artefact_kind" => "tool",
                  "artefact_id" => job["name"],
                  "version" => job["version"],
                  "state" => "shadow",
                  "graph_id" => graph_id,
                  "category" => job["category"],
                  "risk_class" => job["risk_class"] || "R0",
                  "content_sha256" => verified_ref,
                  "note" => "registered in shadow behind its §7.4 category gate",
                  "registered_at" => now,
                  "updated_at" => now
                })

              :ok = birth_efficacy(job)

              {:ok,
               %{
                 "graph_id" => graph_id,
                 "stage" => "register",
                 "state" => "landed",
                 "registry_state" => "shadow",
                 "outcome_id" => outcome["outcome_id"]
               }}
            end
          else
            {:held, %{"graph_id" => graph_id, "stage" => "register", "state" => "held"}}
          end

        other ->
          other
      end
    end
  end

  # ------------------------------------------------------------------
  # Trial path (§5.1 register / §5.4)

  @doc """
  Invoke a **shadow** artefact through the forge's trial path —
  the only way a shadow artefact runs. Every trial invocation
  ledgers telemetry under the caller's correlation and counts
  against the artefact's `n_shadow` (§2.1), exactly like any
  artefact's invocations are ledgered (K13).
  """
  def trial_invoke(artefact_id, args \\ %{}, correlation \\ "") do
    case Store.registry_for(artefact_id) do
      {:ok, %{"state" => "shadow"} = row} ->
        result =
          if row["artefact_kind"] == "skill" do
            trial_skill(row, correlation)
          else
            trial_tool(row, args, correlation)
          end

        bump_shadow(row)
        result

      {:ok, %{"state" => state}} ->
        {:error, {:not_in_shadow, state}}

      :none ->
        {:error, :not_registered}

      {:error, _} = error ->
        error
    end
  end

  defp trial_tool(row, args, correlation) do
    result =
      case require_registered_candidate(row, row["graph_id"]) do
        :ok -> Verifier.trial_candidate(staging_dir(row["graph_id"]), row["artefact_id"], args)
        {:error, _} = error -> error
      end

    outcome = case result do {:ok, _} -> "ok"; {:error, _} -> "error" end

    if Ledger.enabled?() do
      Telemetry.record(row["artefact_id"], outcome, "forge trial (shadow)", correlation)
    end

    result
  end

  defp trial_skill(row, correlation) do
    case require_registered_candidate(row, row["graph_id"]) do
      :ok -> trial_skill_checked(row, correlation)
      {:error, _} = error -> error
    end
  end

  defp trial_skill_checked(row, correlation) do
    path = Path.join([skills_root(), row["artefact_id"], "SKILL.md"])
    skills_dir = Path.join(skills_root(), row["artefact_id"])
    staged_path = Path.join(staging_dir(row["graph_id"]), "SKILL.md")

    case File.read(path) do
      {:ok, content} ->
        if skill_content_matches_registry?(row, skills_dir, staged_path, content) do
          {:ok, _} = Learning.record_skill_invocation(row["artefact_id"], correlation)

          {:ok,
           %{
             "skill" => row["artefact_id"],
             "loaded" => true,
             "sha256" => :crypto.hash(:sha256, content) |> Base.encode16(case: :lower),
             "bytes" => byte_size(content)
           }}
        else
          {:error,
           {:skill_content_mismatch, row["artefact_id"], row["content_sha256"],
            Verifier.candidate_ref(skills_dir)}}
        end

      {:error, reason} ->
        {:error, "forged skill unreadable: #{inspect(reason)}"}
    end
  end

  # The skills-area bytes are the registered skill only if they
  # still match the registry row: as a candidate ref over the
  # skills area, as the raw file sha256, or byte-for-byte against
  # the staged SKILL.md the registry hash covers. A replaced
  # skills-area SKILL.md is never reported as the registered skill.
  defp skill_content_matches_registry?(row, skills_dir, staged_path, content) do
    expected = row["content_sha256"]

    staged =
      case File.read(staged_path) do
        {:ok, bytes} -> bytes
        _ -> nil
      end

    cond do
      is_binary(expected) and expected != "" ->
        Verifier.candidate_ref(skills_dir) == expected or
          (:crypto.hash(:sha256, content) |> Base.encode16(case: :lower)) == expected or
          content == staged

      true ->
        staged != nil and content == staged
    end
  end

  defp bump_shadow(row) do
    case LStore.fetch_efficacy(row["artefact_kind"], row["artefact_id"], row["version"]) do
      {:ok, rec} ->
        LStore.upsert_efficacy(
          Map.merge(rec, %{
            "n_shadow" => (rec["n_shadow"] || 0) + 1,
            "last_used_at" => OmegaHost.Continuum.iso_now()
          })
        )

      _ ->
        :ok
    end
  end

  # ------------------------------------------------------------------
  # promote (§5.1) — a GATE over the shadow evidence

  @doc """
  Open the promote gate: assess the shadow evidence
  (`assess_promotion/4` — ≥3 scored shadow outcomes; efficacy
  established or the gate actor's ledgered waiver), then gate the
  promote node on it. The answer completes promotion
  (`promote_answer/3`). Nothing auto-promotes, at any risk class.
  """
  def promote(graph_id, opts \\ []) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "promote"),
         {:ok, row} <- registry_row(graph_id, job),
         :ok <- require_registered_candidate(row, graph_id) do
      if row["state"] != "shadow" do
        {:error, {:not_in_shadow, row["state"]}}
      else
        {:ok, outcomes} = Store.outcomes_for_artefact(job["name"])
        outcomes = bound_shadow_outcomes(outcomes, job, row)

        efficacy =
          case LStore.fetch_efficacy(job["kind"], job["name"], job["version"]) do
            {:ok, rec} -> rec
            _ -> Efficacy.new(job["kind"], job["name"], job["version"])
          end

        case assess_promotion(outcomes, efficacy, opt(opts, :waiver), row["registered_at"]) do
          {:error, reason, evidence} ->
            {:error, {reason, evidence}}

          {:ok, evidence} ->
            if evidence["waiver"] do
              {:ok, _} =
                seed(
                  "fwav",
                  "learning.forge.promote_waiver",
                  "waived",
                  Jason.encode!(evidence["waiver"]),
                  graph_id
                )
            end

            node = stage_node(graph_id, "promote")

            with :ok <- ensure_stage_active(graph_id, "promote", states) do
            question =
              "Promote forged #{job["kind"]} #{job["name"]} v#{job["version"]} out of shadow? " <>
                "Shadow evidence: #{evidence["shadow_count"]} scored outcomes #{inspect(evidence["shadow_outcomes"])}; " <>
                "efficacy n=#{evidence["efficacy_n"]} (#{evidence["efficacy_state"]})" <>
                if(evidence["waiver"], do: "; established threshold waived by #{evidence["waiver"]["by"]}: #{evidence["waiver"]["reason"]}", else: "") <>
                ". Promotion makes it invocable on the production path under its §7.4 category (#{job["category"]})."

            case Harness.gate(node, question) do
              {:ok, gated} ->
                {:gated, %{"graph_id" => graph_id, "node_id" => node, "relay_receipt" => gated["relay_receipt"], "evidence" => evidence}}

              other ->
                other
            end
            end
        end
      end
    end
  end

  @doc "Consume the promote gate's answer: approve copies the artefact to the promoted area, flips the registry, and lands the stage on the gate outcome."
  def promote_answer(graph_id, decision, note \\ "") do
    with {:ok, job} <- job_for(graph_id),
         {:ok, row} <- registry_row(graph_id, job),
         :ok <- require_shadow(row),
         :ok <- require_registered_candidate(row, graph_id),
         :ok <-
           if(decision == "approve",
             do: reassess_promotion(graph_id, job, row),
             else: :ok) do
      node = stage_node(graph_id, "promote")

      case Harness.answer_gate(node, decision, note) do
        {:ok, _} ->
          if decision == "approve" do
            with {:ok, fresh_row} <- registry_row(graph_id, job),
                 :ok <- require_shadow(fresh_row),
                 :ok <- require_registered_candidate(fresh_row, graph_id),
                 :ok <- reassess_promotion(graph_id, job, fresh_row) do
              do_promote_approve(graph_id, job, fresh_row, decision, note)
            end
          else
            {:held, %{"graph_id" => graph_id, "stage" => "promote", "state" => "held"}}
          end

        other ->
          other
      end
    end
  end

  defp do_promote_approve(graph_id, job, row, _decision, _note) do
            node = stage_node(graph_id, "promote")
            {:ok, outcomes} = Store.outcomes_for_artefact(job["name"])

            shadow_refs =
              outcomes
              |> Enum.filter(&Outcome.scored?/1)
              |> Enum.filter(&((&1["scored_at"] || "") >= (row["registered_at"] || "")))
              |> Enum.map(&("ledger://receipts/" <> &1["outcome_id"]))

            with {:ok, ref} <- answer_receipt_ref(node),
                 {:ok, outcome} <-
                   record_stage_outcome(graph_id, "promote", "gate", "hitl-relay/forge-promote", "pass", [ref | shadow_refs]) do
              if job["kind"] == "tool" do
                # Clean the target first (a pre-planted extra .ex
                # must not survive promotion), then copy the full
                # staged set so candidate_ref(promoted) matches the
                # registry content_sha256 Registry.invoke checks.
                target_dir = Path.join(promoted_root(), job["name"])
                File.rm_rf!(target_dir)
                File.mkdir_p!(target_dir)

                Enum.each(Verifier.staged_files(staging_dir(graph_id)), fn file ->
                  dest = Path.join(target_dir, Path.relative_to(file, staging_dir(graph_id)))
                  File.mkdir_p!(Path.dirname(dest))
                  File.cp!(file, dest)
                end)

                # Re-hash the copied bytes before any registry
                # flip: a staging change between the
                # require_registered_candidate check and this copy
                # (TOCTOU) removes the unverified copy and aborts
                # instead of promoting substituted bytes (F-86).
                if Verifier.candidate_ref(target_dir) != row["content_sha256"] do
                  File.rm_rf!(target_dir)
                  raise "promoted bytes do not match registry content_sha256 — promotion aborted"
                end
              end

              now = OmegaHost.Continuum.iso_now()

              :ok =
                Store.upsert_registry(%{
                  row
                  | "state" => "promoted",
                    "note" => "promoted through the gate over its shadow evidence",
                    "updated_at" => now
                })

              {:ok, _} = Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"])

              {:ok,
               %{
                 "graph_id" => graph_id,
                 "stage" => "promote",
                 "state" => "landed",
                 "registry_state" => "promoted",
                 "outcome_id" => outcome["outcome_id"]
               }}
            end
  end

  # ------------------------------------------------------------------
  # retire (§5.1) — a GATE, always

  @doc """
  Open the retire gate for a registered artefact, citing its
  efficacy record and the caller's reason. Retirement is never
  automatic (§2.4/Q6): the gate decides, the record is cited as
  evidence, archiving is restorable and nothing is deleted.
  """
  def retire(graph_id, opts \\ []) do
    reason = opt(opts, :reason)

    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "retire"),
         {:ok, row} <- registry_row(graph_id, job) do
      cond do
        not (is_binary(reason) and String.trim(reason) != "") ->
          {:error, "retire requires a reason (it is cited at the gate)"}

        row["state"] not in ["shadow", "promoted"] ->
          {:error, {:not_registered_or_already_archived, row["state"]}}

        true ->
          efficacy =
            case LStore.fetch_efficacy(job["kind"], job["name"], job["version"]) do
              {:ok, rec} -> rec
              _ -> Efficacy.new(job["kind"], job["name"], job["version"])
            end

          node = stage_node(graph_id, "retire")

          with :ok <- ensure_stage_active(graph_id, "retire", states) do
          question =
            "Retire forged #{job["kind"]} #{job["name"]} v#{job["version"]} (registry state #{row["state"]})? " <>
              "Efficacy: n=#{efficacy["n"]}, mean=#{Float.round(Efficacy.mean(efficacy), 3)}, state=#{efficacy["state"]}. " <>
              "Reason: #{reason}. Archiving is restorable; nothing is deleted."

          case Harness.gate(node, question) do
            {:ok, gated} -> {:gated, %{"graph_id" => graph_id, "node_id" => node, "relay_receipt" => gated["relay_receipt"]}}
            other -> other
          end
          end
      end
    end
  end

  @doc "Consume the retire gate's answer: approve archives the artefact (restorable) and lands the stage; the gate outcome is asserted retirable under the contract."
  def retire_answer(graph_id, decision, note \\ "") do
    with {:ok, job} <- job_for(graph_id),
         {:ok, row} <- registry_row(graph_id, job) do
      node = stage_node(graph_id, "retire")

      case Harness.answer_gate(node, decision, note) do
        {:ok, _} ->
          if decision == "approve" do
            with {:ok, ref} <- answer_receipt_ref(node),
                 {:ok, outcome} <-
                   record_stage_outcome(graph_id, "retire", "gate", "hitl-relay/forge-retire", "pass", [ref]) do
              if Outcome.can_retire?(outcome) do
                now = OmegaHost.Continuum.iso_now()

                :ok =
                  Store.upsert_registry(%{
                    row
                    | "state" => "archived",
                      "note" => "retired through the gate; archiving is restorable, nothing deleted",
                      "updated_at" => now
                  })

                {:ok, _} = Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"])

                {:ok,
                 %{
                   "graph_id" => graph_id,
                   "stage" => "retire",
                   "state" => "landed",
                   "registry_state" => "archived",
                   "outcome_id" => outcome["outcome_id"]
                 }}
              else
                {:error, {:cannot_retire, outcome["outcome_id"]}}
              end
            end
          else
            {:held, %{"graph_id" => graph_id, "stage" => "retire", "state" => "held"}}
          end

        other ->
          other
      end
    end
  end

  # ------------------------------------------------------------------
  # Reads

  @doc "The forge job a graph was proposed with (from its spec receipt)."
  def job_for(graph_id) do
    case Ledger.receipts_for_correlation(graph_id, 200) do
      {:ok, rows} ->
        case Enum.find(rows, &(&1["tool"] == "learning.forge.spec")) do
          %{"detail" => detail} ->
            case Jason.decode(detail) do
              {:ok, job} -> {:ok, job}
              _ -> {:error, "forge spec receipt for #{graph_id} does not decode"}
            end

          _ ->
            {:error, "no forge spec receipt for #{graph_id}"}
        end

      {:error, _} = error ->
        error
    end
  end

  @doc "Every stage node's current state on a forge graph."
  def stage_states(graph_id) do
    states =
      Map.new(Spec.stage_names(), fn stage ->
        case Harness.node(stage_node(graph_id, stage)) do
          {:ok, view} -> {stage, view["state"]}
          _ -> {stage, nil}
        end
      end)

    {:ok, states}
  end

  # ------------------------------------------------------------------
  # Internals

  # Options arrive as a keyword list or a string-keyed map,
  # depending on the caller; read both shapes without Access
  # raising on the other.
  defp opt(opts, key) when is_list(opts), do: Keyword.get(opts, key)
  defp opt(opts, key) when is_map(opts), do: Map.get(opts, Atom.to_string(key)) || Map.get(opts, key)
  defp opt(_, _), do: nil

  defp require_stage(states, stage) do
    if stage_ready?(states, stage) do
      :ok
    else
      {:error, {:stage_order, stage, states}}
    end
  end

  defp confined_staging_dir(graph_id) when is_binary(graph_id) do
    root = Path.expand(staging_root())
    dir = Path.expand(Path.join(root, graph_id))

    if graph_id != "" and not String.contains?(graph_id, ["/", "\\"]) and
         String.starts_with?(dir, root <> "/") do
      {:ok, dir}
    else
      {:error, {:invalid_graph_id, graph_id}}
    end
  end

  defp confined_staging_dir(graph_id), do: {:error, {:invalid_graph_id, graph_id}}

  defp validate_metric(graph_id, job, metric) when is_map(metric) do
    probe =
      Runs.new_run(%{
        "graph_id" => graph_id,
        "artefact" => job["name"],
        "candidate_ref" => "probe",
        "metric_name" => metric["metric_name"],
        "metric_value" => metric["metric_value"],
        "direction" => metric["direction"] || "higher",
        "verdict" => "discard",
        "commit_ref" => nil
      })

    Runs.validate(probe)
  end

  defp validate_metric(_, _, _),
    do: {:error, ["metric must be a map with metric_name and a numeric metric_value"]}

  defp verified_ref_for(graph_id) do
    case verified_candidate_ref(graph_id) do
      nil -> {:error, {:no_verified_candidate, graph_id}}
      ref -> require_staged_ref(graph_id, ref)
    end
  end

  defp require_staged_ref(graph_id, expected) do
    if Verifier.candidate_ref(staging_dir(graph_id)) == expected do
      {:ok, expected}
    else
      {:error, {:candidate_changed_since_verify, graph_id, expected}}
    end
  end

  # Overwriting staging after a successful verify is refused:
  # the verified bytes stand until register lands on them (F-86).
  defp require_not_verified(graph_id) do
    case verified_candidate_ref(graph_id) do
      nil -> :ok
      _ref -> {:error, {:already_verified, graph_id}}
    end
  end

  defp activate_or_error(node) do
    case Harness.activate(node) do
      {:ok, _} -> :ok
      other -> other
    end
  end

  defp land_or_error(node, ref) do
    case Harness.land(node, ref) do
      {:ok, _} -> :ok
      other -> other
    end
  end

  # A verifier/sandbox failure is a failed verification report,
  # never a crash out of verify/2 (F-85).
  defp safe_verify_candidate(job, dir) do
    Verifier.verify_candidate(job, dir)
  rescue
    e ->
      %{
        "verdict" => "fail",
        "checks" => [%{"name" => "verifier", "status" => "fail", "detail" => "verifier raised: #{Exception.message(e)}"}],
        "candidate_ref" => "unavailable",
        "metrics" => %{}
      }
  catch
    kind_, reason ->
      %{
        "verdict" => "fail",
        "checks" => [%{"name" => "verifier", "status" => "fail", "detail" => "verifier exited: #{kind_} #{inspect(reason)}"}],
        "candidate_ref" => "unavailable",
        "metrics" => %{}
      }
  end

  defp require_shadow(%{"state" => "shadow"}), do: :ok
  defp require_shadow(row), do: {:error, {:not_in_shadow, row["state"]}}

  # Activate a stage node only from `proposed` (the write/verify
  # guard shape): an already-active node proceeds, a gated node
  # answers with its existing gated result, and a landed node is
  # an error tuple — never a MatchError from an {:ok, _} pattern
  # on a refused activation (a retry after an ambiguous response
  # must be safe).
  defp ensure_stage_active(graph_id, stage, states) do
    node = stage_node(graph_id, stage)

    case states[stage] do
      "active" ->
        :ok

      "gated" ->
        {:gated, %{"graph_id" => graph_id, "node_id" => node, "stage" => stage, "state" => "gated"}}

      "landed" ->
        {:error, {:stage_already_landed, stage}}

      _ ->
        case Harness.activate(node) do
          {:ok, _} -> :ok
          other -> other
        end
    end
  end

  defp bound_shadow_outcomes(outcomes, job, row) do
    # Only outcomes bound to this exact version and content hash
    # count: an outcome recorded with no binding (nil version or
    # hash) is not evidence for this registered artefact.
    bound? =
      is_binary(row["version"]) and row["version"] != "" and
        is_binary(row["content_sha256"]) and row["content_sha256"] != ""

    Enum.filter(outcomes, fn outcome ->
      tele_rows =
        case Ledger.receipts_for_correlation(outcome["episode_id"], 200) do
          {:ok, rows} ->
            rows
            |> Enum.filter(&(&1["tool"] in [job["name"], "skill:" <> job["name"]]))
            |> Enum.filter(&(is_binary(&1["receipt_id"]) and String.starts_with?(&1["receipt_id"], "tele-")))

          _ ->
            []
        end

      # The cited receipt must be a real trial tele- receipt for
      # this artefact, recorded ok/invoked at/after shadow
      # registration and at/before this outcome was scored — not
      # merely any receipt naming the tool under the episode
      # (F-89). The content hash is host-stamped by
      # Learning.record_outcome/1 from the registry row, so
      # copying the registry hash into caller attrs gains nothing.
      cited_tele? =
        Enum.any?(tele_rows, fn r ->
          "ledger://receipts/" <> r["receipt_id"] in (outcome["evidence_refs"] || []) and
            r["outcome"] in ["ok", "invoked"] and
            (r["ts"] || "") >= (row["registered_at"] || "") and
            (outcome["scored_at"] || "") >= (r["ts"] || "")
        end)

      # The scorer must be verifier/gate (never self/downstream
      # caller assertion) and the outcome must cite the actual
      # trial telemetry receipt — not merely share its episode.
      bound? and cited_tele? and outcome["scorer_kind"] in ["verifier", "gate"] and
        outcome["artefact_ref"] == job["name"] and
        outcome["artefact_version"] == row["version"] and
        outcome["content_sha256"] == row["content_sha256"]
    end)
  end

  defp reassess_promotion(graph_id, job, row) do
    with {:ok, outcomes} <- Store.outcomes_for_artefact(job["name"]) do
      outcomes = bound_shadow_outcomes(outcomes, job, row)
      efficacy =
        case LStore.fetch_efficacy(job["kind"], job["name"], job["version"]) do
          {:ok, rec} -> rec
          _ -> Efficacy.new(job["kind"], job["name"], job["version"])
        end

      case assess_promotion(outcomes, efficacy, stored_waiver(graph_id), row["registered_at"]) do
        {:ok, _evidence} -> :ok
        {:error, reason, evidence} -> {:error, {reason, evidence}}
      end
    end
  end

  defp stored_waiver(graph_id) do
    case Ledger.receipts_for_correlation(graph_id, 200) do
      {:ok, rows} ->
        Enum.find_value(rows, fn r ->
          if r["tool"] == "learning.forge.promote_waiver" do
            case Jason.decode(r["detail"] || "") do
              {:ok, %{"by" => _} = waiver} -> if(valid_waiver?(waiver), do: waiver, else: nil)
              _ -> nil
            end
          end
        end)

      _ ->
        nil
    end
  end

  defp require_registered_candidate(row, graph_id) do
    case row["content_sha256"] do
      nil -> :ok
      "" -> :ok
      expected ->
        case require_staged_ref(graph_id, expected) do
          {:ok, _} -> :ok
          {:error, _} = error -> error
        end
    end
  end

  defp verified_candidate_ref(graph_id) do
    case Ledger.receipts_for_correlation(graph_id, 200) do
      {:ok, rows} ->
        Enum.find_value(rows, fn r ->
          if r["tool"] == "learning.forge.verify" and r["outcome"] == "pass" do
            case Jason.decode(r["detail"] || "") do
              {:ok, %{"candidate_ref" => ref}} when is_binary(ref) -> ref
              _ -> nil
            end
          end
        end)

      _ ->
        nil
    end
  end

  defp registry_row(graph_id, job) do
    case Store.fetch_registry(job["kind"], job["name"], job["version"]) do
      {:ok, row} -> {:ok, row}
      :none -> {:error, {:not_registered, graph_id}}
      {:error, _} = error -> error
    end
  end

  defp record_stage_outcome(graph_id, stage, scorer_kind, scorer_id, verdict, evidence_refs) do
    Learning.record_outcome(%{
      "episode_id" => graph_id,
      "node_id" => stage_node(graph_id, stage),
      "scorer_kind" => scorer_kind,
      "scorer_id" => scorer_id,
      "verdict" => verdict,
      "evidence_refs" => evidence_refs
    })
  end

  # The newest hitl.answer receipt for a node, as an evidence ref —
  # the gate outcome cites the answer that carried the decision.
  defp answer_receipt_ref(node_id) do
    case Ledger.receipts_for_correlation(node_id, 200) do
      {:ok, rows} ->
        case Enum.find(rows, &(&1["tool"] == "hitl.answer")) do
          %{"receipt_id" => id} -> {:ok, "ledger://receipts/" <> id}
          _ -> {:error, "no hitl.answer receipt for #{node_id}"}
        end

      {:error, _} = error ->
        error
    end
  end

  defp count_receipts(graph_id, tool) do
    case Ledger.receipts_for_correlation(graph_id, 500) do
      {:ok, rows} -> Enum.count(rows, &(&1["tool"] == tool))
      _ -> 0
    end
  end

  # The artefact's efficacy record is born at register (§5.1): a
  # fresh version at the uniform prior, or — for an update job —
  # inheriting its parent version's posterior at capped strength
  # (§2.2), exactly as the outcome path's fetch-or-create does.
  defp birth_efficacy(job) do
    kind = job["kind"]
    id = job["name"]
    version = job["version"]
    now = OmegaHost.Continuum.iso_now()

    record =
      case LStore.fetch_efficacy(kind, id, version) do
        {:ok, rec} ->
          rec

        _ ->
          case parent_version_record(kind, id, version) do
            {:ok, parent} -> Efficacy.inherit(parent, version, now)
            :none -> Efficacy.new(kind, id, version, now)
          end
      end

    LStore.upsert_efficacy(record)
  end

  defp parent_version_record(kind, id, version) do
    case LStore.list_efficacy() do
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

  defp git(dir, args) do
    safe = ["-C", dir, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.pager=cat"]

    case OmegaHost.Connections.Exec.cmd("git", safe ++ args, 60) do
      {:ok, out} -> {:ok, out}
      {:error, e} -> {:error, "git #{hd(args)} failed (exit #{e.exit}): #{e.output}"}
    end
  end

  defp seed(prefix, tool, outcome, detail, correlation) do
    id =
      prefix <>
        "-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    case Ledger.seed_receipt(id, tool, outcome, detail, correlation) do
      :ok -> {:ok, id}
      {:error, _} = error -> error
    end
  end
end
