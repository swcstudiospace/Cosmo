defmodule CosmoHost.Lsp do
  @moduledoc """
  The tool surface of the LSP broker (Cosmo LSP B1): six reads —
  `lsp_diagnostics`, `lsp_definition`, `lsp_references`,
  `lsp_hover`, `lsp_symbols`, `lsp_status` — over
  `CosmoHost.Lsp.Broker`.

  A language server runs the project's own code, so a file and its
  workspace must both lie inside `:lsp_roots` (default: the agent
  workspace); with no root, the reads are refused.

  Every function takes the tool's args map and returns
  `{:ok, result_map}` or `{:error, reason}` in the kept-tool
  shape. Args: `"path"` (the file, required for the five document
  reads), `"workspace"` (optional root override; otherwise the
  nearest root-marker ancestor within the allowed root), `"line"` / `"character"`
  (0-based, for the position reads; default 0).

  LSP results are advisory only: they inform an agent's next
  step, they are never landing evidence and never substitute
  for the host's gates. `lsp_rename` is deliberately not served
  in B1 — when it lands it returns its WorkspaceEdit unapplied
  behind the approval gate. There is no `lsp_format` and no
  completion in v1.
  """

  alias CosmoHost.Agent.Workspace
  alias CosmoHost.Lsp.{Broker, Servers}

  @max_diagnostics 200

  @doc "Diagnostics for one file, at the version the server currently holds."
  def diagnostics(args) do
    with {:ok, workspace, server, path} <- locate(args) do
      case Broker.diagnostics(workspace, server, path) do
        {:ok, %{"diagnostics" => diagnostics} = result} ->
          total = length(diagnostics)

          result =
            result
            |> Map.put("diagnostics", Enum.take(diagnostics, @max_diagnostics))
            |> Map.put("diagnostics_total", total)
            |> Map.put("truncated", total > @max_diagnostics)

          {:ok, result}

        other ->
          other
      end
    end
  end

  @doc "Definition locations for the symbol at a position."
  def definition(args) do
    position_request(args, "textDocument/definition")
  end

  @doc "Reference locations for the symbol at a position (declaration included)."
  def references(args) do
    position_request(args, "textDocument/references", %{
      "context" => %{"includeDeclaration" => true}
    })
  end

  @doc "Hover contents for the symbol at a position."
  def hover(args) do
    position_request(args, "textDocument/hover")
  end

  @doc "Document symbols for one file."
  def symbols(args) do
    with {:ok, workspace, server, path} <- locate(args) do
      Broker.request(workspace, server, path, "textDocument/documentSymbol", %{
        "textDocument" => %{"uri" => uri(path)}
      })
    end
  end

  @doc "The registry and every live session — the broker's own state."
  def status(_args), do: {:ok, Broker.status()}

  # ---------------------------------------------------------------

  defp position_request(args, method, extra \\ %{}) do
    with {:ok, workspace, server, path} <- locate(args) do
      params =
        Map.merge(
          %{
            "textDocument" => %{"uri" => uri(path)},
            "position" => %{
              "line" => int_arg(args, "line", 0),
              "character" => int_arg(args, "character", 0)
            }
          },
          extra
        )

      Broker.request(workspace, server, path, method, params)
    end
  end

  defp locate(args) do
    path = args["path"]

    cond do
      not is_binary(path) or path == "" ->
        {:error, "lsp: a \"path\" argument naming the file is required"}

      not (is_nil(args["workspace"]) or is_binary(args["workspace"])) ->
        {:error, "lsp: \"workspace\" must be a string path when given"}

      not File.regular?(path) ->
        {:error, "lsp: #{path} is not a regular file"}

      true ->
        case Servers.for_path(path) do
          nil ->
            {:error,
             "lsp: no enabled language server in the registry serves #{Path.extname(path)} files"}

          server ->
            confine(path, args["workspace"], server)
        end
    end
  end

  # Everything is judged and handed on symlink-resolved, so a link inside a root
  # that points outside it does not smuggle a file across the boundary.
  defp confine(path, explicit, server) do
    with {:ok, path} <- resolved(path),
         {:ok, explicit} <- resolved(explicit),
         ceiling = root_for(path),
         {:ok, workspace} <- Broker.resolve_workspace(path, explicit, server, ceiling) do
      cond do
        not within?(path, workspace) ->
          {:error, "lsp: #{path} is not inside the workspace #{workspace}"}

        is_nil(root_for(workspace)) ->
          {:error, "lsp: #{workspace} is not inside an allowed root (:lsp_roots)"}

        true ->
          {:ok, workspace, server, path}
      end
    end
  end

  defp resolved(nil), do: {:ok, nil}

  defp resolved(path) do
    case canonical(path) do
      nil -> {:error, "lsp: #{path} goes through too many symbolic links"}
      real -> {:ok, real}
    end
  end

  @doc false
  # The `:lsp_roots` entry that is `path` or holds it, or nil.
  def root_for(path) do
    (Application.get_env(:cosmo_host, :lsp_roots) || [Workspace.root()])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&canonical/1)
    |> Enum.find(&(&1 != nil and (path == &1 or within?(path, &1))))
  end

  @doc false
  def within?(path, dir), do: String.starts_with?(path, String.trim_trailing(dir, "/") <> "/")

  @doc false
  # Path.expand plus symlink resolution, or nil when more links are left than
  # the hop budget follows: a half-resolved path must not be judged. The budget
  # counts symlink follows only — parent-directory ascents are bounded by the
  # path itself (each strictly shortens it), so a deep file under a symlinked
  # ancestor still resolves fully.
  def canonical(path, link_hops \\ 10) do
    expanded = Path.expand(path)

    case File.read_link(expanded) do
      {:ok, target} when link_hops > 0 ->
        target
        |> Path.expand(Path.dirname(expanded))
        |> canonical(link_hops - 1)

      {:ok, _target} ->
        nil

      _ ->
        parent = Path.dirname(expanded)

        cond do
          parent == expanded -> expanded
          real = canonical(parent, link_hops) -> Path.join(real, Path.basename(expanded))
          true -> nil
        end
    end
  end

  defp uri(path), do: CosmoHost.Lsp.Session.file_uri(Path.expand(path))

  defp int_arg(args, key, default) do
    case args[key] do
      value when is_integer(value) and value >= 0 -> value
      _ -> default
    end
  end
end
