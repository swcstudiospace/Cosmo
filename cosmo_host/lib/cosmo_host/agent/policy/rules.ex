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
  through it: the agent's own tools could rewrite its rules.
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
    task = Task.async(fn -> guarded(module, opts) end)

    case Task.yield(task, @read_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> answer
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
         # Only a regular file: opening a pipe would wait for a writer.
         {:ok, %File.Stat{type: :regular}} <- File.stat(path),
         {:ok, text} <- contents(path),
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
  # Past 40 links, where opening fails too, they are no longer followed.
  defp walk(path), do: walk(Path.split(path), ["/"], 0)

  defp walk([], steps, _links), do: steps
  defp walk(["/" | rest], steps, links), do: walk(rest, ["/" | steps], links)
  defp walk(["." | rest], steps, links), do: walk(rest, steps, links)

  defp walk([".." | rest], [at | _] = steps, links),
    do: walk(rest, [Path.dirname(at) | steps], links)

  defp walk([part | rest], [at | _] = steps, links) do
    next = Path.join(at, part)

    case links < 40 && File.read_link(next) do
      # The link is passed through; what it names is relative to where it is.
      {:ok, target} -> walk(Path.split(target) ++ rest, [at, next | steps], links + 1)
      _not_a_link -> walk(rest, [next | steps], links)
    end
  end

  # The cap holds for the bytes that are read: a file may grow after any look at its size.
  defp contents(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, @max_bytes + 1)) do
      {:ok, text} when is_binary(text) and byte_size(text) > @max_bytes -> {:error, :too_large}
      {:ok, text} when is_binary(text) -> {:ok, text}
      {:ok, :eof} -> {:ok, ""}
      {:ok, {:error, reason}} -> {:error, reason}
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
