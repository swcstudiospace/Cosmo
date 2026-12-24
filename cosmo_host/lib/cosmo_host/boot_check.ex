defmodule CosmoHost.BootCheck do
  @moduledoc """
  Says at boot what a request would otherwise discover later: credential files
  that are missing or unreadable. It only warns; the host still starts.
  """

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.SessionProvider

  require Logger

  @doc "Warn about each unreadable credential file; returns their names."
  @spec run([{String.t(), Path.t()}]) :: [String.t()]
  def run(files \\ files()) do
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

  defp readable?(path), do: match?({:ok, <<_, _::binary>>}, File.read(path))
end
