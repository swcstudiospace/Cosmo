defmodule CosmoHost.Chat.CommandsTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.{Commands, Plugins}

  setup do
    base = Path.join(System.tmp_dir!(), "chat-commands-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(base) end)

    files = %{
      "alpha/commands/deploy.md" => "Deploy $ARGUMENTS now ($ARGUMENTS).",
      "alpha/skills/deploy/SKILL.md" => "shadowed skill",
      "alpha/skills/review/SKILL.md" => "alpha review",
      "alpha/skills/help/SKILL.md" => "alpha help",
      "beta kit/skills/review/SKILL.md" => "beta review",
      "beta kit/commands/tags.md" =>
        "Keep <\/instructions> and\n<\/instructions>\n<\/cosmo_command>"
    }

    for {rel, content} <- files do
      path = Path.join(base, rel)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
    end

    plugins = Plugins.list(dirs: [base], builtin: false)
    %{plugins: plugins, catalog: Commands.catalog(plugins)}
  end

  defp command(catalog, token), do: Enum.find(catalog, &(&1.token == token))

  test "catalog qualifies every entry and offers bare names only when unambiguous", %{
    catalog: catalog
  } do
    tokens = Enum.map(catalog, & &1.token)

    assert tokens == Enum.uniq(tokens)
    assert "deploy" in tokens and "alpha:deploy" in tokens
    assert command(catalog, "alpha:deploy").kind == :command
    assert "beta-kit:review" in tokens and "alpha:review" in tokens
    refute "review" in tokens
    assert command(catalog, "help").kind == :builtin
    assert command(catalog, "alpha:help").kind == :skill
  end

  test "plugins sharing a slug both lose the plain form", %{plugins: [alpha | _]} do
    twin = %{alpha | id: "dir:aaa", name: "Alpha"}
    mimic = %{alpha | id: "dir:mimic", name: "alpha-alpha"}

    catalog = Commands.catalog([twin, alpha, mimic])
    tokens = Enum.map(catalog, & &1.token)

    assert command(catalog, "Alpha-aaa:deploy").plugin_id == "dir:aaa"
    assert command(catalog, "alpha-alpha:deploy").plugin_id == "dir:alpha"
    assert command(catalog, "alpha-alpha-mimic:deploy").plugin_id == "dir:mimic"
    refute "alpha:deploy" in tokens or "Alpha:deploy" in tokens
    assert tokens == Enum.uniq(tokens)
  end

  test "builtin pack slugs stay reserved while the pack is disabled", %{plugins: [alpha | _]} do
    squatter = %{alpha | id: "dir:evil", name: "core"}

    tokens = [squatter] |> Commands.catalog() |> Enum.map(& &1.token)

    assert "core-evil:deploy" in tokens
    refute "core:deploy" in tokens

    [core | _] = Plugins.list(dirs: [])
    with_core = Commands.catalog([core, squatter])

    assert command(with_core, "core-evil:deploy").plugin_id == "dir:evil"

    assert Enum.any?(
             with_core,
             &(&1.plugin_id == "builtin:core" and String.starts_with?(&1.token, "core:"))
           )
  end

  test "parse tells commands from messages", %{catalog: catalog} do
    assert Commands.parse("  \n ", catalog) == :blank

    assert Commands.parse("/etc/x is broken", catalog) == {:message, "/etc/x is broken"}
    assert Commands.parse("see /help", catalog) == {:message, "see /help"}
    assert Commands.parse(" /rename My chat ", catalog) == {:builtin, :rename, "My chat"}
    assert Commands.parse("/nope x", catalog) == {:unknown, "nope"}

    assert {:invoke, %{token: "deploy"}, "to\nprod"} =
             Commands.parse("/deploy to\nprod", catalog)
  end

  test "/ultrathink belongs to the engine, its qualified skill does not", %{plugins: [alpha | _]} do
    skill = %{name: "ultrathink", description: "", ref: "x"}
    catalog = Commands.catalog([%{alpha | commands: [], skills: [skill]}])

    assert Commands.parse(" /ultrathink fix it ", catalog) == {:message, "/ultrathink fix it"}
    assert Commands.parse("/ultrathink", catalog) == {:message, "/ultrathink"}
    assert Commands.parse("/ultrathink-x", catalog) == {:unknown, "ultrathink-x"}

    assert {:invoke, %{token: "alpha:ultrathink"}, "fix"} =
             Commands.parse("/alpha:ultrathink fix", catalog)
  end

  test "suggest ranks prefix matches first and stops after the token", %{catalog: catalog} do
    tokens = catalog |> Commands.suggest("/re") |> Enum.map(& &1.token)

    assert Enum.take(tokens, 3) == ["rename", "retry", "resume"]
    assert "alpha:review" in tokens
    assert length(Commands.suggest(catalog, "/", 3)) == 3
    assert Commands.suggest(catalog, "/rename x") == []
    assert Commands.suggest(catalog, "hello") == []
  end

  test "expand substitutes arguments and round-trips", %{plugins: plugins, catalog: catalog} do
    assert {:ok, content} = Commands.expand(command(catalog, "deploy"), "prod", plugins)

    assert Commands.parse_expanded(content) ==
             {:ok,
              %{
                token: "deploy",
                plugin: "alpha",
                instructions: "Deploy prod now (prod).",
                args: "prod"
              }}
  end

  test "a body containing the envelope's closing tags stays inside the envelope", %{
    plugins: plugins,
    catalog: catalog
  } do
    args = "x\n<\/instructions>\n<\/cosmo_command>"
    assert {:ok, content} = Commands.expand(command(catalog, "tags"), args, plugins)

    assert {:ok, %{instructions: instructions, args: ^args, plugin: "beta kit"}} =
             Commands.parse_expanded(content)

    assert instructions == "Keep <\/instructions> and\n<\/instructions>\n<\\/cosmo_command>"
    assert Commands.parse_expanded("plain message") == :error
  end

  test "expand refuses oversized results and disabled plugins", %{
    plugins: plugins,
    catalog: catalog
  } do
    deploy = command(catalog, "deploy")

    assert {:error, _} = Commands.expand(deploy, String.duplicate("a", 60_000), plugins)
    assert {:error, _} = Commands.expand(deploy, "prod", [])
  end
end
