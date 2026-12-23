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

      for %{"path" => path} <- List.wrap(doc["referenced_files"]) do
        assert File.exists?(Path.expand(path, skill_dir)),
               "#{entry["id"]} referenced_files entry #{inspect(path)} does not resolve relative to its skill directory"
      end

      if entry["pack"] == "commands" do
        body_text = doc["body"] |> Map.values() |> Enum.join("\n")

        assert body_text =~ "`omega-prime` MCP server",
               "#{entry["id"]} must call the `omega-prime` MCP server"

        refute body_text =~ "`prime` MCP server",
               "#{entry["id"]} must not call the nonexistent `prime` MCP server"

        assert body_text =~ "`/omega-",
               "#{entry["id"]} must place the /omega-<name> command"
      end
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
end
