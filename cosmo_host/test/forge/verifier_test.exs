defmodule CosmoHost.Forge.VerifierTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Forge.Verifier

  @tool_job %{
    "kind" => "tool",
    "name" => "ping_tool",
    "verification_plan" => ["unit_tests", "secret_scan", "supply_chain"]
  }

  @module """
  defmodule PingTool do
    def __forge__, do: %{"name" => "ping_tool"}
    def run(_args), do: {:ok, %{"pong" => true}}
  end
  """

  @tests """
  ExUnit.start()

  defmodule PingToolTest do
    use ExUnit.Case

    test "pongs" do
      assert {:ok, %{"pong" => true}} = PingTool.run(%{})
    end

    test "pongs again" do
      assert {:ok, _} = PingTool.run(%{"x" => 1})
    end
  end
  """

  setup do
    dir = Path.join(System.tmp_dir!(), "forge-verifier-#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  test "trees that split the same bytes into other files have other refs" do
    refute Verifier.content_ref([{"tool.ex", "a"}, {"z.md", "b"}]) ==
             Verifier.content_ref([{"tool.ex", <<"a", "z.md", 0, "b">>}])

    refute Verifier.content_ref([{"a", "xb"}, {"c", ""}]) ==
             Verifier.content_ref([{"a", "x"}, {"bc", ""}])
  end

  test "candidate_ref is content-addressed and .git is not part of the artefact", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    ref = Verifier.candidate_ref(dir)

    File.mkdir_p!(Path.join(dir, ".git"))
    File.write!(Path.join(dir, ".git/HEAD"), "ref: refs/heads/main")
    assert Verifier.candidate_ref(dir) == ref

    File.write!(Path.join(dir, "ping_tool.ex"), @module <> "\n# changed\n")
    assert Verifier.candidate_ref(dir) != ref
  end

  test "candidate_tests measures the candidate's own suite in the subprocess runner", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    File.write!(Path.join(dir, "ping_tool_test.exs"), @tests)
    assert {:ok, %{"tests" => 2, "failures" => 0}} = Verifier.candidate_tests(dir)
  end

  test "a clean candidate passes its plan end to end", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    File.write!(Path.join(dir, "ping_tool_test.exs"), @tests)

    report = Verifier.verify_candidate(@tool_job, dir)
    assert report["verdict"] == "pass", inspect(report)
    unit = Enum.find(report["checks"], &(&1["name"] == "unit_tests"))
    assert unit["status"] == "pass"
    assert unit["detail"] =~ "2 candidate tests, 0 failures"
  end

  test "a secret in the candidate fails the scan leg (and only the scan leg)", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    File.write!(Path.join(dir, "ping_tool_test.exs"), @tests)
    File.write!(Path.join(dir, "leak.ex"), "api_key = \"sk-1234567890abcdef\"\n")

    report = Verifier.verify_candidate(@tool_job, dir)
    assert report["verdict"] == "fail"
    scan = Enum.find(report["checks"], &(&1["name"] == "secret_scan"))
    assert scan["status"] == "fail"
    unit = Enum.find(report["checks"], &(&1["name"] == "unit_tests"))
    assert unit["status"] == "pass"
  end

  # A host file outside the candidate dir; following a link to it would
  # trip the secret scan and put its marker in the hash.
  defp outside_secret(dir) do
    path = dir <> "-outside"
    File.write!(path, "api_key = \"sk-OUTSIDE1234567890abcdef\"\n")
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "a symlink out of the candidate dir is rejected and never followed", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    File.mkdir_p!(Path.join(dir, ".hidden"))
    File.ln_s!(outside_secret(dir), Path.join(dir, ".hidden/leak.ex"))

    report = Verifier.verify_candidate(@tool_job, dir)

    assert report["verdict"] == "fail"
    assert [%{"name" => "candidate_tree", "status" => "fail"} = check] = report["checks"]
    assert check["detail"] =~ "\".hidden/leak.ex\" is a symlink"
    assert report["candidate_ref"] == nil
    refute inspect(report) =~ "OUTSIDE1234567890"
    assert {:error, _} = Verifier.staged_files(dir)
    assert {:error, _} = Verifier.candidate_tests(dir)
  end

  test "a candidate declaring a dependency fails the supply-chain leg", %{dir: dir} do
    File.write!(Path.join(dir, "ping_tool.ex"), @module)
    File.write!(Path.join(dir, "forge.json"), ~s({"deps": ["evil_package"]}))

    job = %{@tool_job | "verification_plan" => ["supply_chain"]}
    report = Verifier.verify_candidate(job, dir)
    assert report["verdict"] == "fail"
  end

  test "skill legs: frontmatter parses, and a stub body fails the content policy", %{dir: dir} do
    job = %{
      "kind" => "skill",
      "name" => "some-skill",
      "verification_plan" => ["frontmatter_parse", "content_policy"]
    }

    File.write!(Path.join(dir, "SKILL.md"), """
    ---
    name: some-skill
    description: Does a small useful thing.
    ---

    # Some Skill

    TODO: write me
    """)

    report = Verifier.verify_candidate(job, dir)
    assert report["verdict"] == "fail"
    policy = Enum.find(report["checks"], &(&1["name"] == "content_policy"))
    assert policy["status"] == "fail"

    {:ok, parsed} = Verifier.parse_skill(Path.join(dir, "SKILL.md"))
    assert parsed["name"] == "some-skill"
  end
end
