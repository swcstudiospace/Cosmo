defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: the repository-root `SOUL.md`, compiled into the
  release.

  The file is read at compile time and declared as an external resource,
  so editing it recompiles this module. Nothing is read at runtime.
  """

  @path Path.expand("../../../SOUL.md", __DIR__)
  @external_resource @path

  @text File.read!(@path)
  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md`."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
