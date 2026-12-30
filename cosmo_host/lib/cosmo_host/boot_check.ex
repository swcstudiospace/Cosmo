defmodule CosmoHost.BootCheck do
  @moduledoc """
  Says at boot what a request would otherwise discover later: credential files
  that are missing or unreadable, and an agent workspace that is refused. It only
  warns; the host still starts.
  """

  alias CosmoHost.Agent.Workspace
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.SessionProvider

  require Logger

  @doc "Warn about each unreadable credential file; returns their names."
  @spec run([{String.t(), Path.t()}]) :: [String.t()]
  def run(files \\ files()) do
    if refusal = Workspace.refusal(), do: Logger.warning(refusal)

    for {what, path} <- files, not readable?(path) do
      Logger.warning("#{what} #{path} is missing or unreadable; requests that need it will fail")
      what
    end
  end

  defp files do
    ledger =
      if Ledger.enabled?(), do: [{"continuum ledger password", Ledger.password_path()}], else: []

    ledger ++ [{"session-provider bridge token", SessionProvider.token_path()}]
  end

  @doc "Whether the credential file holds something; readers trim, so blank is missing."
  @spec readable?(Path.t()) :: boolean()
  def readable?(path) do
    case File.read(path) do
      {:ok, content} -> String.trim(content) != ""
      {:error, _reason} -> false
    end
  end
end
