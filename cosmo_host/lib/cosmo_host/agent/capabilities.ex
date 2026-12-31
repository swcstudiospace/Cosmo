defmodule CosmoHost.Agent.Capabilities do
  @moduledoc """
  A capability registry resolving skills, memory and prompts across the
  workspace, user and bundled roots, with provenance.

  Roots are searched in precedence order (default: workspace, user, bundled,
  or the explicit `:roots` option). The first root holding the named file wins;
  provenance records the root kind, absolute root, path, SHA-256 digest, byte
  size and mtime, so callers can audit what was served.

      roots = [
        %{kind: "workspace", root: "/repo"},
        %{kind: "user", root: "~/.omega-host/capabilities"},
        %{kind: "bundled", root: "/app/priv/skills"}
      ]

      Capabilities.resolve("skill", "core/rust", roots: roots)

  A root's layout is `<root>/skills/...`, `<root>/memory/...` and
  `<root>/prompts/...` (or `<root>/<name>` for a generic kind). Missing roots
  are skipped, never errors. Bundled carried skills from `CosmoHost.Skills` are
  a fallback for skills when no root has them and `:bundled_skills` is not
  `false`.
  """

  alias CosmoHost.Skills

  @kinds %{
    "skill" => "skills",
    "skills" => "skills",
    "memory" => "memory",
    "memories" => "memory",
    "prompt" => "prompts",
    "prompts" => "prompts"
  }

  @kind_order ["skills", "memory", "prompts"]
  @extensions ["", ".json", ".md", ".txt"]

  @type provenance :: %{String.t() => term()}

  @doc """
  The roots in precedence order. Explicit `:roots` (a list of maps with
  `:kind`/`:root` or `:path`, optionally `:precedence`) override the defaults;
  otherwise workspace, user and bundled roots are returned.
  """
  @spec roots(keyword()) :: [map()]
  def roots(opts \\ []) do
    case Keyword.get(opts, :roots) do
      roots when is_list(roots) ->
        roots
        |> Enum.map(&normalize_root/1)
        |> Enum.reject(&is_nil/1)
        |> Enum.sort_by(&{-(&1["precedence"] || 0), root_index(&1, roots)}, :asc)

      _other ->
        workspace =
          Keyword.get(opts, :workspace) ||
            Application.get_env(:cosmo_host, :agent_workspace_dir) ||
            File.cwd!()

        user =
          Keyword.get(opts, :user_root) ||
            Application.get_env(:cosmo_host, :agent_capability_user_dir) ||
            Path.expand("~/.omega-host/capabilities")

        bundled =
          Keyword.get(opts, :bundled_root) ||
            Application.get_env(:cosmo_host, :agent_capability_bundled_dir) ||
            Path.join(Application.app_dir(:cosmo_host, "priv"), "capabilities")

        [
          %{"kind" => "workspace", "root" => Path.expand(workspace), "precedence" => 3},
          %{"kind" => "user", "root" => Path.expand(user), "precedence" => 2},
          %{"kind" => "bundled", "root" => Path.expand(bundled), "precedence" => 1}
        ]
    end
  end

  defp root_index(root, roots) do
    Enum.find_index(roots, fn
      %{root: r} -> Path.expand(r) == root["root"]
      %{"root" => r} -> Path.expand(r) == root["root"]
      {_kind, r} when is_binary(r) -> Path.expand(r) == root["root"]
      _other -> false
    end) || 0
  end

  defp normalize_root(%{kind: kind, root: root}), do: normalize_root(%{kind: kind, path: root})

  defp normalize_root(%{kind: kind, path: path} = root) when is_binary(path) do
    case normalize_root_kind(kind) do
      nil ->
        nil

      kind ->
        precedence =
          case Map.get(root, :precedence) || Map.get(root, "precedence") do
            n when is_integer(n) -> n
            _other -> default_precedence(kind)
          end

        %{"kind" => kind, "root" => Path.expand(path), "precedence" => precedence}
    end
  end

  defp normalize_root(%{"kind" => kind, "root" => path}),
    do: normalize_root(%{kind: kind, path: path})

  defp normalize_root(%{"kind" => kind, "path" => path}),
    do: normalize_root(%{kind: kind, path: path})

  defp normalize_root({kind, path}) when is_binary(path),
    do: normalize_root(%{kind: kind, path: path})

  defp normalize_root(_other), do: nil

  defp normalize_root_kind(kind) when is_atom(kind) and not is_nil(kind),
    do: Atom.to_string(kind)

  defp normalize_root_kind(kind) when is_binary(kind) and kind != "", do: kind
  defp normalize_root_kind(_kind), do: nil

  defp default_precedence("workspace"), do: 3
  defp default_precedence("user"), do: 2
  defp default_precedence("bundled"), do: 1
  defp default_precedence(_kind), do: 0

  @doc "Resolve one capability across roots, returning its content and provenance."
  @spec resolve(String.t(), String.t(), keyword()) :: {:ok, provenance()} | {:error, atom()}
  def resolve(kind, name, opts \\ [])

  def resolve(kind, name, opts) when is_binary(name) do
    with {:ok, canonical} <- canonical_kind(kind),
         true <- valid_name?(name) || {:error, :invalid_name} do
      found =
        Enum.find_value(roots(opts), fn root ->
          case find_in_root(root, canonical, name) do
            {:ok, entry} -> entry
            :missing -> nil
          end
        end)

      cond do
        found != nil ->
          {:ok, found}

        canonical == "skills" and Keyword.get(opts, :bundled_skills, true) != false ->
          bundled_skill(name, opts)

        true ->
          {:error, :not_found}
      end
    end
  end

  def resolve(_kind, _name, _opts), do: {:error, :invalid_name}

  @doc "Read a capability's content and provenance."
  @spec read(String.t(), String.t(), keyword()) ::
          {:ok, binary(), provenance()} | {:error, atom()}
  def read(kind, name, opts \\ []) do
    with {:ok, %{"content" => content} = entry} <- resolve(kind, name, opts),
         do: {:ok, content, entry}
  end

  @doc "List resolved capabilities for every kind, or for one kind."
  @spec list(keyword()) :: {:ok, [provenance()]} | {:error, atom()}
  def list(opts \\ []) when is_list(opts) do
    entries =
      for kind <- @kind_order,
          name <- names(kind, opts),
          {:ok, entry} <- [resolve(kind, name, opts)] do
        entry
      end

    {:ok, Enum.sort_by(entries, &{&1["kind"], &1["name"]})}
  end

  @doc "List resolved capabilities of one `kind`."
  @spec list(String.t(), keyword()) :: {:ok, [provenance()]} | {:error, atom()}
  def list(kind, opts) when is_binary(kind) and is_list(opts) do
    with {:ok, canonical} <- canonical_kind(kind) do
      entries =
        for name <- names(canonical, opts),
            {:ok, entry} <- [resolve(canonical, name, opts)] do
          entry
        end

      {:ok, Enum.sort_by(entries, & &1["name"])}
    end
  end

  @doc "The capability names held by the roots for one `kind`."
  @spec names(String.t(), keyword()) :: [String.t()]
  def names(kind, opts \\ []) do
    with {:ok, canonical} <- canonical_kind(kind) do
      roots(opts)
      |> Enum.flat_map(&names_in_root(&1, canonical))
      |> Enum.uniq()
      |> Enum.sort()
    else
      _error -> []
    end
  end

  @doc "The canonical kind name (`skills`, `memory` or `prompts`)."
  @spec canonical_kind(term()) :: {:ok, String.t()} | {:error, :unknown_kind}
  def canonical_kind(kind) when is_binary(kind) do
    case Map.fetch(@kinds, kind) do
      {:ok, canonical} -> {:ok, canonical}
      :error -> {:error, :unknown_kind}
    end
  end

  def canonical_kind(_kind), do: {:error, :unknown_kind}

  defp valid_name?(name) do
    name != "" and String.valid?(name) and not String.contains?(name, "..") and
      not String.starts_with?(name, "/") and not String.contains?(name, <<0>>)
  end

  defp find_in_root(root, kind, name) do
    base = root["root"]

    paths =
      for candidate <- candidates(base, kind, name),
          abs = Path.expand(candidate),
          inside?(abs, base),
          File.regular?(abs) do
        abs
      end

    case paths do
      [path | _] ->
        with {:ok, content} <- File.read(path),
             {:ok, %{size: size, mtime: mtime}} <- File.stat(path) do
          {:ok,
           %{
             "kind" => kind,
             "name" => name,
             "root_kind" => root["kind"],
             "root" => base,
             "path" => path,
             "sha256" => sha256(content),
             "mtime" => mtime_unix(mtime),
             "bytes" => size,
             "content" => content
           }}
        else
          _error -> :missing
        end

      [] ->
        :missing
    end
  end

  defp candidates(base, "skills", name) do
    dir = Path.join([base, "skills", name])

    [
      Path.join(dir, "SKILL.json"),
      Path.join(dir, "skill.json"),
      Path.join(dir, "SKILL.md"),
      Path.join([base, "skills", name <> ".json"]),
      Path.join([base, "skills", name <> ".md"]),
      Path.join([base, name])
    ]
  end

  defp candidates(base, kind, name) do
    for ext <- @extensions,
        do: Path.join([base, kind, name <> ext])
  end

  defp names_in_root(root, kind) do
    base = root["root"]
    dir = Path.join(base, kind)

    cond do
      kind == "skills" ->
        from_skill_dirs(dir, base)

      File.dir?(dir) ->
        from_files(dir, dir)

      true ->
        []
    end
  end

  defp from_skill_dirs(dir, base) do
    if File.dir?(dir) do
      Path.wildcard(Path.join(dir, "**/SKILL.json"))
      |> Enum.map(fn file ->
        file |> Path.relative_to(base) |> Path.dirname() |> strip_kind_dir()
      end)
    else
      []
    end
  end

  defp from_files(dir, _root) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- names,
            path = Path.join(dir, name),
            File.regular?(path),
            base = strip_extension(name),
            base != "" do
          base
        end

      {:error, _} ->
        []
    end
  end

  defp strip_kind_dir("skills"), do: ""
  defp strip_kind_dir("skills/" <> rest), do: rest
  defp strip_kind_dir(path), do: path

  defp strip_extension(name) do
    case Path.extname(name) do
      ext when ext in [".json", ".md", ".txt"] -> Path.rootname(name)
      _other -> name
    end
  end

  defp bundled_skill(name, _opts) do
    case safe_carried(name) do
      {:ok, entry, content} ->
        root = Skills.root()

        field =
          case entry do
            %{"sha256" => sha} when is_binary(sha) -> sha
            _other -> sha256(content)
          end

        path = Path.join(root, entry["path"] || name)

        mtime =
          case File.stat(path) do
            {:ok, %{mtime: mtime}} -> mtime_unix(mtime)
            _error -> nil
          end

        {:ok,
         %{
           "kind" => "skills",
           "name" => name,
           "root_kind" => "bundled",
           "root" => root,
           "path" => path,
           "sha256" => field,
           "mtime" => mtime,
           "bytes" => byte_size(content),
           "content" => content
         }}

      _error ->
        {:error, :not_found}
    end
  end

  defp safe_carried(name) do
    if Code.ensure_loaded?(Skills) and function_exported?(Skills, :carried, 1) do
      Skills.carried(name)
    else
      {:error, :not_found}
    end
  rescue
    _error -> {:error, :not_found}
  catch
    _, _ -> {:error, :not_found}
  end

  defp inside?(path, root) do
    path == root or String.starts_with?(path, root <> "/")
  end

  defp sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

  defp mtime_unix({{year, month, day}, {hour, minute, second}}) do
    :calendar.datetime_to_gregorian_seconds({{year, month, day}, {hour, minute, second}}) -
      :calendar.datetime_to_gregorian_seconds({{1970, 1, 1}, {0, 0, 0}})
  end

  defp mtime_unix({{year, month, day}, {hour, minute, second, _micro}}) do
    mtime_unix({{year, month, day}, {hour, minute, second}})
  end
end
