defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: `SOUL.md` compiled into the release.

  Resolution (first existing regular file wins, never `File.cwd!/0`):
  `$COSMO_SOUL_PATH` at compile time, then `../../../SOUL.md` relative
  to this file (repository-root layout), then `../../SOUL.md`
  (app-root layout, e.g. a release build copying the host without the
  repo-root sibling), then `../../priv/SOUL.md`. Every candidate is
  declared an external resource so creating/editing one recompiles.
  If none exists, compilation still succeeds with a minimal degraded
  prompt (and a compile-time warning) instead of failing the release.
  Nothing is read at runtime.
  """

  @candidates (
               [
                 System.get_env("COSMO_SOUL_PATH"),
                 Path.expand("../../../SOUL.md", __DIR__),
                 Path.expand("../../SOUL.md", __DIR__),
                 Path.expand("../../priv/SOUL.md", __DIR__)
               ]
               |> Enum.reject(&(&1 in [nil, ""]))
               |> Enum.map(&Path.expand/1)
             )

  for path <- @candidates, do: @external_resource path

  @path Enum.find(@candidates, fn candidate -> File.regular?(candidate) end)

  if @path do
    @text File.read!(@path)
  else
    IO.warn(
      "CosmoHost.Soul: SOUL.md not found in #{inspect(@candidates)}; compiling degraded fallback prompt"
    )

    @text "# Cosmo\n\nSystem prompt unavailable: SOUL.md was not bundled into this release.\n"
  end

  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md`."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
