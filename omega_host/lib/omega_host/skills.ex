defmodule OmegaHost.Skills do
  @moduledoc """
  Skills carried as DATA (keep-list D1–D6, Wave 5).

  The kept skill and prompt files are carried **as files, not
  code**: the host loads them from `priv/skills/` and can serve/read
  them; nothing here reimplements a skill as a function. The
  manifest (`priv/skills/manifest.json`, generated when the files
  were carried in this wave) records every file's pack, path,
  sha256 and size — a read through this module is a read of the
  carried bytes, and its hash can be checked against the manifest.

  Packs: `core` (the 28 copied core skills + the router), `redteam`
  (the 47-skill pack, from the branch pack state — its gateway stays
  off by default, as it was), `prime-agent` (13, upstream
  PrimeIntellect-ai, carried as data only), `prompts` (seat prompt +
  core directives), `commands` (definitions backing the kept
  surface + help), `roster` (the historical roster YAML).
  """

  @doc "The skills root inside the host's priv."
  def root, do: Path.join(Application.app_dir(:omega_host, "priv"), "skills")

  @doc "The carry manifest: every carried file with pack, path, sha256, bytes."
  def manifest do
    path = Path.join(root(), "manifest.json")

    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> {:error, "manifest is not valid JSON"}
        end

      {:error, reason} ->
        {:error, "manifest unreadable: #{inspect(reason)}"}
    end
  end

  @doc "All carried entries (manifest order)."
  def list do
    case manifest() do
      {:ok, %{"entries" => entries}} -> {:ok, entries}
      {:error, _} = error -> error
    end
  end

  @doc "Entry counts per pack."
  def counts do
    case list() do
      {:ok, entries} ->
        {:ok, Enum.frequencies_by(entries, & &1["pack"])}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Load one carried file by name — the load proof. Returns the
  file's bytes plus its manifest entry, so the caller can verify
  the sha256 of what was served against the manifest.

  A successful load of a *skill* is an invocation, and is
  recorded as one (Learning Continuum W6, discharging the W3
  remainder): `Learning.record_skill_invocation/2` writes the
  `tele-` row under the caller's correlation, so skill efficacy
  (§2) has real load data instead of a function nobody called.
  The recording is telemetry — it never fails the load.
  """
  def read(name, correlation \\ "") do
    case list() do
      {:ok, entries} ->
        case find_entry(entries, name) do
          nil ->
            {:error, "no carried skill/prompt file named #{inspect(name)}"}

          entry ->
            path = Path.join(root(), entry["path"])

            if String.starts_with?(path, root()) and File.regular?(path) do
              case File.read(path) do
                {:ok, content} ->
                  note_invocation(entry, correlation)
                  {:ok, %{"entry" => entry, "content" => content}}

                {:error, reason} ->
                  {:error, "carried file unreadable: #{inspect(reason)}"}
              end
            else
              {:error, "carried path escapes the skills root"}
            end
        end

      {:error, _} = error ->
        error
    end
  end

  # Skill loads are invocations (census gap 6). The invocable
  # packs count — core, redteam, prime-agent skills and the
  # commands pack (a loaded command definition is an invoked
  # procedure; the W3 telemetry precedent recorded exactly
  # `skill:omega-verification-receipts`, a commands-pack entry).
  # Prompts and the roster are served data of other kinds —
  # loaded by the harness itself, not invoked per task — and
  # the episode join tallies `skill:<name>` rows.
  defp note_invocation(%{"pack" => pack} = entry, correlation)
       when pack in ["core", "redteam", "prime-agent", "commands"],
       do: record_skill(entry, correlation)

  defp note_invocation(_entry, _correlation), do: :ok

  defp record_skill(entry, correlation) do
    OmegaHost.Learning.record_skill_invocation(entry["name"], correlation)
    :ok
  rescue
    _ -> :ok
  end


  # Resolve by unique id ("core/omega-python") first; a bare name
  # resolves only when exactly one pack carries it (two names —
  # omega-commands, omega-prime — exist in two packs each, as they
  # did in the old estate).
  defp find_entry(entries, name) do
    case Enum.find(entries, &(&1["id"] == name)) do
      nil ->
        case Enum.filter(entries, &(&1["name"] == name)) do
          [entry] -> entry
          _ -> nil
        end

      entry ->
        entry
    end
  end

  @doc "sha256 hex of a binary — the manifest's hash form."
  def sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
