defmodule OmegaHost.SkillsTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Skills

  # Skills are carried as data (keep-list D1–D6): the manifest must
  # exist, every pack must be present, and a load must return bytes
  # whose sha256 matches the manifest — the load proof in test form.
  # The live receipt re-runs the same check over HTTP.

  test "the carry manifest loads with all six packs" do
    assert {:ok, counts} = Skills.counts()

    for pack <- ["core", "redteam", "prime-agent", "prompts", "commands", "roster"] do
      assert Map.has_key?(counts, pack), "pack #{pack} missing from the carry"
    end
  end

  test "a carried file loads and its bytes hash to the manifest value" do
    assert {:ok, %{"entry" => entry, "content" => content}} = Skills.read("core-directives")
    assert Skills.sha256(content) == entry["sha256"]
    assert byte_size(content) == entry["bytes"]
  end

  test "an unknown name is refused, and the router skill is carried" do
    assert {:error, _} = Skills.read("no-such-skill")
    assert {:ok, _} = Skills.read("core/prime")
  end

  test "a converted skill serves as SKILL.json with XML-tagged body sections" do
    assert {:ok, %{"entry" => entry, "content" => content}} = Skills.read("core/rust")
    assert entry["path"] == "core/rust/SKILL.json"
    assert {:ok, doc} = Jason.decode(content)
    assert doc["schema_version"] == "1.0.0"
    assert doc["name"] == "rust"
    assert doc["id"] == "core/rust"
    assert is_map(doc["body"]) and map_size(doc["body"]) > 0

    for {section, text} <- doc["body"] do
      assert String.starts_with?(text, "<" <> section <> ">")
      assert String.ends_with?(text, "</" <> section <> ">")
    end
  end

  # Every carried skill, not only core/rust: section keys are XML
  # tag names (digit-leading keys such as "1-acknowledge-immediately"
  # are invalid XML Names), each section must be wrapped in its tag,
  # each referenced_files path must resolve relative to the skill's
  # directory to an existing file, and command definitions must use
  # the real omega-prime server and /omega-<name> command forms.
  test "every carried skill has valid XML section tags and resolvable referenced_files" do
    assert {:ok, entries} = Skills.list()
    assert entries != [], "manifest must not be empty"

    for entry <- entries do
      skill_dir =
        Skills.root()
        |> Path.join(entry["path"])
        |> Path.dirname()

      doc =
        Skills.root()
        |> Path.join(entry["path"])
        |> File.read!()
        |> Jason.decode!()

      assert is_map(doc["body"]) and map_size(doc["body"]) > 0,
             "#{entry["id"]} has no body sections"

      for {section, text} <- doc["body"] do
        assert Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9._-]*\z/, section),
               "#{entry["id"]} section #{inspect(section)} is not a valid XML tag name"

        assert String.starts_with?(text, "<" <> section <> ">"),
               "#{entry["id"]} section #{section} does not start with <#{section}>"

        assert String.ends_with?(text, "</" <> section <> ">"),
               "#{entry["id"]} section #{section} does not end with </#{section}>"
      end

      assert is_list(doc["referenced_files"]),
             "#{entry["id"]} referenced_files must be a list"

      for ref <- doc["referenced_files"] do
        assert %{"path" => path} = ref
        assert is_binary(path)

        expanded = Path.expand(path, skill_dir)

        assert Path.type(path) == :relative and
                 String.starts_with?(expanded, Path.expand(skill_dir) <> "/") and
                 File.regular?(expanded),
               "#{entry["id"]} referenced_files entry #{inspect(path)} must resolve to a regular file inside its skill directory"
      end

      # Bodies also link auxiliary files (e.g. trackplan-dispatch's
      # prompt-template.md, redteam's ../GRAMMAR.md) that may not be
      # declared in referenced_files; those links must resolve too.
      body_text = doc["body"] |> Map.values() |> Enum.join("\n")

      for link <- body_link_targets(body_text) do
        expanded = Path.expand(link, skill_dir)

        if String.starts_with?(expanded, Path.expand(Skills.root()) <> "/") do
          assert File.regular?(expanded),
                 "#{entry["id"]} body link #{inspect(link)} must resolve to a regular file inside the skills tree"
        else
          host_root =
            Skills.root() |> Path.expand() |> Path.dirname() |> Path.dirname()

          assert File.regular?(expanded) or File.regular?(Path.expand(link, host_root)),
                 "#{entry["id"]} body link #{inspect(link)} escapes the skills tree and does not resolve to a regular file"
        end
      end

      if entry["pack"] == "commands" do
        body_text = doc["body"] |> Map.values() |> Enum.join("\n")

        assert body_text =~ "`omega-prime` MCP server",
               "#{entry["id"]} must call the `omega-prime` MCP server"

        assert body_text =~ "/omega-#{entry["name"]}",
               "#{entry["id"]} body must call exactly /omega-#{entry["name"]} (server commands were not renamed)"
      end
    end

    ids = Enum.map(entries, & &1["id"])
    assert length(ids) == length(Enum.uniq(ids)), "skill ids must be unique after de-prefixing"
    assert length(entries) == 111, "carry must still hold 111 entries"
  end

  test "legacy omega-prefixed ids, prompt assembly, and roster seat resolve" do
    assert {:ok, %{"entry" => %{"id" => "commands/audit"}}} = Skills.read("commands/omega-audit")
    assert {:ok, %{"entry" => %{"id" => "core/prime"}}} = Skills.read("core/omega-prime")
    assert {:ok, %{"entry" => %{"id" => "prompts/bot-00-prime"}}} = Skills.read("prompts/bot-00-omega-prime")
    # Bare twins de-prefixing collided restore pre-de-prefix targets.
    assert {:ok, %{"entry" => %{"id" => "commands/desk-bootstrap"}}} = Skills.read("omega-desk-bootstrap")
    assert {:ok, %{"entry" => %{"id" => "core/desk-bootstrap"}}} = Skills.read("desk-bootstrap")
    assert {:ok, %{"entry" => %{"id" => "commands/lead-pack"}}} = Skills.read("omega-lead-pack")
    assert {:ok, %{"entry" => %{"id" => "core/lead-pack"}}} = Skills.read("lead-pack")
    assert {:ok, %{"entry" => %{"id" => "commands/verification-receipts"}}} = Skills.read("omega-verification-receipts")
    assert {:ok, %{"entry" => %{"id" => "core/verification-receipts"}}} = Skills.read("verification-receipts")
    assert {:error, _} = Skills.read("omega-prime")
    assert {:error, _} = Skills.read("prime")
    assert {:ok, xml} = Skills.assembled_prompt()
    assert xml =~ "<core_directives" and xml =~ "<agent id="
    assert {:ok, roster} = Skills.roster()
    assert roster["metadata"]["seat"] == "bot-00-omega-prime"
    assert roster["metadata"]["short"] == "omega_prime"
    assert "omega_command" in roster["tools"]
    assert length(roster["tools"]) == roster["metadata"]["tool_count"]
  end

  test "skills.build refuses partial, malformed, absolute and escaping referenced_files" do
    tmp = Path.join(System.tmp_dir!(), "omega-host-skills-build-#{:erlang.unique_integer([:positive])}")
    skill_dir = Path.join(tmp, "priv/skills/core/widget")
    File.mkdir_p!(skill_dir)

    write_skill = fn refs ->
      doc = %{"name" => "widget", "id" => "core/widget", "pack" => "core",
              "body" => %{"content" => "<content>x</content>"}, "referenced_files" => refs}
      File.write!(Path.join(skill_dir, "SKILL.json"), Jason.encode!(doc))
    end

    File.write!(Path.join(tmp, "priv/skills/manifest.json"),
      Jason.encode!(%{"count" => 111, "entries" => []}) |> then(fn _ -> Jason.encode!(%{"count" => 111, "entries" => List.duplicate(%{}, 111)}) end))

    try do
      File.cd!(tmp, fn ->
        write_skill.([])
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
        manifest_before = File.read!(Path.join(tmp, "priv/skills/manifest.json"))
        assert_raise RuntimeError, ~r/malformed/, fn -> write_skill.(["plain"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert_raise RuntimeError, ~r/relative path/, fn -> write_skill.(["/etc/passwd"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert_raise RuntimeError, ~r/relative path/, fn -> write_skill.(["../../outside"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert File.read!(Path.join(tmp, "priv/skills/manifest.json")) == manifest_before
        File.rm!(Path.join(tmp, "priv/skills/manifest.json"))
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
        refute File.exists?(Path.join(tmp, "priv/skills/manifest.json"))
        File.write!(Path.join(tmp, "priv/skills/manifest.json"), "not json")
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "skills.build refuses a missing or empty skills root instead of writing count:0" do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "omega-host-skills-build-#{:erlang.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp)

    try do
      File.cd!(tmp, fn ->
        assert_raise RuntimeError, ~r/skills root not found/, fn ->
          Mix.Tasks.Skills.Build.run([])
        end

        File.mkdir_p!(Path.join(tmp, "priv/skills"))

        assert_raise RuntimeError, ~r/no SKILL\.json files/, fn ->
          Mix.Tasks.Skills.Build.run([])
        end

        refute File.exists?(Path.join(tmp, "priv/skills/manifest.json"))
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "manifest entries agree with each SKILL.json's declared id, pack and name" do
    assert {:ok, entries} = Skills.list()

    for entry <- entries do
      assert [pack, name, "SKILL.json"] = Path.split(entry["path"])
      assert entry["pack"] == pack
      assert entry["name"] == name
      assert entry["id"] == pack <> "/" <> name

      doc =
        Skills.root()
        |> Path.join(entry["path"])
        |> File.read!()
        |> Jason.decode!()

      assert doc["id"] == entry["id"]
      assert doc["pack"] == entry["pack"]
      assert doc["name"] == entry["name"]
    end
  end

  defp body_link_targets(text) do
    markdown =
      Regex.scan(~r/\]\(([^)\s]+)\)/, text) |> Enum.map(fn [_, t] -> t end)

    backticked =
      Regex.scan(~r/`((?:\.\.\/)+[\w.\/-]+\.(?:md|json))`/, text)
      |> Enum.map(fn [_, t] -> t end)

    (markdown ++ backticked)
    |> Enum.map(fn t -> t |> String.split("#") |> hd() end)
    |> Enum.filter(&(String.ends_with?(&1, ".md") or String.ends_with?(&1, ".json")))
    |> Enum.reject(&String.contains?(&1, "://"))
    |> Enum.reject(&String.starts_with?(&1, "/"))
  end
end
