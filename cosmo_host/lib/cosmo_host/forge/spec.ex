defmodule CosmoHost.Forge.Spec do
  @moduledoc """
  The forge pipeline as a Factory-style machine spec (Learning
  Continuum design §5.2), plus the write-time validators.

  Prime Agent's Factory formalism (census P-PA-9) contributes the
  parts of statecharts that catch errors *before* runtime: stages
  are states with **typed ports** (a stage consumes named products
  and emits named products), transitions carry **guards over
  declared outputs only**, multi-input stages are **joins**, and the
  whole spec is **validated at write time** — known stages, declared
  ports, bounded re-entry (a backward transition is a cycle, and a
  cycle must carry `max_entries`).

  Two validators live here:

    * `validate_pipeline/1` — the pipeline spec itself (§5.2);
    * `validate_job/2` — one forge job (the `propose` stage's
      input, §5.1): a malformed job is rejected here, before any
      graph exists and before any code is written. This is the
      forge's write-time validation in the Factory sense.

  Both are pure. The driver (`CosmoHost.Forge`) runs them before it
  touches the ledger.
  """

  @kinds ~w(tool skill)
  @risk_classes ~w(R0 R1 R2)
  @categories ~w(read write send execute deploy)
  @tool_checks ~w(unit_tests secret_scan supply_chain trial_invocation host_suite_isolation)
  @skill_checks ~w(frontmatter_parse content_policy trial_invocation)
  @tool_name ~r/\A[a-z][a-z0-9_]{2,63}\z/
  @skill_name ~r/\A[a-z][a-z0-9-]{2,63}\z/
  @version ~r/\A\d+\.\d+\.\d+\z/

  def kinds, do: @kinds
  def risk_classes, do: @risk_classes
  def categories, do: @categories
  def tool_checks, do: @tool_checks
  def skill_checks, do: @skill_checks

  # ------------------------------------------------------------------
  # The pipeline spec (§5.1 stages, as data)

  @doc """
  The one pipeline instance (§5.2: "W4 implements the validator +
  the one pipeline instance"). Stage order is list order; `retire`
  joins from `register`/`promote` (its input is the registration,
  not the promotion).
  """
  def pipeline do
    %{
      "name" => "lc-forge-pipeline",
      "version" => "1.0.0",
      "external_inputs" => ["ForgeJob"],
      "stages" => [
        %{
          "name" => "propose",
          "inputs" => ["ForgeJob"],
          "outputs" => ["ForgeSpec"],
          "gate" => "risk-class: R1/R2 gate at propose; R0 proceeds"
        },
        %{
          "name" => "write",
          "inputs" => ["ForgeSpec"],
          "outputs" => ["ArtefactRef"],
          "gate" => "none beyond the forge-branch discipline"
        },
        %{
          "name" => "verify",
          "inputs" => ["ArtefactRef"],
          "outputs" => ["OutcomeRef"],
          "gate" =>
            "hard: verifier-scored outcome, amendment A-1 (forge graphs are outcome-typed from birth)",
          "joins" => [
            "unit_tests",
            "secret_scan",
            "supply_chain",
            "trial_invocation",
            "host_suite_isolation"
          ]
        },
        %{
          "name" => "register",
          "inputs" => ["ArtefactRef", "OutcomeRef"],
          "outputs" => ["RegistrationRef"],
          "gate" => "§7.4 category approval (tool) / Substrate propose-to-PR library leg (skill)"
        },
        %{
          "name" => "promote",
          "inputs" => ["RegistrationRef"],
          "outputs" => ["PromotionRef"],
          "gate" => "GATE over the shadow outcome set; nothing auto-promotes"
        },
        %{
          "name" => "retire",
          "inputs" => ["RegistrationRef"],
          "outputs" => ["RetirementRef"],
          "gate" => "GATE, always; retirement is never automatic"
        }
      ],
      "transitions" => [
        %{"from" => "propose", "to" => "write", "guard" => "spec_valid"},
        %{"from" => "write", "to" => "verify", "guard" => "artefact_present"},
        %{
          "from" => "verify",
          "to" => "write",
          "guard" => "outcome.verdict != pass",
          "max_entries" => 3
        },
        %{"from" => "verify", "to" => "register", "guard" => "outcome.verdict == pass"},
        %{"from" => "register", "to" => "promote", "guard" => "gate_approved"},
        %{"from" => "register", "to" => "retire", "guard" => "gate_approved"},
        %{"from" => "promote", "to" => "retire", "guard" => "gate_approved"}
      ]
    }
  end

  @doc "Stage names in pipeline order."
  def stage_names(spec \\ pipeline()) do
    Enum.map(spec["stages"], & &1["name"])
  end

  # ------------------------------------------------------------------
  # Pipeline validation (§5.2)

  @doc """
  Validate a pipeline spec: known unique stages, typed ports
  (every stage input is an external input or an earlier stage's
  declared output), transitions over declared stages with guards
  over declared outputs, and bounded re-entry (a backward
  transition — a cycle — must carry a positive `max_entries`).
  """
  def validate_pipeline(spec) do
    errors =
      []
      |> check(
        is_list(spec["stages"]) and spec["stages"] != [],
        "stages must be a non-empty list"
      )
      |> check(is_list(spec["transitions"]), "transitions must be a list")

    errors =
      if errors == [] do
        names = stage_names(spec)

        errors
        |> check(length(names) == length(Enum.uniq(names)), "stage names must be unique")
        |> check_ports(spec)
        |> check_transitions(spec)
      else
        errors
      end

    case errors do
      [] -> {:ok, spec}
      _ -> {:error, errors}
    end
  end

  defp check_ports(errors, spec) do
    external = MapSet.new(spec["external_inputs"] || [])

    {_produced, errors} =
      Enum.reduce(spec["stages"], {external, errors}, fn stage, {produced, errs} ->
        inputs = MapSet.new(stage["inputs"] || [])

        errs =
          if MapSet.subset?(inputs, produced) do
            errs
          else
            missing = inputs |> MapSet.difference(produced) |> Enum.sort()

            errs ++
              [
                "stage #{stage["name"]}: inputs #{inspect(missing)} are not external inputs " <>
                  "or outputs of an earlier stage (typed ports)"
              ]
          end

        {MapSet.union(produced, MapSet.new(stage["outputs"] || [])), errs}
      end)

    errors
  end

  defp check_transitions(errors, spec) do
    names = stage_names(spec)
    index = names |> Enum.with_index() |> Map.new()
    outputs = spec["stages"] |> Enum.flat_map(&(&1["outputs"] || [])) |> MapSet.new()

    Enum.reduce(spec["transitions"] || [], errors, fn t, errs ->
      errs =
        errs
        |> check(t["from"] in names, "transition from undeclared stage #{inspect(t["from"])}")
        |> check(t["to"] in names, "transition to undeclared stage #{inspect(t["to"])}")
        |> check(
          is_binary(t["guard"]) and String.trim(t["guard"]) != "",
          "transition #{t["from"]}->#{t["to"]} must carry a guard"
        )

      errs =
        if t["from"] in names and t["to"] in names and index[t["to"]] <= index[t["from"]] do
          check(
            errs,
            is_integer(t["max_entries"]) and t["max_entries"] > 0,
            "backward transition #{t["from"]}->#{t["to"]} is a cycle and must carry max_entries (bounded re-entry)"
          )
        else
          errs
        end

      # A guard may only reference declared outputs / spec products.
      if is_binary(t["guard"]) do
        referenced =
          ~r/\b([A-Z][A-Za-z]+)\./
          |> Regex.scan(t["guard"])
          |> Enum.map(fn [_, product] -> product end)

        Enum.reduce(referenced, errs, fn product, e ->
          check(
            e,
            MapSet.member?(outputs, product),
            "guard references undeclared product #{product}"
          )
        end)
      else
        errs
      end
    end)
  end

  # ------------------------------------------------------------------
  # Job validation (the propose stage's write-time validation, §5.1)

  @doc """
  Validate one forge job before any graph or code exists.

  A job declares: the artefact `kind` (`tool`/`skill`) and `name`;
  the **capability statement** it answers and the **gap** it answers
  (`answers_gap` — a suggestion-node ref, a refine-trajectory ref,
  or a `manual:` note); its **interface contract** (a tool: input /
  output lists; a skill: frontmatter + body outline); its **risk
  class** (§6.3) and, for a tool, its **§7.4 category** (the
  category of its *effect*, §5.4); and its **verification plan** —
  the deterministic checks that will score it, drawn from the
  closed per-kind check list and always including the kind's core
  legs.

  `reserved` is the list of names the job may not take (the kept
  surface — a forged artefact never shadows a kept tool).
  """
  def validate_job(job, reserved \\ CosmoHost.KeptTools.tools()) do
    kind = job["kind"]
    name = job["name"]

    errors =
      []
      |> check(kind in @kinds, "kind must be one of #{inspect(@kinds)}")
      |> check_name(kind, name)
      |> check(
        not (is_binary(name) and name in reserved),
        "name #{inspect(name)} is on the kept surface — a forged artefact never shadows a kept tool"
      )
      |> check(
        is_binary(job["capability"]) and
          String.trim(job["capability"] || "") |> String.length() >= 10,
        "capability must be a real capability statement (the need the artefact answers)"
      )
      |> check(
        is_binary(job["answers_gap"]) and String.trim(job["answers_gap"] || "") != "",
        "answers_gap is required (a suggestion ref, a refine-trajectory ref, or a manual: note)"
      )
      |> check(
        kind != "tool" or job["risk_class"] in @risk_classes,
        "risk_class must be one of #{inspect(@risk_classes)}"
      )
      |> check(
        kind != "skill" or (job["risk_class"] in @risk_classes or is_nil(job["risk_class"])),
        "risk_class, when given, must be one of #{inspect(@risk_classes)}"
      )
      |> check(
        kind != "tool" or job["category"] in @categories,
        "category must be one of #{inspect(@categories)} (the §7.4 category of the artefact's effect, §5.4)"
      )
      |> check(
        kind != "skill" or (job["category"] in @categories or is_nil(job["category"])),
        "category, when given, must be one of #{inspect(@categories)}"
      )
      |> check_contract(kind, job["contract"], name)
      |> check_plan(kind, job["verification_plan"])
      |> check_version(job["version"])

    case errors do
      [] -> {:ok, Map.put_new(job, "version", "0.1.0")}
      _ -> {:error, errors}
    end
  end

  defp check_name(errors, "tool", name) do
    check(
      errors,
      is_binary(name) and Regex.match?(@tool_name, name),
      "tool name must match #{inspect(@tool_name)} (snake_case, 3-64 chars)"
    )
  end

  defp check_name(errors, "skill", name) do
    check(
      errors,
      is_binary(name) and Regex.match?(@skill_name, name),
      "skill name must match #{inspect(@skill_name)} (kebab-case, 3-64 chars)"
    )
  end

  defp check_name(errors, _kind, _name),
    do: errors ++ ["name is required and kind must be valid before it can be checked"]

  defp check_contract(errors, "tool", contract, _name) do
    errors
    |> check(is_map(contract), "a tool job's contract must be a map with inputs/outputs")
    |> check(
      is_map(contract) and is_list(contract["inputs"]) and is_list(contract["outputs"]),
      "a tool contract must declare inputs and outputs lists (the interface contract)"
    )
  end

  defp check_contract(errors, "skill", contract, name) do
    fm = if is_map(contract), do: contract["frontmatter"], else: nil

    errors
    |> check(
      is_map(contract),
      "a skill job's contract must be a map with frontmatter/body_outline"
    )
    |> check(
      is_map(fm) and fm["name"] == name and is_binary(fm["description"]) and
        String.trim(fm["description"] || "") != "",
      "a skill contract's frontmatter must name the skill and carry a description"
    )
    |> check(
      is_map(contract) and is_list(contract["body_outline"]) and contract["body_outline"] != [],
      "a skill contract must declare a body_outline (the sections the SKILL.md will carry)"
    )
  end

  defp check_contract(errors, _kind, _contract, _name), do: errors

  defp check_plan(errors, "tool", plan) do
    errors
    |> check(is_list(plan) and plan != [], "verification_plan must be a non-empty list of checks")
    |> check(
      is_list(plan) and Enum.all?(plan, &(&1 in @tool_checks)),
      "tool verification_plan checks must come from #{inspect(@tool_checks)}"
    )
    |> check(
      is_list(plan) and Enum.all?(~w(unit_tests trial_invocation), &(&1 in plan)),
      "a tool's verification plan must include unit_tests and trial_invocation (the deterministic core)"
    )
  end

  defp check_plan(errors, "skill", plan) do
    errors
    |> check(is_list(plan) and plan != [], "verification_plan must be a non-empty list of checks")
    |> check(
      is_list(plan) and Enum.all?(plan, &(&1 in @skill_checks)),
      "skill verification_plan checks must come from #{inspect(@skill_checks)}"
    )
    |> check(
      is_list(plan) and
        Enum.all?(~w(frontmatter_parse content_policy trial_invocation), &(&1 in plan)),
      "a skill's verification plan must include frontmatter_parse, content_policy and trial_invocation"
    )
  end

  defp check_plan(errors, _kind, _plan), do: errors

  defp check_version(errors, nil), do: errors

  defp check_version(errors, version) do
    check(
      errors,
      is_binary(version) and Regex.match?(@version, version),
      "version must be semver (x.y.z)"
    )
  end

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: errors ++ [msg]
end
