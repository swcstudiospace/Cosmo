defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: the repository-root `SOUL.md`, compiled into the
  release.

  The file is resolved only relative to this source file (never
  `File.cwd!/0`, so the compiled prompt cannot depend on the build
  directory or pick up an unrelated `SOUL.md`), is read at compile
  time and declared as an external resource, so editing it recompiles
  this module. Nothing is read at runtime. If `SOUL.md` is not
  reachable from this source file, compilation fails instead of
  silently serving a degraded fallback prompt.
  """

  @path Path.expand("../../../SOUL.md", __DIR__)
  @external_resource @path

  unless File.exists?(@path) do
    raise "CosmoHost.Soul: SOUL.md not found at #{@path}; refusing to compile a fallback system prompt"
  end

  @text File.read!(@path)
  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md`."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
