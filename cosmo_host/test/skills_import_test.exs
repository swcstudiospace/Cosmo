defmodule Mix.Tasks.Skills.ImportTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Skills.Import

  @options [pack: "p", license: "MIT", repo: "https://example.test/r", commit: "abc"]

  defp convert(source), do: Import.convert("s", source, "/nonexistent/SKILL.md", @options)

  test "reads a plain, quoted or block description and keeps the body" do
    plain = convert("---\nname: s\ndescription: Does a thing.\n---\n# Title\nBody\n")
    assert plain["description"] == "Does a thing."
    assert plain["id"] == "p/s"
    assert plain["body"]["content"] =~ "# Title\nBody\n</content>"
    assert plain["body"]["content"] =~ "https://example.test/r (MIT)"

    assert convert("---\ndescription: \"Quoted: yes\"\n---\nx")["description"] == "Quoted: yes"

    block = convert("---\ndescription: >\n  Two\n  lines.\nversion: 1\n---\nx")
    assert block["description"] == "Two lines."
  end

  test "links to files that are not carried become plain text" do
    body =
      convert("[ref](references/a.md) [up](../b/SKILL.md) `../c.md` [web](https://x.test/y.md)")[
        "body"
      ]["content"]

    assert body =~ "ref (not carried: references/a.md)"
    assert body =~ "up (not carried: b/SKILL.md)"
    assert body =~ " c.md "
    assert body =~ "[web](https://x.test/y.md)"
  end

  test "a file without frontmatter is carried whole" do
    skill = convert("# Only text\n")
    assert skill["description"] == "s"
    assert skill["body"]["content"] =~ "# Only text"
  end
end
