defmodule CosmoHost.Soul do
  @moduledoc """
  Cosmo's system prompt: the repository-root `SOUL.md`, compiled into the
  release. It reaches the runtime prompt through
  `CosmoHost.Skills.assembled_prompt/0`, which prepends it to the
  prompts-pack core directives and bot-00-prime seat prompt.

  The file is read at compile time and declared as an external resource,
  so editing it recompiles this module. Nothing is read at runtime.

  Build-context guard: compilation requires the repository-root layout
  (`../../../SOUL.md` from this file). A build that copies only
  `cosmo_host/` — or finds a stray file at that relative path — fails
  here with an explicit error instead of silently compiling the wrong
  (or no) text; copy the whole repository, not just `cosmo_host/`.
  """

  @path Path.expand("../../../SOUL.md", __DIR__)
  @external_resource @path

  @text (case File.read(@path) do
           {:ok, text} ->
             markers = [
               "# Cosmo\n",
               "## The continuum, not loops",
               "## The 21 foundation modules",
               "`01-seeds-quantum-genesis`",
               "`21-applied-scientific-programming`",
               "## In one line"
             ]

             unless String.starts_with?(text, "# Cosmo\n") and
                      Enum.all?(markers, &String.contains?(text, &1)) do
               raise "CosmoHost.Soul: #{@path} does not look like the repo-root SOUL.md " <>
                       "(missing '# Cosmo' heading / continuum / foundation-modules markers); " <>
                       "refusing to compile a stray file — build from the full repository checkout"
             end

             text

           {:error, reason} ->
             raise "CosmoHost.Soul: cannot read repo-root SOUL.md at #{@path} " <>
                     "(#{:file.format_error(reason)}); compilation requires the full " <>
                     "repository checkout, not only cosmo_host/"
         end)

  @sha256 :sha256 |> :crypto.hash(@text) |> Base.encode16(case: :lower)

  @doc "The full text of `SOUL.md`."
  @spec text() :: String.t()
  def text, do: @text

  @doc "Lowercase hex SHA-256 of `text/0`."
  @spec sha256() :: String.t()
  def sha256, do: @sha256
end
