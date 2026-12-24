defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: the repository-root `SOUL.md`, compiled into the
  release.

  The file is read at compile time and declared as an external resource,
  so editing it recompiles this module. Nothing is read at runtime. If
  `SOUL.md` is not reachable from this source file (e.g. a release/archive
  build that packages `lib/` without the repo root), compilation falls
  back to a minimal embedded prompt instead of crashing; in a checkout
  the full `SOUL.md` is always the one compiled in.
  """

  @candidates [
    Path.expand("../../../SOUL.md", __DIR__),
    Path.expand("../../../../SOUL.md", __DIR__),
    Path.join(File.cwd!(), "SOUL.md"),
    Path.join(File.cwd!(), "../../SOUL.md") |> Path.expand()
  ]

  @path Enum.find(@candidates, &File.exists?/1)
  @external_resource @path || hd(@candidates)

  @fallback "# Cosmo\n\nYou are Cosmo, an engineering intelligence running on the Cosmo host.\n"

  @text if @path, do: File.read!(@path), else: @fallback
  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md` (or the minimal fallback when it is not packaged)."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
