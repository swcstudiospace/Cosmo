defmodule Mix.Tasks.Cosmo.OperatorToken do
  @shortdoc "Writes the operator surface token file"

  @moduledoc """
  Writes a random 32-byte, URL-safe operator token (mode 0600) to the
  configured `CosmoHost.OperatorSurface` `:token_path`.

      mix cosmo.operator_token [--force]

  An existing file is left alone unless `--force` is given. Only the
  path is printed, never the token.
  """

  use Mix.Task

  alias CosmoHostWeb.Plugs.OperatorAuth

  @impl Mix.Task
  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [force: :boolean])
    Mix.Task.run("app.config")

    path = OperatorAuth.token_path()
    File.mkdir_p!(Path.dirname(path))

    case write_token(path, Keyword.get(opts, :force, false)) do
      :ok ->
        Mix.shell().info(path)

      {:error, :eexist} ->
        Mix.raise("#{path} already exists; pass --force to overwrite it")

      {:error, reason} ->
        Mix.raise("cannot write #{path}: #{:file.format_error(reason)}")
    end
  end

  defp write_token(path, false), do: create_private(path)

  # Replace atomically: readers see the old token or the new one.
  defp write_token(path, true) do
    tmp = "#{path}.#{System.unique_integer([:positive])}.tmp"

    with :ok <- create_private(tmp),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      error ->
        _ = File.rm(tmp)
        error
    end
  end

  # Exclusive create, restricted before the secret is written into it.
  defp create_private(path) do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    with {:ok, result} <-
           File.open(path, [:write, :exclusive], fn file ->
             with :ok <- File.chmod(path, 0o600), do: IO.binwrite(file, token <> "\n")
           end) do
      result
    end
  end
end
