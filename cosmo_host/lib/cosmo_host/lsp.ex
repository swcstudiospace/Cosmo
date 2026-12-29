defmodule CosmoHost.Lsp do
  @moduledoc """
  The tool surface of the LSP broker (Cosmo LSP B1): six reads —
  `lsp_diagnostics`, `lsp_definition`, `lsp_references`,
  `lsp_hover`, `lsp_symbols`, `lsp_status` — over
  `CosmoHost.Lsp.Broker`.

  Every function takes the tool's args map and returns
  `{:ok, result_map}` or `{:error, reason}` in the kept-tool
  shape. Args: `"path"` (the file, required for the five document
  reads), `"workspace"` (optional root override; otherwise the
  nearest root-marker ancestor), `"line"` / `"character"`
  (0-based, for the position reads; default 0).

  LSP results are advisory only: they inform an agent's next
  step, they are never landing evidence and never substitute
  for the host's gates. `lsp_rename` is deliberately not served
  in B1 — when it lands it returns its WorkspaceEdit unapplied
  behind the approval gate. There is no `lsp_format` and no
  completion in v1.
  """

  alias CosmoHost.Lsp.{Broker, Servers}

  @max_diagnostics 200

  @doc "Diagnostics for one file, at the version the server currently holds."
  def diagnostics(args) do
    with {:ok, workspace, server, path} <- locate(args) do
      case Broker.diagnostics(workspace, server, path) do
        {:ok, %{"diagnostics" => diagnostics} = result} ->
          {:ok, %{result | "diagnostics" => Enum.take(diagnostics, @max_diagnostics)}}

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

      not File.regular?(path) ->
        {:error, "lsp: #{path} is not a regular file"}

      true ->
        case Servers.for_path(path) do
          nil ->
            {:error,
             "lsp: no enabled language server in the registry serves #{Path.extname(path)} files"}

          server ->
            workspace = Broker.resolve_workspace(path, args["workspace"], server)
            {:ok, workspace, server, Path.expand(path)}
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
