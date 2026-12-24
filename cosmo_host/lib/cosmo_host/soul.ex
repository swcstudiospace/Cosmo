defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: `SOUL.md` compiled into the release.

  Resolution (first existing regular file wins, never `File.cwd!/0`):
  `$COSMO_SOUL_PATH` at compile time, then `../../../SOUL.md` relative
  to this file (repository-root layout — the only SOUL.md this repo
  carries). Every candidate is declared an external resource so
  creating/editing one recompiles. If none exists, compilation
  fails: a host-only build copying the host without the repo-root
  sibling must set `COSMO_SOUL_PATH` to a bundled SOUL.md rather
  than silently serving a degraded prompt via
  `CosmoHost.Skills.assembled_prompt/0`. Nothing is read at runtime.
  """

  # A relative COSMO_SOUL_PATH expands against this file's directory
  # (__DIR__), never the compiler cwd, so a release built elsewhere
  # cannot silently resolve a different file.
  @env_path (
              case System.get_env("COSMO_SOUL_PATH") do
                value when is_binary(value) and value != "" -> Path.expand(value, __DIR__)
                _ -> nil
              end
            )

  @candidates (
               [@env_path, Path.expand("../../../SOUL.md", __DIR__)]
               |> Enum.reject(&is_nil/1)
             )

  # Only existing files are declared external: a missing candidate
  # raises below (compile fails, so it is retried rather than served
  # degraded) and declaring it would only cause Mix recompile-loop
  # warnings for a file that can never be served anyway.
  for path <- @candidates, File.regular?(path), do: @external_resource path

  # An explicitly set COSMO_SOUL_PATH that is missing is an operator
  # error, not a cue to fall back to the repo-root sibling.
  if @env_path && not File.regular?(@env_path) do
    raise """
    CosmoHost.Soul: COSMO_SOUL_PATH #{inspect(@env_path)} is not an existing regular file; \
    refusing to fall back to another SOUL.md. Point COSMO_SOUL_PATH at the intended file.
    """
  end

  @path Enum.find(@candidates, fn candidate -> File.regular?(candidate) end)

  # Size bound: a mistaken COSMO_SOUL_PATH must not embed an arbitrary
  # large file in the BEAM as the system prompt.
  @max_soul_bytes 1_000_000

  if @path && File.stat!(@path).size > @max_soul_bytes do
    raise """
    CosmoHost.Soul: SOUL.md at #{inspect(@path)} exceeds #{@max_soul_bytes} bytes; \
    refusing to embed it. Point COSMO_SOUL_PATH at the intended SOUL.md.
    """
  end

  if @path do
    @text File.read!(@path)
  else
    raise """
    CosmoHost.Soul: SOUL.md not found in #{inspect(@candidates)}; \
    refusing to compile a degraded fallback prompt. Set COSMO_SOUL_PATH \
    to a bundled SOUL.md (e.g. a host-only build without the repo-root sibling).
    """
  end

  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md`."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
