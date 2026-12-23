defmodule OmegaHost.SkillsTest do
  use ExUnit.Case, async: true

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
