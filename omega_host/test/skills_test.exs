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
    assert {:ok, _} = Skills.read("core/omega-prime")
  end
end
