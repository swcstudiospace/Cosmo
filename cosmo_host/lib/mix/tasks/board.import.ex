defmodule Mix.Tasks.Board.Import do
  @shortdoc "Mirror an exportSpaceData payload into the board tables"

  @moduledoc """
  Import a console `exportSpaceData` payload file into the host board:

      mix board.import path/to/export.json

  Creates the board tables if needed. Malformed rows reject the whole
  file before anything is written. Re-running with the same file changes
  nothing. Rows absent from the file are removed from the mirror.
  Requires the ledger to be enabled; the application is not started.
  """

  use Mix.Task

  @impl Mix.Task
  def run([path]) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:crypto)
    {:ok, _} = Application.ensure_all_started(:jason)

    unless CosmoHost.Board.Ledger.enabled?() do
      Mix.raise("the ledger is disabled in this environment; an import would not persist")
    end

    with {:ok, json} <- File.read(path),
         {:ok, payload} <- Jason.decode(json),
         {:ok, summary} <- CosmoHost.Board.import_payload(payload) do
      for table <- [:tasks, :waves, :entries] do
        c = Map.fetch!(summary, table)

        Mix.shell().info(
          "#{table}: #{c.inserted} inserted, #{c.updated} updated, " <>
            "#{c.unchanged} unchanged, #{c.deleted} deleted"
        )
      end
    else
      {:error, {:invalid, messages}} ->
        Mix.raise("rejected #{path}, nothing written:\n  " <> Enum.join(messages, "\n  "))

      {:error, %Jason.DecodeError{} = error} ->
        Mix.raise("#{path} is not valid JSON: #{Exception.message(error)}")

      {:error, reason} ->
        Mix.raise("import of #{path} failed: #{inspect(reason)}")
    end
  end

  def run(_args), do: Mix.raise("usage: mix board.import PATH")
end
