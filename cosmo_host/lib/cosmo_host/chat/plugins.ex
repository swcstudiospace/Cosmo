defmodule CosmoHost.Chat.Plugins do
  @moduledoc """
  The chat plugin harness: what a chat can invoke.

  Two sources. The skill packs carried in `priv/skills` are builtin
  plugins (`builtin:<pack>`). Every immediate subdirectory of the
  plugin directories holding a Claude, Grok, Cursor or Codex plugin is
  a directory plugin (`dir:<directory name>`).

  Directory plugins are data only: nothing in them is executed (hooks
  are counted, MCP servers are listed), manifest paths must stay
  inside the plugin root, symlinks below that root are never followed,
  oversized files are skipped, and the number of manifest paths and of
  directory entries visited is bounded.
  """

  alias CosmoHost.Skills

  require Logger

  @type skill :: %{name: String.t(), description: String.t(), ref: term()}
  @type command :: %{
          name: String.t(),
          description: String.t(),
          argument_hint: String.t() | nil,
          ref: term()
        }
  @type agent :: %{name: String.t(), description: String.t()}
  @type mcp :: %{name: String.t(), transport: String.t(), configured: boolean()}
  @type plugin :: %{
          id: String.t(),
          name: String.t(),
          description: String.t(),
          version: String.t() | nil,
          source: :builtin | :directory,
          root: Path.t() | nil,
          skills: [skill()],
          commands: [command()],
          agents: [agent()],
          mcp: [mcp()],
          hooks: non_neg_integer(),
          errors: [String.t()],
          default_enabled: boolean()
        }

  @manifests [
    ".claude-plugin/plugin.json",
    ".grok-plugin/plugin.json",
    ".cursor-plugin/plugin.json",
    ".codex-plugin/plugin.json",
    "plugin.json"
  ]
  @default_dirs ["~/.omega-host/plugins", "~/.grok/installed-plugins"]
  @hidden_packs ["prompts", "roster"]
  @max_plugins 200
  @max_items 500
  @max_file_bytes 262_144
  @max_errors 50
  @max_paths 32
  @max_entries 5_000
  @max_name 200
  @max_description 500
  @skill_depth 3
  @command_depth 5
  @cache {__MODULE__, :builtin}
  @scan_cache {__MODULE__, :scan}
  @fingerprint_entries 20_000
  # Frontmatter sits at the top of a file; the body is only read on invocation.
  @head_bytes 8_192

  @doc """
  All plugins: builtin packs first (core first), then directory plugins
  sorted by name.

  Options: `dirs:` replaces `dirs/0`; `builtin: false` leaves the
  carried packs out; `no_cache: true` bypasses the directory scan cache.
  """
  @spec list(keyword()) :: [plugin()]
  def list(opts \\ []) do
    builtin = if Keyword.get(opts, :builtin, true), do: builtin_plugins(), else: []
    builtin ++ directory_plugins_for(opts)
  end

  @doc """
  The plugin directories: `:chat_plugin_dirs`, else
  `COSMO_PLUGIN_DIRS` (`:`-separated), else the defaults under the home
  directory.
  """
  @spec dirs() :: [Path.t()]
  def dirs do
    configured =
      Application.get_env(:cosmo_host, :chat_plugin_dirs) || env_dirs() || @default_dirs

    Enum.map(configured, &Path.expand/1)
  end

  @doc "Whether a plugin is on: the chat override, else the global default, else its own."
  @spec enabled?(plugin(), map(), map()) :: boolean()
  def enabled?(%{id: id, default_enabled: default}, defaults, overrides) do
    case overrides do
      %{^id => value} -> value
      _ -> Map.get(defaults, id, default)
    end
  end

  @doc "The enabled plugins, in the order given."
  @spec enabled([plugin()], map(), map()) :: [plugin()]
  def enabled(plugins, defaults, overrides) do
    Enum.filter(plugins, &enabled?(&1, defaults, overrides))
  end

  @doc "The instruction body of one of the plugin's skills or commands."
  @spec read(plugin(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def read(plugin, ref) do
    if Enum.any?(plugin.skills, &(&1.ref == ref)) or Enum.any?(plugin.commands, &(&1.ref == ref)) do
      read_ref(plugin, ref)
    else
      {:error, "#{plugin.name} has no such skill or command"}
    end
  end

  defp read_ref(%{source: :builtin}, id) do
    with {:ok, %{"content" => content}} <- Skills.read(id, "cosmo-chat") do
      skill_body(id, content)
    end
  end

  defp read_ref(%{source: :directory, root: root}, rel) do
    case read_file(root, rel) do
      {:ok, text} ->
        {_meta, body} = frontmatter(text)
        {:ok, body}

      {:error, reason} ->
        {:error, "#{rel}: #{reason}"}

      :missing ->
        {:error, "#{rel}: no such file"}
    end
  end

  # Most carried skills have one section, `body.content`. Some keep their
  # text in further sections (content being only the title), so every
  # text section is served, in file order.
  defp skill_body(id, raw) do
    with {:ok, %Jason.OrderedObject{} = doc} <- Jason.decode(raw, objects: :ordered_objects),
         %Jason.OrderedObject{values: sections} <- doc["body"],
         [_ | _] = texts <- for({_key, text} <- sections, is_binary(text), do: text) do
      {:ok, Enum.join(texts, "\n\n")}
    else
      _ -> {:error, "#{id} has no instruction body"}
    end
  end

  defp env_dirs do
    case System.get_env("COSMO_PLUGIN_DIRS") do
      nil -> nil
      value -> String.split(value, ":", trim: true)
    end
  end

  # Builtin packs

  defp builtin_plugins do
    path = Path.join(Skills.root(), "manifest.json")

    key =
      case File.stat(path, time: :posix) do
        {:ok, %File.Stat{mtime: mtime, size: size}} -> {path, mtime, size}
        {:error, reason} -> {path, reason}
      end

    case :persistent_term.get(@cache, nil) do
      {^key, plugins} ->
        plugins

      _ ->
        load_builtin(key)
    end
  end

  defp load_builtin(key) do
    case Skills.list() do
      {:ok, entries} ->
        plugins =
          entries
          |> Enum.reject(&(&1["pack"] in @hidden_packs))
          |> Enum.group_by(& &1["pack"])
          |> Enum.sort_by(fn {pack, _} -> {pack != "core", pack} end)
          |> Enum.map(fn {pack, pack_entries} -> builtin_plugin(pack, pack_entries) end)

        :persistent_term.put(@cache, {key, plugins})
        plugins

      {:error, reason} ->
        Logger.warning("chat plugins: carried packs unavailable: #{reason}")
        []
    end
  end

  defp builtin_plugin(pack, entries) do
    {skills, errors} =
      entries
      |> Enum.take(@max_items)
      |> Enum.map_reduce([], fn entry, errors ->
        case builtin_skill(entry) do
          {:ok, skill} -> {skill, errors}
          {:error, message} -> {nil, [message | errors]}
        end
      end)

    %{
      id: "builtin:" <> pack,
      name: pack,
      description: "Carried #{pack} skills",
      version: nil,
      source: :builtin,
      root: nil,
      skills: Enum.reject(skills, &is_nil/1),
      commands: [],
      agents: [],
      mcp: [],
      hooks: 0,
      errors: errors |> Enum.reverse() |> Enum.take(@max_errors),
      default_enabled: pack == "core"
    }
  end

  defp builtin_skill(%{"id" => id, "name" => name, "path" => path}) do
    with {:ok, raw} <- File.read(Path.join(Skills.root(), path)),
         {:ok, %{} = doc} <- Jason.decode(raw) do
      {:ok,
       %{
         name: clean_name(doc["name"]) || name,
         description: description(doc["description"]),
         ref: id
       }}
    else
      _ -> {:error, "#{id}: unreadable"}
    end
  end

  # Directory plugins

  defp directory_plugins_for(opts) do
    if Keyword.has_key?(opts, :dirs) or
         not Keyword.get(opts, :builtin, true) or
         Keyword.get(opts, :no_cache, false) do
      directory_plugins(Keyword.get_lazy(opts, :dirs, &dirs/0))
    else
      cached_directory_plugins()
    end
  end

  defp cached_directory_plugins do
    dirs = dirs()

    case scan_fingerprint(dirs) do
      {:error, :fingerprint} ->
        directory_plugins(dirs)

      fingerprint ->
        case :persistent_term.get(@scan_cache, nil) do
          {^fingerprint, plugins} ->
            plugins

          _ ->
            plugins = directory_plugins(dirs)
            :persistent_term.put(@scan_cache, {fingerprint, plugins})
            plugins
        end
    end
  end

  defp scan_fingerprint(dirs) do
    {
      dirs,
      mcp_names(),
      Enum.map(dirs, &dir_fingerprint/1),
      stat_fingerprint(Path.join(Skills.root(), "manifest.json"))
    }
  rescue
    _ -> {:error, :fingerprint}
  catch
    _, _ -> {:error, :fingerprint}
  end

  defp mcp_names do
    case Application.get_env(:cosmo_host, :mcp_servers, %{}) do
      servers when is_map(servers) ->
        servers
        |> Map.keys()
        |> Enum.map(&mcp_name/1)
        |> Enum.uniq()
        |> Enum.sort()

      _ ->
        []
    end
  end

  defp mcp_name(name) when is_binary(name), do: name
  defp mcp_name(name) when is_atom(name), do: Atom.to_string(name)
  defp mcp_name(name), do: inspect(name)

  # Every entry in the tree, files and directories alike: adding or editing a
  # skill or command inside an existing plugin changes the fingerprint too.
  defp dir_fingerprint(dir), do: walk_fingerprint(dir, "", [], 0)

  defp walk_fingerprint(_dir, _rel, _acc, count) when count >= @fingerprint_entries,
    do: {:error, :too_many}

  defp walk_fingerprint(dir, rel, acc, count) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.reduce_while({:ok, acc, count}, fn name, {:ok, acc, count} ->
          path = Path.join(dir, name)
          relpath = if rel == "", do: name, else: rel <> "/" <> name

          case File.stat(path, time: :posix) do
            {:ok, %File.Stat{type: :directory, mtime: mtime}} ->
              case walk_fingerprint(path, relpath, [{relpath, :dir, mtime} | acc], count + 1) do
                {:ok, acc, count} -> {:cont, {:ok, acc, count}}
                {:error, reason} -> {:halt, {:error, reason}}
              end

            {:ok, %File.Stat{type: type, mtime: mtime, size: size}} ->
              {:cont, {:ok, [{relpath, type, mtime, size} | acc], count + 1}}

            {:error, reason} ->
              {:cont, {:ok, [{relpath, :error, reason} | acc], count + 1}}
          end
        end)
        |> case do
          {:ok, acc, count} -> {:ok, Enum.reverse(acc), count}
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    _ -> {:error, :stat}
  end

  defp stat_fingerprint(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime, size: size}} -> {mtime, size}
      {:error, reason} -> {:error, reason}
    end
  rescue
    _ -> {:error, :stat}
  end

  defp directory_plugins(dirs) do
    mcp_configured = MapSet.new(mcp_names())

    dirs
    |> Enum.flat_map(&candidates/1)
    |> Enum.uniq_by(fn {dir_name, _root} -> dir_name end)
    |> Stream.map(fn {dir_name, root} -> directory_plugin(dir_name, root, mcp_configured) end)
    |> Stream.reject(&is_nil/1)
    |> Enum.take(@max_plugins)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
  end

  defp candidates(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.flat_map(fn name ->
          with true <- valid_dir_name?(name),
               {:ok, root} <- plugin_root(dir, name) do
            [{name, root}]
          else
            _ -> []
          end
        end)

      {:error, _} ->
        []
    end
  end

  defp valid_dir_name?(name) do
    String.valid?(name) and byte_size(name) <= @max_name - 4 and
      not String.starts_with?(name, ".") and not String.match?(name, ~r/[\x00-\x1f\x7f]/)
  end

  # The plugin directory itself may be a symlink; it is resolved here, once.
  defp plugin_root(dir, name) do
    path = Path.join(dir, name)

    root =
      case File.read_link(path) do
        {:ok, target} -> Path.expand(target, dir)
        {:error, _} -> path
      end

    if File.dir?(root), do: {:ok, root}, else: :error
  end

  defp directory_plugin(dir_name, root, mcp_configured) do
    {manifest, errors} = manifest(root)

    if manifest || directory?(root, "skills") || directory?(root, "commands") do
      manifest = manifest || %{}
      {skills, errors} = skills(root, manifest, errors)
      {commands, errors} = commands(root, manifest, errors)
      {agents, errors} = agents(root, manifest, errors)
      {mcp, errors} = mcp(root, manifest, mcp_configured, errors)
      {hooks, errors} = hooks(root, errors)

      %{
        id: "dir:" <> dir_name,
        name: clean_name(manifest["name"]) || dir_name,
        description: description(manifest["description"]),
        version: clean_name(manifest["version"]),
        source: :directory,
        root: root,
        skills: skills,
        commands: commands,
        agents: agents,
        mcp: mcp,
        hooks: hooks,
        errors: errors |> Enum.reverse() |> Enum.take(@max_errors),
        default_enabled: true
      }
    end
  end

  # `nil` when there is no manifest; an empty map plus an error when it is broken.
  defp manifest(root) do
    Enum.reduce_while(@manifests, {nil, []}, fn rel, none ->
      case read_json(root, rel) do
        :missing -> {:cont, none}
        {:ok, manifest} -> {:halt, {manifest, []}}
        {:error, reason} -> {:halt, {%{}, ["#{rel}: #{reason}"]}}
      end
    end)
  end

  defp skills(root, manifest, errors) do
    {paths, errors} = component_paths(root, manifest, "skills", errors)
    {files, errors} = files(root, paths, @skill_depth, &(&1 == "SKILL.md"), errors)

    items(root, files, errors, fn rel, meta ->
      fallback =
        case Path.dirname(rel) do
          "." -> Path.basename(root)
          parent -> Path.basename(parent)
        end

      %{
        name: clean_name(meta["name"]) || fallback,
        description: description(meta["description"]),
        ref: rel
      }
    end)
  end

  defp commands(root, manifest, errors) do
    {paths, errors} = component_paths(root, manifest, "commands", errors)
    {files, errors} = files(root, paths, @command_depth, &markdown?/1, errors)

    items(root, files, errors, fn rel, meta ->
      %{
        name: Path.basename(rel, ".md"),
        description: description(meta["description"]),
        argument_hint: blank_to_nil(description(meta["argument-hint"])),
        ref: rel
      }
    end)
  end

  defp agents(root, manifest, errors) do
    {paths, errors} = component_paths(root, manifest, "agents", errors)
    {files, errors} = files(root, paths, 0, &markdown?/1, errors)

    items(root, files, errors, fn rel, meta ->
      %{
        name: clean_name(meta["name"]) || Path.basename(rel, ".md"),
        description: description(meta["description"])
      }
    end)
  end

  defp markdown?(name), do: String.ends_with?(name, ".md")

  defp items(root, files, errors, build) do
    {items, errors} =
      files
      |> Enum.take(@max_items)
      |> Enum.reduce({[], errors}, fn rel, {items, errors} ->
        case read_head(root, rel) do
          {:ok, text} ->
            {meta, _body} = frontmatter(text)

            if Enum.all?(Map.values(meta), &String.valid?/1),
              do: {[build.(rel, meta) | items], errors},
              else: {items, ["#{rel}: frontmatter is not valid UTF-8" | errors]}

          {:error, reason} ->
            {items, ["#{rel}: #{reason}" | errors]}

          :missing ->
            {items, errors}
        end
      end)

    {items |> Enum.reverse() |> Enum.uniq_by(& &1.name), errors}
  end

  # The manifest's paths for one component kind, or the conventional directory.
  defp component_paths(root, manifest, key, errors) do
    case manifest[key] do
      nil ->
        {[key], errors}

      value ->
        {listed, excess} = value |> List.wrap() |> Enum.uniq() |> Enum.split(@max_paths)

        errors =
          if excess == [],
            do: errors,
            else: ["#{key}: more than #{@max_paths} paths, the rest ignored" | errors]

        {paths, errors} =
          Enum.reduce(listed, {[], errors}, fn path, {paths, errors} ->
            case safe_path(root, path) do
              {:ok, rel} -> {[rel | paths], errors}
              :error -> {paths, ["#{key}: unsafe path #{inspect(path, limit: 20)}" | errors]}
            end
          end)

        {paths |> Enum.reverse() |> Enum.uniq(), errors}
    end
  end

  defp safe_path(root, path) when is_binary(path) do
    if String.valid?(path) and not String.contains?(path, <<0>>),
      do: Path.safe_relative(path, root),
      else: :error
  end

  defp safe_path(_root, _path), do: :error

  # The regular files under the given paths that `match?` accepts, at most
  # `max_depth` directories below each path. A path may name a file itself.
  # The walks share one budget of visited entries, negative once exceeded.
  defp files(root, paths, max_depth, match?, errors) do
    {files, errors, left} =
      Enum.reduce(paths, {[], errors, @max_entries}, fn rel, {files, errors, left} = acc ->
        case lstat_within(root, rel) do
          {:ok, :directory} ->
            walk(root, rel, max_depth, match?, acc)

          {:ok, :regular} ->
            if markdown?(rel), do: {[rel | files], errors, left}, else: acc

          {:error, reason} ->
            {files, ["#{rel}: #{reason}" | errors], left}

          _ ->
            acc
        end
      end)

    errors =
      if left < 0,
        do: ["stopped after #{@max_entries} directory entries" | errors],
        else: errors

    {files |> Enum.reverse() |> Enum.uniq(), errors}
  end

  defp walk(root, rel, depth, match?, acc) do
    case File.ls(Path.join(root, rel)) do
      {:ok, names} ->
        names
        |> Enum.filter(&(String.valid?(&1) and not String.starts_with?(&1, ".")))
        |> Enum.sort()
        |> Enum.reduce_while(acc, fn
          _name, {files, errors, left} when left <= 0 ->
            {:halt, {files, errors, -1}}

          name, {files, errors, left} ->
            {:cont, visit(root, rel, name, depth, match?, {files, errors, left - 1})}
        end)

      {:error, _} ->
        acc
    end
  end

  defp visit(root, rel, name, depth, match?, {files, errors, left} = acc) do
    child = if rel == "", do: name, else: rel <> "/" <> name

    case File.lstat(Path.join(root, child)) do
      {:ok, %File.Stat{type: :directory}} when depth > 0 ->
        walk(root, child, depth - 1, match?, acc)

      {:ok, %File.Stat{type: :regular}} ->
        if match?.(name), do: {[child | files], errors, left}, else: acc

      {:ok, %File.Stat{type: :symlink}} ->
        {files, ["#{child}: skipped symlink" | errors], left}

      _ ->
        acc
    end
  end

  defp mcp(root, manifest, configured, errors) do
    {from_file, errors} =
      case read_json(root, ".mcp.json") do
        {:ok, %{"mcpServers" => servers}} when is_map(servers) -> {servers, errors}
        # Claude plugins may also list the servers at the top level.
        {:ok, servers} -> {servers, errors}
        :missing -> {%{}, errors}
        {:error, reason} -> {%{}, [".mcp.json: #{reason}" | errors]}
      end

    from_manifest =
      case manifest["mcpServers"] do
        servers when is_map(servers) -> servers
        _ -> %{}
      end

    servers =
      from_manifest
      |> Map.merge(from_file)
      |> Enum.filter(fn {_name, spec} ->
        is_map(spec) and Enum.any?(["command", "url", "type"], &Map.has_key?(spec, &1))
      end)
      |> Enum.sort()
      |> Enum.take(@max_items)
      |> Enum.map(fn {name, spec} ->
        %{
          name: String.slice(name, 0, @max_name),
          transport: transport(spec),
          configured: MapSet.member?(configured, name)
        }
      end)

    {servers, errors}
  end

  defp transport(%{"command" => command}) when command not in [nil, ""], do: "stdio"
  defp transport(%{"type" => type}) when is_binary(type), do: String.slice(type, 0, 32)
  defp transport(_spec), do: "http"

  defp hooks(root, errors) do
    case read_json(root, "hooks/hooks.json") do
      {:ok, %{"hooks" => hooks}} when is_map(hooks) -> {map_size(hooks), errors}
      {:ok, _} -> {0, errors}
      :missing -> {0, errors}
      {:error, reason} -> {0, ["hooks/hooks.json: #{reason}" | errors]}
    end
  end

  # Files below a plugin root

  # The type of `rel`, refusing any symlink on the way to it.
  defp lstat_within(root, rel) do
    rel
    |> Path.split()
    |> Enum.reduce_while({root, {:ok, :directory}}, fn segment, {parent, _} ->
      path = Path.join(parent, segment)

      case File.lstat(path) do
        {:ok, %File.Stat{type: :symlink}} -> {:halt, {path, {:error, "skipped symlink"}}}
        {:ok, %File.Stat{type: type}} -> {:cont, {path, {:ok, type}}}
        {:error, _} -> {:halt, {path, :missing}}
      end
    end)
    |> elem(1)
  end

  defp directory?(root, rel), do: lstat_within(root, rel) == {:ok, :directory}

  defp read_file(root, rel) do
    with {:ok, path} <- checked_file(root, rel),
         {:ok, content} <- File.read(path) do
      if String.valid?(content), do: {:ok, content}, else: {:error, "not valid UTF-8"}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      :missing -> :missing
    end
  end

  # The file's head, enough for its frontmatter, valid UTF-8. The scan that
  # lists plugins reads 500-odd skill files: validating each whole body there
  # was most of its cost.
  defp read_head(root, rel) do
    with {:ok, path} <- checked_file(root, rel) do
      case File.open(path, [:read, :binary, :raw], &IO.binread(&1, @head_bytes)) do
        {:ok, data} when is_binary(data) -> valid_head(data)
        {:ok, :eof} -> {:ok, ""}
        {:ok, {:error, reason}} -> {:error, "unreadable (#{reason})"}
        {:error, reason} -> {:error, "unreadable (#{reason})"}
      end
    end
  end

  # A head cut mid-character: a valid prefix ending within 3 bytes of the cut.
  defp valid_head(data) do
    size = byte_size(data)

    cond do
      String.valid?(data) ->
        {:ok, data}

      size == @head_bytes ->
        Enum.find_value(1..3, fn drop ->
          part = binary_part(data, 0, size - drop)
          if String.valid?(part), do: {:ok, part}
        end) || {:error, "not valid UTF-8"}

      true ->
        {:error, "not valid UTF-8"}
    end
  end

  # A regular file inside the plugin root, within the size cap.
  defp checked_file(root, rel) do
    path = Path.join(root, rel)

    with {:ok, :regular} <- lstat_within(root, rel),
         {:ok, %File.Stat{size: size}} when size <= @max_file_bytes <- File.lstat(path) do
      {:ok, path}
    else
      {:ok, %File.Stat{}} -> {:error, "larger than #{@max_file_bytes} bytes"}
      {:ok, _type} -> {:error, "not a regular file"}
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "unreadable (#{reason})"}
      :missing -> :missing
    end
  end

  defp read_json(root, rel) do
    with {:ok, content} <- read_file(root, rel) do
      case Jason.decode(content) do
        {:ok, %{} = map} -> {:ok, map}
        _ -> {:error, "not a JSON object"}
      end
    end
  end

  # Text

  defp clean_name(value) when is_binary(value) do
    value
    |> String.replace(~r/[\x00-\x1f\x7f]/, " ")
    |> String.trim()
    |> String.slice(0, @max_name)
    |> blank_to_nil()
  end

  defp clean_name(_value), do: nil

  defp description(value) when is_binary(value) do
    value
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.slice(0, @max_description)
  end

  defp description(_value), do: ""

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Frontmatter: a YAML subset, top-level scalar keys only.

  defp frontmatter(text) do
    text = text |> String.replace_prefix("\uFEFF", "") |> String.replace("\r\n", "\n")

    with "---\n" <> rest <- text,
         [head, body] <- Regex.split(~r/^(?:---|\.\.\.)[ \t]*$/m, rest, parts: 2) do
      {parse_head(String.split(head, "\n"), %{}), String.trim_leading(body, "\n")}
    else
      _ -> {%{}, text}
    end
  end

  defp parse_head([], meta), do: meta

  defp parse_head([line | rest], meta) do
    case Regex.run(~r/\A(name|description|argument-hint):(?:[ \t]+(.*))?\z/, line) do
      [_, key | value] ->
        {continuation, rest} = Enum.split_while(rest, &continuation?/1)
        value = value |> List.first("") |> String.trim()
        parse_head(rest, Map.put(meta, key, scalar(value, continuation)))

      nil ->
        parse_head(rest, meta)
    end
  end

  defp continuation?(line), do: line == "" or String.starts_with?(line, [" ", "\t"])

  # Indentation is spaces and tabs only: cutting by any wider notion of
  # whitespace could split a multibyte character.
  defp scalar("|" <> _indicators, lines) do
    indent =
      lines
      |> Enum.reject(&(unindent(&1) == ""))
      |> Enum.map(&(byte_size(&1) - byte_size(unindent(&1))))
      |> Enum.min(fn -> 0 end)

    lines
    |> Enum.map_join("\n", fn line ->
      if byte_size(line) > indent and unindent(line) != "",
        do: binary_part(line, indent, byte_size(line) - indent),
        else: ""
    end)
    |> String.trim_trailing()
  end

  defp scalar(">" <> _indicators, lines), do: fold(lines)

  defp scalar("\"" <> _ = value, lines) do
    joined = fold([value | lines])

    case Regex.run(~r/\A"((?:[^"\\]|\\.)*)"/s, joined) do
      [_, inner] -> Regex.replace(~r/\\(.)/s, inner, fn _, char -> unescape(char) end)
      nil -> joined
    end
  end

  defp scalar("'" <> _ = value, lines) do
    joined = fold([value | lines])

    case Regex.run(~r/\A'((?:[^']|'')*)'/s, joined) do
      [_, inner] -> String.replace(inner, "''", "'")
      nil -> joined
    end
  end

  defp scalar(value, lines) do
    value = String.replace(value, ~r/(\A|[ \t])#.*\z/, "")
    fold([value | lines])
  end

  # YAML line folding: lines join with a space, a blank line is a newline.
  defp fold(lines) do
    lines
    |> Enum.map(&String.trim/1)
    |> Enum.reduce("", fn
      "", acc -> acc <> "\n"
      line, "" -> line
      line, acc -> if String.ends_with?(acc, "\n"), do: acc <> line, else: acc <> " " <> line
    end)
    |> String.trim()
  end

  defp unindent(<<char, rest::binary>>) when char in [?\s, ?\t], do: unindent(rest)
  defp unindent(line), do: line

  defp unescape("n"), do: "\n"
  defp unescape("t"), do: "\t"
  defp unescape(char), do: char
end
