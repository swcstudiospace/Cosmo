defmodule CosmoHost.Chat.PluginsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Chat.Plugins

  setup do
    base = Path.join(System.tmp_dir!(), "chat-plugins-#{System.unique_integer([:positive])}")
    File.mkdir_p!(base)
    on_exit(fn -> File.rm_rf!(base) end)
    %{base: base, dirs: [Path.join(base, "plugins")]}
  end

  defp put(base, rel, content) do
    path = Path.join(base, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end

  defp one(dirs), do: Plugins.list(dirs: dirs, builtin: false) |> List.first()

  test "reads a directory plugin and serves bodies without frontmatter", %{
    base: base,
    dirs: dirs
  } do
    put(
      base,
      "plugins/demo-1a2b/.claude-plugin/plugin.json",
      Jason.encode!(%{name: "demo", version: "1.2.0", description: "Demo plugin"})
    )

    put(base, "plugins/demo-1a2b/skills/group/review/SKILL.md", """
    ---
    name: review
    description: >-
      Reviews a change
      carefully.
    ---
    Look at the diff.
    """)

    put(base, "plugins/demo-1a2b/commands/deploy.md", """
    ---
    description: "Deploy \\"it\\""
    argument-hint: [env]
    ---
    Deploy to $ARGUMENTS.
    """)

    put(base, "plugins/demo-1a2b/agents/helper.md", "---\ndescription: |\n  Helps\n---\nbody")

    put(
      base,
      "plugins/demo-1a2b/.mcp.json",
      Jason.encode!(%{
        mcpServers: %{files: %{command: "mcp-files"}, docs: %{type: "sse", url: "https://x"}}
      })
    )

    put(
      base,
      "plugins/demo-1a2b/hooks/hooks.json",
      Jason.encode!(%{hooks: %{SessionStart: [], Stop: []}})
    )

    previous = Application.fetch_env(:cosmo_host, :mcp_servers)
    Application.put_env(:cosmo_host, :mcp_servers, %{"files" => ["/bin/true"]})

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, :mcp_servers, value)
        :error -> Application.delete_env(:cosmo_host, :mcp_servers)
      end
    end)

    assert %{id: "dir:demo-1a2b", name: "demo", version: "1.2.0", hooks: 2, errors: []} =
             plugin = one(dirs)

    assert [%{name: "review", description: "Reviews a change carefully."} = skill] = plugin.skills

    assert [%{name: "deploy", description: "Deploy \"it\"", argument_hint: "[env]"} = command] =
             plugin.commands

    assert [%{name: "helper", description: "Helps"}] = plugin.agents

    assert plugin.mcp == [
             %{name: "docs", transport: "sse", configured: false},
             %{name: "files", transport: "stdio", configured: true}
           ]

    assert Plugins.read(plugin, skill.ref) == {:ok, "Look at the diff.\n"}
    assert Plugins.read(plugin, command.ref) == {:ok, "Deploy to $ARGUMENTS.\n"}
    assert {:error, _} = Plugins.read(plugin, "../secret.md")
  end

  test "never follows symlinks inside a plugin, but resolves a symlinked plugin", %{
    base: base,
    dirs: dirs
  } do
    secret = put(base, "outside/secret.md", "secret")
    put(base, "real/commands/ok.md", "fine")
    File.ln_s!(secret, Path.join(base, "real/commands/leak.md"))
    File.ln_s!(Path.join(base, "outside"), Path.join(base, "real/skills"))
    File.mkdir_p!(Path.join(base, "plugins"))
    File.ln_s!(Path.join(base, "real"), Path.join(base, "plugins/linked"))

    plugin = one(dirs)

    assert plugin.id == "dir:linked"
    assert Enum.map(plugin.commands, & &1.name) == ["ok"]
    assert plugin.skills == []
    assert Enum.any?(plugin.errors, &(&1 =~ "leak.md"))

    # A file swapped for a symlink after listing is still refused.
    ok = Path.join(base, "real/commands/ok.md")
    File.rm!(ok)
    File.ln_s!(secret, ok)
    assert {:error, _} = Plugins.read(plugin, hd(plugin.commands).ref)
  end

  test "bad input yields errors, never a broken list", %{base: base, dirs: dirs} do
    put(base, "plugins/broken/plugin.json", "{nope")

    put(
      base,
      "plugins/escape/plugin.json",
      Jason.encode!(%{name: "escape", commands: "../x", skills: ["/etc"]})
    )

    put(base, "plugins/big/commands/huge.md", String.duplicate("a", 262_145))
    put(base, "plugins/big/commands/binary.md", <<0xFF, 0xFE>>)
    put(base, "plugins/not-a-plugin/README.md", "hello")

    plugins = Plugins.list(dirs: dirs, builtin: false)

    assert Enum.map(plugins, & &1.name) == ["big", "broken", "escape"]
    [big, broken, escape] = plugins
    assert big.commands == []
    assert length(big.errors) == 2
    assert [_] = broken.errors
    assert escape.commands == [] and escape.skills == []
    assert length(escape.errors) == 2
  end

  test "manifest paths are deduplicated and capped", %{base: base, dirs: dirs} do
    listed = Enum.map(1..40, &"s#{&1}")

    put(
      base,
      "plugins/many/plugin.json",
      Jason.encode!(%{skills: List.duplicate("s1", 5_000) ++ listed})
    )

    for dir <- listed, do: put(base, "plugins/many/#{dir}/SKILL.md", "---\nname: #{dir}\n---\n")

    plugin = one(dirs)

    assert Enum.map(plugin.skills, & &1.name) == Enum.take(listed, 32)
    assert [error] = plugin.errors
    assert error =~ "more than 32 paths"
  end

  test "walking a huge tree stops and records an error", %{base: base, dirs: dirs} do
    for n <- 1..5_001, do: put(base, "plugins/huge/commands/a/#{n}.txt", "")
    put(base, "plugins/huge/commands/z.md", "never reached")

    plugin = one(dirs)

    assert plugin.commands == []
    assert [error] = plugin.errors
    assert error =~ "stopped after 5000 directory entries"
  end

  test "a block scalar with multibyte whitespace stays valid UTF-8", %{base: base, dirs: dirs} do
    put(
      base,
      "plugins/wide/skills/a/SKILL.md",
      "---\nname: |\n  wide\n \u3000\ndescription: |\n  x\n \u3000\n  y\n---\nbody"
    )

    assert %{skills: [%{name: "wide", description: "x y"}], errors: []} = one(dirs)
  end

  test "chat override beats the global default, which beats the plugin's own", %{
    base: base,
    dirs: dirs
  } do
    put(base, "plugins/p/commands/a.md", "a")
    plugin = one(dirs)

    assert Plugins.enabled?(plugin, %{}, %{})
    refute Plugins.enabled?(plugin, %{plugin.id => false}, %{})
    assert Plugins.enabled?(plugin, %{plugin.id => false}, %{plugin.id => true})
    assert Plugins.enabled([plugin], %{}, %{plugin.id => false}) == []
  end

  test "default scan is cached and invalidated by directory changes", %{base: base, dirs: dirs} do
    previous = Application.fetch_env(:cosmo_host, :chat_plugin_dirs)
    Application.put_env(:cosmo_host, :chat_plugin_dirs, dirs)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, :chat_plugin_dirs, value)
        :error -> Application.delete_env(:cosmo_host, :chat_plugin_dirs)
      end

      :persistent_term.erase({Plugins, :scan})
    end)

    [plugins_dir] = dirs
    put(base, "plugins/one/plugin.json", Jason.encode!(%{name: "one"}))

    first = Plugins.list()
    second = Plugins.list()
    assert first == second
    assert Enum.any?(first, &(&1.id == "dir:one"))

    put(base, "plugins/two/.claude-plugin/plugin.json", Jason.encode!(%{name: "two"}))
    third = Plugins.list()
    assert Enum.any?(third, &(&1.id == "dir:two"))

    File.rm_rf!(Path.join(plugins_dir, "one"))
    fourth = Plugins.list()
    refute Enum.any?(fourth, &(&1.id == "dir:one"))

    put(base, "plugins/three/plugin.json", Jason.encode!(%{name: "three"}))
    uncached = Plugins.list(no_cache: true)
    assert Enum.any?(uncached, &(&1.id == "dir:three"))
  end

  test "carried packs are plugins and their skills read" do
    plugins = Plugins.list(dirs: [])

    assert [%{id: "builtin:core", default_enabled: true} = core | others] = plugins
    refute Enum.any?(others, & &1.default_enabled)
    refute Enum.any?(plugins, &(&1.id in ["builtin:prompts", "builtin:roster"]))

    # core/python keeps its text in sections beyond `body.content`.
    python = Enum.find(core.skills, &(&1.ref == "core/python"))
    assert {:ok, body} = Plugins.read(core, python.ref)
    assert body =~ "Decision tree"
  end
end
