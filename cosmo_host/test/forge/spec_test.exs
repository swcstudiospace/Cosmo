defmodule CosmoHost.Forge.SpecTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Forge.Spec

  @tool_job %{
    "kind" => "tool",
    "name" => "ledger_peek",
    "capability" => "Reads one receipt back from the continuum ledger by id.",
    "answers_gap" => "The kept set has no single-receipt readback tool.",
    "category" => "read",
    "risk_class" => "R0",
    "contract" => %{"inputs" => ["receipt_id"], "outputs" => ["receipt"]},
    "verification_plan" => [
      "unit_tests",
      "secret_scan",
      "supply_chain",
      "trial_invocation",
      "host_suite_isolation"
    ]
  }

  @skill_job %{
    "kind" => "skill",
    "name" => "ledger-readback",
    "capability" => "Guides reading a learning episode back from the continuum ledger.",
    "answers_gap" => "No skill teaches the episode readback sequence.",
    "category" => "read",
    "risk_class" => "R1",
    "contract" => %{
      "frontmatter" => %{"name" => "ledger-readback", "description" => "Read an episode back."},
      "body_outline" => ["When to use", "The readback sequence"]
    },
    "verification_plan" => ["frontmatter_parse", "content_policy", "trial_invocation"]
  }

  test "the pipeline spec as data validates, with the design's six stages" do
    assert {:ok, spec} = Spec.validate_pipeline(Spec.pipeline())
    assert spec["name"] == "lc-forge-pipeline"
    assert Spec.stage_names() == ["propose", "write", "verify", "register", "promote", "retire"]
  end

  test "a doctored pipeline (a stage dropped) is rejected at write time" do
    {:ok, spec} = Spec.validate_pipeline(Spec.pipeline())
    broken = %{spec | "stages" => Enum.reject(spec["stages"], &(&1["name"] == "verify"))}
    assert {:error, errors} = Spec.validate_pipeline(broken)
    assert Enum.any?(errors, &String.contains?(&1, "verify"))
  end

  test "a pipeline whose verify cycle is unbounded is rejected" do
    {:ok, spec} = Spec.validate_pipeline(Spec.pipeline())

    broken =
      update_in(spec, ["transitions"], fn ts ->
        Enum.map(ts, fn t ->
          if t["from"] == "verify" and t["to"] == "write",
            do: Map.delete(t, "max_entries"),
            else: t
        end)
      end)

    assert {:error, errors} = Spec.validate_pipeline(broken)
    assert Enum.any?(errors, &String.contains?(&1, "max_entries"))
  end

  test "a well-formed tool job validates and gains its default version" do
    assert {:ok, job} = Spec.validate_job(@tool_job)
    assert job["version"] == "0.1.0"
  end

  test "malformed jobs are rejected before any code exists" do
    assert {:error, _} = Spec.validate_job(Map.delete(@tool_job, "capability"))
    assert {:error, _} = Spec.validate_job(Map.delete(@tool_job, "answers_gap"))
    assert {:error, _} = Spec.validate_job(%{@tool_job | "name" => "Not A Tool"})
    assert {:error, _} = Spec.validate_job(%{@tool_job | "name" => "kebab-name"})
    assert {:error, _} = Spec.validate_job(%{@tool_job | "risk_class" => "R9"})
    assert {:error, _} = Spec.validate_job(%{@tool_job | "category" => "root-shell"})
    assert {:error, _} = Spec.validate_job(%{@tool_job | "verification_plan" => ["vibes"]})
    assert {:error, _} = Spec.validate_job(%{@tool_job | "verification_plan" => ["secret_scan"]})
    assert {:error, _} = Spec.validate_job(Map.put(@tool_job, "version", "banana"))
  end

  test "a job may not squat on a kept tool's name" do
    assert {:error, errors} = Spec.validate_job(%{@tool_job | "name" => "qua_gates_run"})
    assert Enum.any?(errors, &String.contains?(&1, "kept tool"))
  end

  test "a well-formed skill job validates; a skill without frontmatter description does not" do
    assert {:ok, _} = Spec.validate_job(@skill_job)
    bad = put_in(@skill_job, ["contract", "frontmatter"], %{"name" => "ledger-readback"})
    assert {:error, _} = Spec.validate_job(bad)
    assert {:error, _} = Spec.validate_job(%{@skill_job | "name" => "snake_name"})
    assert {:error, _} = Spec.validate_job(%{@skill_job | "name" => "ledger-readback\n"})
  end
end
