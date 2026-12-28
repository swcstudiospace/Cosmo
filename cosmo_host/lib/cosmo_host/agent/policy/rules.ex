# Origin: wanda
defmodule CosmoHost.Agent.Policy.Rules do
  @moduledoc """
  The operator's rules: a decision, `allow`, `ask` or `deny`, for each tool that
  they name, in place of the one the tool declares. The core holds its own lines
  whatever they say: plan mode runs only reads, and an external action is never
  run without asking.

  `config :cosmo_host, :agent_rules` names the source: `nil` (no rules), the
  absolute path of a JSON file such as `{"tools": {"shell": "ask"}}`, or
  `{module, opts}` of this behaviour. The rules are read as each turn opens.
  When they cannot be read within 2 s, or are malformed, every tool is denied
  for that turn. So it is for a file in the agent's workspace, or reached
  through it: the agent's own tools could rewrite its rules. A rules file with
  more than one link is refused too: a hard link inside the workspace would let
  the agent rewrite the inode. The file is checked again through the opened
  descriptor, so a link swapped in after the path check cannot be read.
  """

  require Logger

  @type rules :: %{optional(String.t()) => String.t()}

  @callback rules(opts :: term()) :: {:ok, rules()} | {:error, term()}

  @behaviour __MODULE__

  @decisions ~w(allow ask deny)
  # Less than a caller of the session waits, since the session waits here.
  @read_ms 2_000
  @max_bytes 65_536

  @doc "`tools` with the decisions the configured rules give them."
  @spec apply_to([CosmoHost.Agent.Tools.tool()]) :: [CosmoHost.Agent.Tools.tool()]
  def apply_to(tools), do: apply_to(tools, Application.get_env(:cosmo_host, :agent_rules))

  @spec apply_to([CosmoHost.Agent.Tools.tool()], term()) :: [CosmoHost.Agent.Tools.tool()]
  def apply_to(tools, source) do
    case read(source) do
      {:ok, rules} ->
        # A rule that names no tool is most likely a slip.
        for name <- Map.keys(rules) -- Enum.map(tools, & &1.name) do
          Logger.debug("the agent rules name #{inspect(name)}, which is no tool of this session")
        end

        Enum.map(tools, &%{&1 | decision: Map.get(rules, &1.name, &1.decision)})

      {:error, reason} ->
        Logger.error(
          "the agent rules cannot be read, so every tool is denied: #{inspect(reason)}"
        )

        Enum.map(tools, &%{&1 | decision: "deny"})
    end
  end

  @doc "The rules of a source; a source that fails or takes too long gives an error."
  @spec read(term()) :: {:ok, rules()} | {:error, term()}
  # An empty environment variable names no file, like an unset one.
  def read(source) when source in [nil, ""], do: {:ok, %{}}
  def read(path) when is_binary(path), do: read({__MODULE__, path})

  def read({module, opts}) when is_atom(module) do
    task =
      Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
        guarded(module, opts)
      end)

    case Task.yield(task, @read_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> answer
      {:exit, reason} -> {:error, {:rules_crashed, reason}}
      _no_answer -> {:error, :no_answer}
    end
  end

  def read(_source), do: {:error, :invalid_source}

  # The file source. A relative path would name another file from another
  # working directory.
  @impl true
  def rules(path) do
    with :absolute <- Path.type(path),
         :outside <- place(path),
         {:ok, text} <- confined_contents(path),
         {:ok, %{"tools" => rules} = policy} when map_size(policy) == 1 <- decode(text) do
      {:ok, rules}
    else
      type when type in [:relative, :volumerelative] -> {:error, :relative_path}
      {:error, reason} -> {:error, reason}
      :inside -> {:error, :inside_workspace}
      _other -> {:error, :malformed}
    end
  end

  # The workspace is all that the tools and the shell's jail can write. No step
  # on the way to the file may be in it, the file included: a link there can be
  # pointed elsewhere, also between this look and the read.
  defp place(path) do
    case CosmoHost.Agent.Workspace.root() do
      nil ->
        :outside

      root ->
        roots = [root, root |> walk() |> hd()]
        steps = [Path.expand(path) | walk(path)]

        if Enum.any?(steps, fn step -> Enum.any?(roots, &within?(step, &1)) end),
          do: :inside,
          else: :outside
    end
  end

  defp within?(path, root), do: path == root or String.starts_with?(path, root <> "/")

  # Every path passed on the way to `path`, links followed, the last one first.
  # Symlink targets are resolved against the directory that holds the link, so
  # `..` in a link target is looked at from the right place. Past 40 links,
  # where opening fails too, they are no longer followed.
  defp walk(path), do: resolve(parts(path), [], [], 0)

  defp resolve([], done, visited, _links), do: [at(done) | visited]

  defp resolve([".." | rest], [], visited, links),
    do: resolve(rest, [], [at([]) | visited], links)

  defp resolve([".." | rest], done, visited, links) do
    parent = Enum.drop(done, -1)
    resolve(rest, parent, [at(parent) | visited], links)
  end

  defp resolve([part | rest], done, visited, links) do
    next = at(done ++ [part])
    visited = [next | visited]

    case links < 40 && File.read_link(next) do
      # The link is passed through; what it names is relative to where it is.
      {:ok, target} ->
        {target_parts, base} = link_target(target, done)
        resolve(target_parts ++ rest, base, visited, links + 1)

      _not_a_link ->
        resolve(rest, done ++ [part], visited, links)
    end
  end

  defp link_target(target, base) do
    case Path.split(target) do
      ["/" | rest] -> {clean(rest), []}
      parts -> {clean(parts), base}
    end
  end

  defp clean(parts), do: Enum.reject(parts, &(&1 in ["/", "."]))

  defp parts(path), do: path |> Path.split() |> clean()

  defp at([]), do: "/"
  defp at(parts), do: "/" <> Enum.join(parts, "/")

  # The file is opened once and read from that descriptor. It must be a single
  # linked regular file, still outside the workspace, and the path must still
  # name the same inode after the open: a component swapped for a link between
  # the check and the open cannot pass.
  defp confined_contents(path) do
    with {:ok, fd} <- :file.open(path, [:read, :raw, :binary]) do
      try do
        with {:ok, info} <- :file.read_file_info(fd),
             {:ok, opened} <- opened_info(info),
             :ok <- opened_confined(opened, info, path),
             {:ok, text} <- read_limited(fd) do
          {:ok, text}
        end
      after
        _ = :file.close(fd)
      end
    end
  end

  defp opened_info(
         {:file_info, size, :regular, _access, _at, _mt, _ct, _mode, links, major, minor, inode,
          _uid, _gid}
       ) do
    cond do
      links != 1 ->
        {:error, :hardlinked}

      size > @max_bytes ->
        {:error, :too_large}

      true ->
        {:ok, %{major: major, minor: minor, inode: inode}}
    end
  end

  defp opened_info(
         {:file_info, _size, _type, _access, _at, _mt, _ct, _mode, _links, _major, _minor, _inode,
          _uid, _gid}
       ),
       do: {:error, :not_regular}

  defp opened_info(_other), do: {:error, :not_regular}

  defp opened_confined(%{major: major, minor: minor, inode: inode} = info, _raw, path) do
    case opened_path(major, minor, inode) do
      {:ok, opened} ->
        if place(opened) == :inside, do: {:error, :inside_workspace}, else: :ok

      :unknown ->
        # Without /proc, anchor the opened descriptor to the path it came from.
        with {:ok, %File.Stat{type: :regular} = stat} <- File.stat(path),
             true <- stat.links == 1,
             true <- same_file?(stat, info),
             :outside <- place(path) do
          :ok
        else
          _ -> {:error, :unsafe_path}
        end
    end
  end

  defp same_file?(%File.Stat{} = stat, %{major: major, minor: minor, inode: inode}),
    do: stat.major_device == major and stat.minor_device == minor and stat.inode == inode

  # The descriptor's own path, resolved by the kernel, in this Linux host's /proc.
  defp opened_path(major, minor, inode) do
    case File.ls("/proc/self/fd") do
      {:ok, names} ->
        Enum.find_value(names, :unknown, fn name ->
          with {_, ""} <- Integer.parse(name),
               {:ok,
                %File.Stat{
                  type: :regular,
                  major_device: ^major,
                  minor_device: ^minor,
                  inode: ^inode
                }} <- File.stat("/proc/self/fd/#{name}"),
               {:ok, target} <- File.read_link("/proc/self/fd/#{name}") do
            {:ok, strip_deleted(target)}
          else
            _ -> nil
          end
        end)

      {:error, _reason} ->
        :unknown
    end
  end

  defp strip_deleted(path), do: String.replace_suffix(path, " (deleted)", "")

  defp read_limited(fd), do: read_limited(fd, [], 0)

  defp read_limited(_fd, _acc, size) when size > @max_bytes,
    do: {:error, :too_large}

  defp read_limited(fd, acc, size) do
    case :file.read(fd, @max_bytes + 1 - size) do
      {:ok, data} -> read_limited(fd, [data | acc], size + byte_size(data))
      :eof -> {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
      {:error, reason} -> {:error, reason}
    end
  end

  # A later line that names a tool again must not be lost without a word.
  defp decode(text) do
    unique = [
      object_start: fn _outer -> %{} end,
      object_push: fn key, value, object ->
        if is_map_key(object, key), do: throw(:repeated), else: Map.put(object, key, value)
      end,
      object_finish: fn object, outer -> {object, outer} end
    ]

    case JSON.decode(text, nil, unique) do
      {policy, _acc, rest} -> if String.trim(rest) == "", do: {:ok, policy}, else: :error
      {:error, _reason} -> :error
    end
  catch
    :throw, :repeated -> :error
  end

  defp guarded(module, opts) do
    case module.rules(opts) do
      {:ok, rules} when is_map(rules) -> well_formed(rules)
      {:error, reason} -> {:error, reason}
      _other -> {:error, :malformed}
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp well_formed(rules) do
    if Enum.all?(rules, fn {name, decision} -> is_binary(name) and decision in @decisions end),
      do: {:ok, rules},
      else: {:error, :malformed}
  end
end
