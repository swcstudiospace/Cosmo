defmodule CosmoHost.Forge do
  @moduledoc """
  The tool-forge (Learning Continuum design §5) — how the SI
  writes tools and skills, as a continuum graph per artefact:
  `lc-forge-<kind>-<name>`, born `evidence_policy: "outcome-typed"`
  (amendment A-1 applies from birth), whose nodes are the pipeline
  stages of the Factory-formalism spec (`CosmoHost.Forge.Spec`):

      propose → write → verify → register (shadow) → promote / retire

  Discipline, wired in code:

    * a malformed job is rejected by write-time validation before
      any graph exists (§5.2);
    * R1/R2 jobs gate at `propose` — the write stage cannot open
      until the gate is answered (§6.3); R0 proceeds;
    * candidate iteration inside `write`/`verify` rides the
      autoresearch run ledger (`CosmoHost.Forge.Runs`) on the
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

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Harness
  alias CosmoHost.Learning
  alias CosmoHost.Learning.{Efficacy, Outcome}
  alias CosmoHost.Learning.Store, as: LStore
  alias CosmoHost.Forge.{Runs, Spec, Store, Trial, Verifier}
  alias CosmoHost.Telemetry

  @max_verify_entries 3

  # ------------------------------------------------------------------
  # Forge area layout

  @doc "The forge area root (staging, promoted artefacts, forged skills)."
  def root do
    Application.get_env(:cosmo_host, __MODULE__, [])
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
      "write" -> writable?(states)
      "verify" -> states["write"] == "active"
      "register" -> states["verify"] == "landed"
      "promote" -> states["register"] == "landed"
      "retire" -> states["register"] == "landed"
      _ -> false
    end
  end

  # Staged bytes may change only until a verify verdict passes them: a
  # landed (or held, or unreadable) `write`/`verify` node is closed.
  defp writable?(states) do
    states["propose"] == "landed" and states["write"] in ["proposed", "active"] and
      states["verify"] in ["proposed", "active"]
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

    evidence = %{
      "shadow_outcomes" => Enum.map(scored, & &1["outcome_id"]),
      "shadow_count" => length(scored),
      "efficacy_n" => efficacy_rec["n"],
      "efficacy_state" => efficacy_rec["state"],
      "established" => efficacy_rec["n"] >= 5,
      "waiver" => nil
    }

    cond do
      length(scored) < 3 ->
        {:error, :insufficient_shadow_outcomes, evidence}

      efficacy_rec["n"] >= 5 ->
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
      graph_id =
        if is_binary(job["kind"]) and is_binary(job["name"]),
          do: graph_id(job),
          else: "lc-forge-invalid"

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
         :ok <-
           Ledger.register_graph(graph_id, "Forge #{job["kind"]} #{job["name"]}", "omega-forge"),
         :ok <- LStore.declare_policy(graph_id, "outcome-typed"),
         {:ok, spec_id} <-
           seed("fspec", "learning.forge.spec", "recorded", Jason.encode!(job), graph_id),
         {:ok, val_id} <-
           seed(
             "fval",
             "learning.forge.validate",
             "pass",
             "Factory write-time validation passed (spec + job)",
             graph_id
           ),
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
          {:ok,
           %{
             "graph_id" => graph_id,
             "stage" => "propose",
             "state" => "landed",
             "already_proposed" => true
           }}

        {:ok, %{"state" => "gated"}} ->
          {:gated,
           %{
             "graph_id" => graph_id,
             "stage" => "propose",
             "node_id" => node,
             "already_proposed" => true
           }}

        _ ->
          do_propose_fresh(job, graph_id, node, evidence)
      end
    end
  end

  defp do_propose_fresh(job, graph_id, node, evidence) do
    with {:ok, _} <- Harness.activate(node) do
      if (job["risk_class"] || "R0") == "R0" do
        with {:ok, outcome} <-
               record_stage_outcome(
                 graph_id,
                 "propose",
                 "verifier",
                 "forge-spec-validator",
                 "pass",
                 evidence
               ),
             {:ok, _} <- Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"]) do
          {:ok,
           %{
             "graph_id" => graph_id,
             "stage" => "propose",
             "state" => "landed",
             "outcome_id" => outcome["outcome_id"]
           }}
        end
      else
        question =
          "Forge propose gate (#{job["risk_class"]}): approve opening the write stage for " <>
            "#{job["kind"]} #{job["name"]} (capability: #{job["capability"]})?"

        case Harness.gate(node, question) do
          {:ok, gated} ->
            {:gated,
             %{
               "graph_id" => graph_id,
               "stage" => "propose",
               "node_id" => node,
               "relay_receipt" => gated["relay_receipt"]
             }}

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
                 record_stage_outcome(
                   graph_id,
                   "propose",
                   "gate",
                   "hitl-relay/forge-propose",
                   "pass",
                   [ref]
                 ),
               {:ok, _} <- Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"]) do
            {:ok,
             %{
               "graph_id" => graph_id,
               "stage" => "propose",
               "state" => "landed",
               "outcome_id" => outcome["outcome_id"]
             }}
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
  `keep/2` commits a candidate, `discard/2` resets it. Refused once
  `write` or `verify` has landed: the verified bytes stay as they
  were verified.
  """
  def write(graph_id, files, _opts \\ []) do
    locked(graph_id, fn -> do_write(graph_id, files) end)
  end

  defp do_write(graph_id, files) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "write") do
      dir = staging_dir(graph_id)

      with :ok <- validate_file_set(job, files),
           :ok <- Verifier.check_tree(dir),
           :ok <- stage_files(dir, files),
           {:ok, ref} <- tree_ref(dir) do
        if states["write"] == "proposed" do
          {:ok, _} = Harness.activate(stage_node(graph_id, "write"))
        end

        {:ok, receipt_id} =
          seed(
            "fart",
            "learning.forge.artefact",
            "staged",
            Jason.encode!(%{
              "candidate_ref" => ref,
              "files" => files |> Map.keys() |> Enum.sort()
            }),
            graph_id
          )

        {:ok, %{"candidate_ref" => ref, "dir" => dir, "artefact_receipt" => receipt_id}}
      end
    end
  end

  defp stage_files(dir, files) do
    case write_files(dir, files) do
      :ok ->
        unless File.dir?(Path.join(dir, ".git")) do
          {:ok, _} = git(dir, ["init", "-q"])
        end

        :ok

      {:error, reason} ->
        {:error, "the candidate could not be staged: #{:file.format_error(reason)}"}
    end
  end

  # Writes `{relative_path, content}` entries under `dir`, stopping at the
  # first filesystem fault.
  defp write_files(dir, entries) do
    Enum.reduce_while(entries, File.mkdir_p(dir), fn
      {rel, content}, :ok ->
        path = Path.join(dir, rel)
        written = with :ok <- File.mkdir_p(Path.dirname(path)), do: File.write(path, content)
        {:cont, written}

      _entry, error ->
        {:halt, error}
    end)
  end

  # The candidate's content hash, or a refusal: an unsafe tree
  # (`Verifier.check_tree/1`) has no hash, and none is ever recorded.
  defp tree_ref(dir) do
    case Verifier.candidate_ref(dir) do
      nil -> {:error, "the staged candidate tree is unsafe: no candidate_ref"}
      ref -> {:ok, ref}
    end
  end

  defp validate_file_set(job, files) do
    cond do
      not is_map(files) or files == %{} ->
        {:error, "the candidate file set is empty"}

      not Enum.all?(Map.keys(files), &safe_path?/1) ->
        {:error,
         "candidate paths must be relative, inside the staging area, " <>
           "with no empty or dot-prefixed segment"}

      not Enum.all?(Map.values(files), &is_binary/1) ->
        {:error, "candidate file contents must be strings"}

      job["kind"] == "tool" and not Map.has_key?(files, job["name"] <> ".ex") ->
        {:error, "a tool candidate must stage its module file #{job["name"]}.ex"}

      job["kind"] == "skill" and not Map.has_key?(files, "SKILL.md") ->
        {:error, "a skill candidate must stage SKILL.md"}

      true ->
        :ok
    end
  end

  # No empty segment (an absolute path opens with one) and no
  # dot-prefixed one: `.git/config` in a candidate would be read by the
  # host's own git in the staging repo.
  defp safe_path?(path) do
    is_binary(path) and not String.contains?(path, ["..", <<0>>]) and
      Enum.all?(String.split(path, "/"), &(&1 != "" and not String.starts_with?(&1, ".")))
  end

  @doc """
  Keep the staged candidate (§5.3): commit it on the candidate's
  own git repo and record the run in the autoresearch ledger.
  `metric` = %{"metric_name", "metric_value", "direction"} — a
  measurement the caller actually took (e.g. the candidate's test
  count, via `CosmoHost.Forge.Verifier.candidate_tests/1`).
  """
  def keep(graph_id, metric) do
    locked(graph_id, fn -> settle_candidate(graph_id, metric, "keep") end)
  end

  @doc """
  Discard the staged candidate (§5.3): reset the candidate's repo
  to its last kept commit (untracked candidate files are cleaned)
  and record the run. The discard is the caller's act — inside the
  forge sandbox a proposed discard costs nothing (§5.3). Refused, like
  `write/3`, once `write` or `verify` has landed.
  """
  def discard(graph_id, metric) do
    locked(graph_id, fn -> do_discard(graph_id, metric) end)
  end

  defp do_discard(graph_id, metric) do
    dir = staging_dir(graph_id)

    with {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "write"),
         :ok <- kept_candidate(dir) do
      {:ok, _} = git(dir, ["reset", "--hard", "-q", "HEAD"])
      {:ok, _} = git(dir, ["clean", "-fdq"])
      settle_candidate(graph_id, metric, "discard")
    end
  end

  # Git is only run in the candidate's own repo: in a directory without one
  # it would act on whatever repository encloses the forge root.
  defp candidate_repo(dir) do
    if File.dir?(Path.join(dir, ".git")), do: :ok, else: {:error, "no candidate is staged"}
  end

  defp kept_candidate(dir) do
    with :ok <- candidate_repo(dir),
         {:ok, _} <- git(dir, ["rev-parse", "--verify", "-q", "HEAD"]) do
      :ok
    else
      {:error, _} -> {:error, "no kept candidate to discard back to"}
    end
  end

  defp settle_candidate(graph_id, metric, verdict) do
    dir = staging_dir(graph_id)

    with {:ok, job} <- job_for(graph_id),
         :ok <- Verifier.check_tree(dir),
         :ok <- candidate_repo(dir) do
      if verdict == "keep" do
        {:ok, status} = git(dir, ["status", "--porcelain"])

        if String.trim(status) != "" do
          {:ok, _} = git(dir, ["add", "-A"])

          {:ok, _} =
            git(dir, [
              "-c",
              "user.email=forge@omega-host.local",
              "-c",
              "user.name=omega-forge",
              "commit",
              "-q",
              "-m",
              "forge candidate: " <> job["name"]
            ])
        end
      end

      {:ok, commit_ref} = git(dir, ["rev-parse", "HEAD"])

      with {:ok, candidate_ref} <- tree_ref(dir),
           run =
             Runs.new_run(%{
               "graph_id" => graph_id,
               "artefact" => job["name"],
               "candidate_ref" => candidate_ref,
               "metric_name" => metric["metric_name"],
               "metric_value" => metric["metric_value"],
               "direction" => metric["direction"] || "higher",
               "verdict" => verdict,
               "commit_ref" => String.trim(commit_ref)
             }),
           {:ok, run} <- Runs.validate(run),
           :ok <- Store.insert_run(run),
           {:ok, _} <-
             seed("frun", "learning.forge.run", verdict, Jason.encode!(run), graph_id) do
        {:ok, run}
      end
    end
  end

  # ------------------------------------------------------------------
  # verify (§5.1)

  @doc """
  Run the job's verification plan against the staged candidate
  (the deterministic join, `CosmoHost.Forge.Verifier`), record the
  verifier outcome, and — on pass — land `write` and `verify` on
  that outcome (A-1). On fail, both nodes stay active and the
  candidate may iterate (the spec's bounded cycle: at most
  #{@max_verify_entries} verify entries; beyond that the stage
  holds for an owner decision).
  """
  def verify(graph_id, _opts \\ []) do
    locked(graph_id, fn -> do_verify(graph_id) end)
  end

  defp do_verify(graph_id) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "verify"),
         {:ok, attempts} <- verify_receipts(graph_id) do
      if length(attempts) >= @max_verify_entries do
        reason =
          "verify attempts exhausted (spec max_entries=#{@max_verify_entries}) — owner decision required"

        {:ok, _} = Harness.hold(stage_node(graph_id, "write"), reason)
        {:ok, _} = Harness.hold(stage_node(graph_id, "verify"), reason)
        {:error, :verify_attempts_exhausted}
      else
        if states["verify"] == "proposed" do
          {:ok, _} = Harness.activate(stage_node(graph_id, "verify"))
        end

        report = Verifier.verify_candidate(job, staging_dir(graph_id))

        # No hash, no pass: a tree that turned unsafe under the plan
        # never lands.
        report =
          if report["candidate_ref"], do: report, else: %{report | "verdict" => "fail"}

        {:ok, report_id} =
          seed(
            "fver",
            "learning.forge.verify",
            report["verdict"],
            Jason.encode!(report),
            graph_id
          )

        {:ok, outcome} =
          record_stage_outcome(
            graph_id,
            "verify",
            "verifier",
            "forge-verify",
            report["verdict"],
            [
              "ledger://receipts/" <> report_id
            ]
          )

        if report["candidate_ref"], do: :ok = record_verify_run(graph_id, job, report)

        if report["verdict"] == "pass" do
          ref = "ledger://receipts/" <> outcome["outcome_id"]
          {:ok, _} = Harness.land(stage_node(graph_id, "write"), ref)
          {:ok, _} = Harness.land(stage_node(graph_id, "verify"), ref)
          {:ok, outcome, report}
        else
          {:verify_failed, outcome, report}
        end
      end
    end
  end

  defp record_verify_run(graph_id, job, report) do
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

    {:ok, _} = Runs.validate(run)
    Store.insert_run(run)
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
    locked(graph_id, fn -> do_register(graph_id) end)
  end

  defp do_register(graph_id) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, states} <- stage_states(graph_id),
         :ok <- require_stage(states, "register"),
         {:ok, ref} <- verified_staging_ref(graph_id),
         {:ok, efficacy} <- birth_record(job) do
      dir = staging_dir(graph_id)
      node = stage_node(graph_id, "register")
      {:ok, _} = Harness.activate(node)

      if job["kind"] == "skill" do
        target = Path.join([skills_root(), job["name"], "SKILL.md"])
        File.mkdir_p!(Path.dirname(target))
        File.cp!(Path.join(dir, "SKILL.md"), target)

        now = CosmoHost.Continuum.iso_now()

        :ok =
          Store.upsert_registry(%{
            "artefact_kind" => "skill",
            "artefact_id" => job["name"],
            "version" => job["version"],
            "state" => "shadow",
            "graph_id" => graph_id,
            "category" => job["category"],
            "risk_class" => job["risk_class"] || "R0",
            "content_sha256" => ref,
            "note" =>
              "host leg registered in shadow; registration completes in Substrate's propose→PR pipeline (human merge) — design §5.1",
            "registered_at" => now,
            "updated_at" => now
          })

        :ok = LStore.upsert_efficacy(efficacy)

        {:ok, handoff_id} =
          seed(
            "fhand",
            "learning.forge.skill_handoff",
            "pending-external-gate",
            "skill #{job["name"]} filed at #{target}; registration completes in Substrate's propose→PR pipeline (human merge)",
            graph_id
          )

        reason =
          "skill registration completes in Substrate's propose→PR pipeline (human merge, design §5.1); " <>
            "host leg registered in shadow — held on that gate, not landed"

        {:ok, _} = Harness.hold(node, reason)

        {:held_external_gate,
         %{
           "graph_id" => graph_id,
           "node_id" => node,
           "handoff_receipt" => handoff_id,
           "reason" => reason
         }}
      else
        question =
          "§7.4 registration (category #{job["category"]}, risk #{job["risk_class"] || "R0"}): register forged tool " <>
            "#{job["name"]} v#{job["version"]} in SHADOW — discoverable in the forge registry, invocable only " <>
            "through the forge trial path, §7.4-per-use until promotion. Approve?"

        case Harness.gate(node, question) do
          {:ok, gated} ->
            {:gated,
             %{
               "graph_id" => graph_id,
               "node_id" => node,
               "relay_receipt" => gated["relay_receipt"]
             }}

          other ->
            other
        end
      end
    end
  end

  @doc "Consume the register gate's answer (tools): approve registers in shadow and lands the stage; reject leaves it held, unregistered."
  def register_answer(graph_id, decision, note \\ "") do
    locked(graph_id, fn -> do_register_answer(graph_id, decision, note) end)
  end

  defp do_register_answer(graph_id, decision, note) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, content_ref, efficacy} <- registration_inputs(decision, graph_id, job) do
      node = stage_node(graph_id, "register")

      case Harness.answer_gate(node, decision, note) do
        {:ok, _} ->
          if decision == "approve" do
            with {:ok, ref} <- answer_receipt_ref(node),
                 {:ok, outcome} <-
                   record_stage_outcome(
                     graph_id,
                     "register",
                     "gate",
                     "hitl-relay/§7.4-register",
                     "pass",
                     [ref]
                   ) do
              now = CosmoHost.Continuum.iso_now()

              :ok =
                Store.upsert_registry(%{
                  "artefact_kind" => "tool",
                  "artefact_id" => job["name"],
                  "version" => job["version"],
                  "state" => "shadow",
                  "graph_id" => graph_id,
                  "category" => job["category"],
                  "risk_class" => job["risk_class"] || "R0",
                  "content_sha256" => content_ref,
                  "note" => "registered in shadow behind its §7.4 category gate",
                  "registered_at" => now,
                  "updated_at" => now
                })

              :ok = LStore.upsert_efficacy(efficacy)
              {:ok, _} = Harness.land(node, "ledger://receipts/" <> outcome["outcome_id"])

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

  # Only an approval registers anything; everything it needs is read
  # before the gate is consumed, so a refusal leaves it open.
  defp registration_inputs("approve", graph_id, job) do
    with {:ok, ref} <- verified_staging_ref(graph_id),
         {:ok, efficacy} <- birth_record(job) do
      {:ok, ref, efficacy}
    end
  end

  defp registration_inputs(_decision, _graph_id, _job), do: {:ok, nil, nil}

  # The staged tree's hash, only when it is the one the newest passing
  # verify recorded.
  defp verified_staging_ref(graph_id) do
    with {:ok, ref} <- tree_ref(staging_dir(graph_id)),
         {:ok, rows} <- verify_receipts(graph_id) do
      verified = Enum.find(rows, &(&1["outcome"] == "pass"))

      case verified && Jason.decode(verified["detail"]) do
        {:ok, %{"candidate_ref" => ^ref}} ->
          {:ok, ref}

        _ ->
          {:error, "the staged candidate is not the verified candidate (candidate_ref mismatch)"}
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
    dir = staging_dir(row["graph_id"])
    file = Path.join(dir, row["artefact_id"] <> ".ex")

    result =
      with :ok <- Verifier.check_tree(dir) do
        Trial.run(file, row["artefact_id"], args)
      end

    outcome =
      case result do
        {:ok, _} -> "ok"
        {:error, _} -> "error"
      end

    if Ledger.enabled?() do
      Telemetry.record(row["artefact_id"], outcome, "forge trial (shadow)", correlation)
    end

    result
  end

  defp trial_skill(row, correlation) do
    path = Path.join([skills_root(), row["artefact_id"], "SKILL.md"])

    case File.read(path) do
      {:ok, content} ->
        {:ok, _} = Learning.record_skill_invocation(row["artefact_id"], correlation)

        {:ok,
         %{
           "skill" => row["artefact_id"],
           "loaded" => true,
           "sha256" => :crypto.hash(:sha256, content) |> Base.encode16(case: :lower),
           "bytes" => byte_size(content)
         }}

      {:error, reason} ->
        {:error, "forged skill unreadable: #{inspect(reason)}"}
    end
  end

  defp bump_shadow(row) do
    case LStore.fetch_efficacy(row["artefact_kind"], row["artefact_id"], row["version"]) do
      {:ok, rec} ->
        LStore.upsert_efficacy(
          Map.merge(rec, %{
            "n_shadow" => (rec["n_shadow"] || 0) + 1,
            "last_used_at" => CosmoHost.Continuum.iso_now()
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
         {:ok, row} <- registry_row(graph_id, job) do
      if row["state"] != "shadow" do
        {:error, {:not_in_shadow, row["state"]}}
      else
        {:ok, outcomes} = Store.outcomes_for_artefact(job["name"])

        assessment =
          with {:ok, efficacy} <- efficacy_for(job) do
            assess_promotion(outcomes, efficacy, opt(opts, :waiver), row["registered_at"])
          end

        case assessment do
          {:error, _} = error ->
            error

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

            # Already active after an approval whose install failed: the
            # gate opens again.
            if states["promote"] == "proposed" do
              {:ok, _} = Harness.activate(node)
            end

            question =
              "Promote forged #{job["kind"]} #{job["name"]} v#{job["version"]} out of shadow? " <>
                "Shadow evidence: #{evidence["shadow_count"]} scored outcomes #{inspect(evidence["shadow_outcomes"])}; " <>
                "efficacy n=#{evidence["efficacy_n"]} (#{evidence["efficacy_state"]})" <>
                if(evidence["waiver"],
                  do:
                    "; established threshold waived by #{evidence["waiver"]["by"]}: #{evidence["waiver"]["reason"]}",
                  else: ""
                ) <>
                ". Promotion makes it invocable on the production path under its §7.4 category (#{job["category"]})."

            case Harness.gate(node, question) do
              {:ok, gated} ->
                {:gated,
                 %{
                   "graph_id" => graph_id,
                   "node_id" => node,
                   "relay_receipt" => gated["relay_receipt"],
                   "evidence" => evidence
                 }}

              other ->
                other
            end
        end
      end
    end
  end

  @doc "Consume the promote gate's answer: approve installs the verified files in the promoted area, flips the registry, and lands the stage on the gate outcome."
  def promote_answer(graph_id, decision, note \\ "") do
    locked(graph_id, fn -> do_promote_answer(graph_id, decision, note) end)
  end

  defp do_promote_answer(graph_id, decision, note) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, row} <- registry_row(graph_id, job),
         {:ok, shadow_refs} <- shadow_refs(decision, job, row),
         {:ok, copy} <- promotion_copy(decision, graph_id, job, row) do
      try do
        answer_promotion(graph_id, decision, note, job, row, {copy, shadow_refs})
      after
        if copy, do: File.rm_rf(copy)
      end
    end
  end

  # The scored shadow outcomes an approval cites, read before the gate is
  # consumed.
  defp shadow_refs("approve", job, row) do
    with {:ok, outcomes} <- Store.outcomes_for_artefact(job["name"]) do
      {:ok,
       outcomes
       |> Enum.filter(&Outcome.scored?/1)
       |> Enum.filter(&((&1["scored_at"] || "") >= (row["registered_at"] || "")))
       |> Enum.map(&("ledger://receipts/" <> &1["outcome_id"]))}
    end
  end

  defp shadow_refs(_decision, _job, _row), do: {:ok, []}

  # An approval is checked before the gate is consumed. A tool gets a
  # private copy written from the very bytes that were hashed, so what is
  # installed is what was registered; a skill installs nothing.
  defp promotion_copy("approve", graph_id, job, row) do
    with {:ok, entries} <- Verifier.read_tree(staging_dir(graph_id)) do
      cond do
        # A retirement answered since the gate opened stands.
        row["state"] != "shadow" ->
          {:error, {:not_in_shadow, row["state"]}}

        Verifier.content_ref(entries) != row["content_sha256"] ->
          {:error, "the staged candidate does not match the registered content_sha256"}

        job["kind"] == "tool" ->
          write_copy(job["name"], entries)

        true ->
          {:ok, nil}
      end
    end
  end

  defp promotion_copy(_decision, _graph_id, _job, _row), do: {:ok, nil}

  defp write_copy(name, entries) do
    suffix = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    copy = Path.join(promoted_root(), ".incoming-" <> name <> "-" <> suffix)

    case write_files(copy, entries) do
      :ok ->
        {:ok, copy}

      {:error, reason} ->
        File.rm_rf(copy)
        {:error, "promotion copy failed: #{:file.format_error(reason)}"}
    end
  end

  defp answer_promotion(graph_id, decision, note, job, row, {copy, shadow_refs}) do
    node = stage_node(graph_id, "promote")

    case Harness.answer_gate(node, decision, note) do
      {:ok, _} ->
        if decision == "approve" do
          with {:ok, ref} <- answer_receipt_ref(node),
               {:ok, outcome} <-
                 record_stage_outcome(
                   graph_id,
                   "promote",
                   "gate",
                   "hitl-relay/forge-promote",
                   "pass",
                   [ref | shadow_refs]
                 ),
               :ok <- install_promoted(job, copy),
               :ok <-
                 Store.upsert_registry(%{
                   row
                   | "state" => "promoted",
                     "note" => "promoted through the gate over its shadow evidence",
                     "updated_at" => CosmoHost.Continuum.iso_now()
                 }) do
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
        else
          {:held, %{"graph_id" => graph_id, "stage" => "promote", "state" => "held"}}
        end

      other ->
        other
    end
  end

  # Only tools are installed as code; a filesystem fault is reported, not
  # raised. The live directory is moved aside, not deleted, until the new
  # one is in place, and moved back when that fails.
  defp install_promoted(%{"kind" => "tool", "name" => name}, copy) do
    target = Path.join(promoted_root(), name)
    previous = copy <> ".previous"

    with :ok <- move_aside(target, previous),
         :ok <- File.rename(copy, target) do
      File.rm_rf(previous)
      :ok
    else
      {:error, reason} ->
        # A no-op when nothing was moved aside.
        File.rename(previous, target)
        {:error, "promotion install failed: #{:file.format_error(reason)}"}
    end
  end

  defp install_promoted(_job, _copy), do: :ok

  defp move_aside(target, previous) do
    case File.rename(target, previous) do
      {:error, :enoent} -> :ok
      result -> result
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
         {:ok, row} <- registry_row(graph_id, job),
         {:ok, efficacy} <- efficacy_for(job) do
      cond do
        not (is_binary(reason) and String.trim(reason) != "") ->
          {:error, "retire requires a reason (it is cited at the gate)"}

        row["state"] not in ["shadow", "promoted"] ->
          {:error, {:not_registered_or_already_archived, row["state"]}}

        true ->
          node = stage_node(graph_id, "retire")

          question =
            "Retire forged #{job["kind"]} #{job["name"]} v#{job["version"]} (registry state #{row["state"]})? " <>
              "Efficacy: n=#{efficacy["n"]}, mean=#{Float.round(Efficacy.mean(efficacy), 3)}, state=#{efficacy["state"]}. " <>
              "Reason: #{reason}. Archiving is restorable; nothing is deleted."

          # Refused when a retirement already waits at its gate.
          with {:ok, _} <- Harness.activate(node),
               {:ok, gated} <- Harness.gate(node, question) do
            {:gated,
             %{
               "graph_id" => graph_id,
               "node_id" => node,
               "relay_receipt" => gated["relay_receipt"]
             }}
          end
      end
    end
  end

  @doc "Consume the retire gate's answer: approve archives the artefact (restorable) and lands the stage; the gate outcome is asserted retirable under the contract."
  def retire_answer(graph_id, decision, note \\ "") do
    locked(graph_id, fn -> do_retire_answer(graph_id, decision, note) end)
  end

  defp do_retire_answer(graph_id, decision, note) do
    with {:ok, job} <- job_for(graph_id),
         {:ok, row} <- registry_row(graph_id, job) do
      node = stage_node(graph_id, "retire")

      case Harness.answer_gate(node, decision, note) do
        {:ok, _} ->
          if decision == "approve" do
            with {:ok, ref} <- answer_receipt_ref(node),
                 {:ok, outcome} <-
                   record_stage_outcome(
                     graph_id,
                     "retire",
                     "gate",
                     "hitl-relay/forge-retire",
                     "pass",
                     [ref]
                   ) do
              true = Outcome.can_retire?(outcome)
              now = CosmoHost.Continuum.iso_now()

              :ok =
                Store.upsert_registry(%{
                  row
                  | "state" => "archived",
                    "note" =>
                      "retired through the gate; archiving is restorable, nothing deleted",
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
    case Ledger.receipts_for_tool(graph_id, "learning.forge.spec", 1) do
      {:ok, rows} ->
        case rows do
          [%{"detail" => detail}] ->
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

  defp opt(opts, key) when is_map(opts),
    do: Map.get(opts, Atom.to_string(key)) || Map.get(opts, key)

  defp opt(_, _), do: nil

  defp require_stage(states, stage) do
    if stage_ready?(states, stage) do
      :ok
    else
      {:error, {:stage_order, stage, states}}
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

  # Every verify verdict of a graph, newest first: `verify/2` files at most
  # `@max_verify_entries`.
  defp verify_receipts(graph_id) do
    Ledger.receipts_for_tool(graph_id, "learning.forge.verify", @max_verify_entries)
  end

  # The artefact's record, or a fresh one when none exists. A failed
  # read is an error: a fresh record would overwrite the history.
  defp efficacy_for(job) do
    case LStore.fetch_efficacy(job["kind"], job["name"], job["version"]) do
      {:ok, rec} -> {:ok, rec}
      :none -> {:ok, Efficacy.new(job["kind"], job["name"], job["version"])}
      {:error, _} = error -> error
    end
  end

  # The artefact's efficacy record is born at register (§5.1): a
  # fresh version at the uniform prior, or — for an update job —
  # inheriting its parent version's posterior at capped strength
  # (§2.2), exactly as the outcome path's fetch-or-create does.
  defp birth_record(job) do
    kind = job["kind"]
    id = job["name"]
    version = job["version"]

    case LStore.fetch_efficacy(kind, id, version) do
      {:ok, rec} ->
        {:ok, rec}

      :none ->
        now = CosmoHost.Continuum.iso_now()

        case parent_version_record(kind, id, version) do
          {:ok, parent} -> {:ok, Efficacy.inherit(parent, version, now)}
          :none -> {:ok, Efficacy.new(kind, id, version, now)}
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp parent_version_record(kind, id, version) do
    with {:ok, records} <- LStore.list_efficacy() do
      records
      |> Enum.filter(
        &(&1["artefact_kind"] == kind and &1["artefact_id"] == id and &1["version"] != version)
      )
      |> Enum.sort_by(& &1["n"], :desc)
      |> case do
        [parent | _] -> {:ok, parent}
        [] -> :none
      end
    end
  end

  # Serialises the acts that write, reset, judge or copy one candidate, so
  # none changes the staged bytes between a hash check and their use.
  defp locked(graph_id, fun), do: :global.trans({{__MODULE__, graph_id}, self()}, fun, [node()])

  defp git(dir, args) do
    # The staging repo's config is never allowed to name a program.
    argv = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", dir | args]

    case CosmoHost.Connections.Exec.cmd("git", argv, 60, env: [{"GIT_CONFIG_NOSYSTEM", "1"}]) do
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
