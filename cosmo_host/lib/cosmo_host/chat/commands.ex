defmodule CosmoHost.Chat.Commands do
  @moduledoc """
  Slash commands of the chat composer: the builtins plus every command
  and skill of the enabled plugins.

  Invoking a plugin entry submits its instructions to the agent in a
  `<cosmo_command>` envelope, which `parse_expanded/1` reads back for
  the transcript.
  """

  alias CosmoHost.Chat.Plugins

  @type command :: %{
          token: String.t(),
          kind: :builtin | :command | :skill,
          action: atom() | nil,
          plugin_id: String.t() | nil,
          plugin: String.t() | nil,
          ref: term(),
          description: String.t(),
          hint: String.t() | nil
        }

  @builtins [
    {:new, "Start a new chat", nil},
    {:rename, "Rename this chat", "<title>"},
    {:pin, "Pin this chat", nil},
    {:unpin, "Unpin this chat", nil},
    {:archive, "Archive this chat", nil},
    {:delete, "Delete this chat: /delete confirm", "confirm"},
    {:plan, "Switch to plan mode", nil},
    {:execute, "Switch to execute mode", nil},
    {:stop, "Stop the running turn", nil},
    {:retry, "Retry the last turn", nil},
    {:pause, "Pause the agent", nil},
    {:resume, "Resume a paused agent", nil},
    {:provider, "Choose the model provider", "<muse|grokbot>"},
    {:plugins, "Manage plugins", nil},
    {:help, "List commands", nil}
  ]

  @max_chars 100_000
  # Bound on the substituted body before its characters are counted.
  @max_bytes 4 * @max_chars
  @closing "\n<\/instructions>\n<\/cosmo_command>"

  @doc "The commands the chat itself implements."
  @spec builtins() :: [command()]
  def builtins do
    for {action, description, hint} <- @builtins do
      %{
        token: Atom.to_string(action),
        kind: :builtin,
        action: action,
        plugin_id: nil,
        plugin: nil,
        ref: nil,
        description: description,
        hint: hint
      }
    end
  end

  @doc """
  Builtins, then the bare `<name>` of every plugin entry whose name is
  unique and not a builtin's, then every entry as `<plugin>:<name>`.
  Inside one plugin a command shadows a skill of the same name.

  `<plugin>` is the slug of the plugin's name. A directory plugin that
  shares its slug (ignoring case) with another enabled plugin, or uses a
  builtin pack's, gets `<slug>-<directory>` instead, so that no plugin
  can take over another's tokens.
  """
  @spec catalog([Plugins.plugin()]) :: [command()]
  def catalog(enabled_plugins) do
    builtins = builtins()

    qualified =
      enabled_plugins
      |> plugin_slugs()
      |> Enum.flat_map(fn {plugin, slug} -> entries(plugin, slug) end)

    counts = Enum.frequencies_by(qualified, fn {name, _command} -> name end)
    taken = MapSet.new(builtins, & &1.token)

    bare =
      for {name, command} <- qualified,
          counts[name] == 1,
          not MapSet.member?(taken, name),
          do: %{command | token: name}

    builtins ++ bare ++ Enum.map(qualified, fn {_name, command} -> command end)
  end

  @doc "Completions for a draft that is still a single `/token`."
  @spec suggest([command()], String.t(), non_neg_integer()) :: [command()]
  def suggest(catalog, draft, limit \\ 8) do
    case Regex.run(~r{\A/([^\s]*)\z}, draft) do
      [_, query] ->
        query = String.downcase(query)

        {prefixed, others} =
          Enum.split_with(catalog, &String.starts_with?(String.downcase(&1.token), query))

        containing = Enum.filter(others, &String.contains?(String.downcase(&1.token), query))
        Enum.take(prefixed ++ containing, limit)

      nil ->
        []
    end
  end

  @doc """
  What submitting the draft means. `/ultrathink <request>` is the
  engine's own planning command, so it stays a message.
  """
  @spec parse(String.t(), [command()]) ::
          :blank
          | {:message, String.t()}
          | {:builtin, atom(), String.t()}
          | {:invoke, command(), String.t()}
          | {:unknown, String.t()}
  def parse(draft, catalog) do
    text = String.trim(draft)

    case Regex.run(~r{\A/([A-Za-z0-9][A-Za-z0-9_.:-]*)(?:\s+(.*))?\z}s, text) do
      nil when text == "" ->
        :blank

      nil ->
        {:message, text}

      [_, "ultrathink" | _] ->
        {:message, text}

      [_, token | rest] ->
        args = List.first(rest, "")

        case Enum.find(catalog, &(&1.token == token)) do
          nil -> {:unknown, token}
          %{kind: :builtin, action: action} -> {:builtin, action, args}
          command -> {:invoke, command, args}
        end
    end
  end

  @doc "The content to submit for a plugin command or skill."
  @spec expand(command(), String.t(), [Plugins.plugin()]) ::
          {:ok, String.t()} | {:error, String.t()}
  def expand(command, args, plugins) do
    with %{} = plugin <- Enum.find(plugins, &(&1.id == command.plugin_id)),
         {:ok, body} <- Plugins.read(plugin, command.ref),
         {:ok, body} <- substitute(body, args) do
      name = String.replace(command.plugin, ~r/["<>\x00-\x1f]/, "-")
      suffix = if args == "", do: "", else: "\n\n" <> args

      content =
        "<cosmo_command name=\"#{command.token}\" plugin=\"#{name}\">\n<instructions>\n" <>
          body <> @closing <> suffix

      if String.length(content) > @max_chars, do: too_long(command), else: {:ok, content}
    else
      nil -> {:error, "/#{command.token} is not available: its plugin is not enabled"}
      :too_long -> too_long(command)
      {:error, _} = error -> error
    end
  end

  @doc "Reads back content produced by `expand/3`."
  @spec parse_expanded(String.t()) ::
          {:ok,
           %{token: String.t(), plugin: String.t(), instructions: String.t(), args: String.t()}}
          | :error
  def parse_expanded(content) do
    header = ~r/\A<cosmo_command name="([^"\n]*)" plugin="([^"\n]*)">\n<instructions>\n/

    with [matched, token, plugin] <- Regex.run(header, content),
         rest = binary_part(content, byte_size(matched), byte_size(content) - byte_size(matched)),
         [instructions, tail] <- :binary.split(rest, @closing),
         {:ok, args} <- args_of(tail) do
      {:ok, %{token: token, plugin: plugin, instructions: instructions, args: args}}
    else
      _ -> :error
    end
  end

  defp args_of(""), do: {:ok, ""}
  defp args_of("\n\n" <> args), do: {:ok, args}
  defp args_of(_tail), do: :error

  # The closing tag of the envelope is escaped inside the body, so the first
  # occurrence after the header is the real one.
  defp substitute(body, args) do
    parts = String.split(body, "$ARGUMENTS")

    if byte_size(body) + (length(parts) - 1) * byte_size(args) > @max_bytes do
      :too_long
    else
      {:ok, parts |> Enum.join(args) |> String.replace("<\/cosmo_command>", "<\\/cosmo_command>")}
    end
  end

  defp too_long(command) do
    {:error, "/#{command.token} expands to more than #{@max_chars} characters"}
  end

  # `{plugin, slug}` in the order given. Slugs are compared downcased
  # because `suggest/3` ignores case.
  defp plugin_slugs(plugins) do
    # Builtin slugs stay reserved while their pack is disabled.
    reserved =
      for %{source: :builtin, name: name} <- Plugins.list(dirs: []),
          into: MapSet.new(),
          do: String.downcase(slug(name))

    plain = Enum.map(plugins, &{&1, slug(&1.name)})
    counts = Enum.frequencies_by(plain, fn {_plugin, slug} -> String.downcase(slug) end)

    contested =
      for {%{source: :directory, id: id}, slug} <- plain,
          key <- [String.downcase(slug)],
          counts[key] > 1 or MapSet.member?(reserved, key),
          into: MapSet.new(),
          do: id

    contested = spread_contested(plain, contested)

    taken =
      for {plugin, slug} <- plain,
          not MapSet.member?(contested, plugin.id),
          into: reserved,
          do: String.downcase(slug)

    {slugged, _taken} =
      Enum.map_reduce(plain, taken, fn {plugin, slug}, taken ->
        slug =
          if MapSet.member?(contested, plugin.id),
            do: unique_slug(directory_slug(plugin, slug), taken, 1),
            else: slug

        {{plugin, slug}, MapSet.put(taken, String.downcase(slug))}
      end)

    slugged
  end

  # A plugin named like another's suffixed slug is contested too.
  defp spread_contested(plain, contested) do
    suffixed =
      for {plugin, slug} <- plain,
          MapSet.member?(contested, plugin.id),
          into: MapSet.new(),
          do: String.downcase(directory_slug(plugin, slug))

    more =
      for {%{source: :directory, id: id}, slug} <- plain,
          not MapSet.member?(contested, id),
          MapSet.member?(suffixed, String.downcase(slug)),
          into: MapSet.new(),
          do: id

    if MapSet.size(more) == 0,
      do: contested,
      else: spread_contested(plain, MapSet.union(contested, more))
  end

  defp directory_slug(%{id: "dir:" <> directory}, slug), do: slug <> "-" <> slug(directory)

  # `{bare name, command}` for each command and unshadowed skill of one plugin.
  defp entries(plugin, slug) do
    commands = Enum.map(plugin.commands, &entry(plugin, slug, :command, &1, &1.argument_hint))
    skills = Enum.map(plugin.skills, &entry(plugin, slug, :skill, &1, nil))

    Enum.uniq_by(commands ++ skills, fn {name, _command} -> name end)
  end

  defp entry(plugin, slug, kind, item, hint) do
    name = slug(item.name)

    {name,
     %{
       token: slug <> ":" <> name,
       kind: kind,
       action: nil,
       plugin_id: plugin.id,
       plugin: plugin.name,
       ref: item.ref,
       description: item.description,
       hint: hint
     }}
  end

  # A name in the token charset, starting with a letter or digit.
  defp slug(name) do
    slug =
      name
      |> String.replace(~r/[^A-Za-z0-9_.-]+/u, "-")
      |> String.replace(~r/\A[_.-]+/, "")

    if slug == "", do: "unnamed", else: slug
  end

  defp unique_slug(base, taken, n) do
    slug = if n == 1, do: base, else: "#{base}-#{n}"

    if MapSet.member?(taken, String.downcase(slug)),
      do: unique_slug(base, taken, n + 1),
      else: slug
  end
end
