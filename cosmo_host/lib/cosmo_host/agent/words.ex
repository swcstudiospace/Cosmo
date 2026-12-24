defmodule CosmoHost.Agent.Words do
  @moduledoc """
  Magic Words on the live path: the registered words of an operator input,
  rendered as `loaded_word` sections to append to it.

  It is an optional helper: when the registry cannot be read the input goes on
  without sections, and a note says why. `:agent_words_parser` (a module with
  `parse_prompt/1`, default `CosmoHost.Learning`) reads the registry.
  """

  alias CosmoHost.Skills

  @candidate ~r/#[A-Za-z]|(?<!\S)\/[a-z]/

  @doc "Whether the input holds anything that could be a word."
  @spec candidates?(String.t()) :: boolean()
  def candidates?(content) when is_binary(content), do: Regex.match?(@candidate, content)

  @doc """
  The sections for the words bound in `content` (empty when none), and notes
  on what was skipped.
  """
  @spec sections(String.t()) :: {binary(), [String.t()]}
  def sections(content) when is_binary(content) do
    if candidates?(content), do: load(content), else: {"", []}
  end

  defp load(content) do
    parser = Application.get_env(:cosmo_host, :agent_words_parser, CosmoHost.Learning)

    case parser.parse_prompt(content) do
      {:ok, %{"triggers" => []}} ->
        {"", []}

      {:ok, %{"triggers" => triggers}} ->
        skills = skills()
        {Enum.map_join(triggers, "\n\n", &section(&1, skills)), []}

      {:error, reason} ->
        skipped(inspect(reason, limit: 10, printable_limit: 300))
    end
  rescue
    error -> skipped(inspect(error.__struct__))
  catch
    kind, _ -> skipped(Atom.to_string(kind))
  end

  @doc "Text to splice into a section, unable to close it or to open another."
  @spec fence(String.t()) :: String.t()
  def fence(text),
    do: String.replace(text, ~r{<(?=\s*/?\s*(?:loaded_word|ultrathink_plan))}i, "&lt;")

  defp skipped(why), do: {"", ["magic words not loaded: " <> why]}

  defp section(trigger, skills) do
    capability = trigger["capability"] || %{}

    lines = [
      "capability: #{capability["kind"]} #{capability["ref"]}",
      "#{capability["description"]}",
      "clause: #{trigger["clause"]}"
    ]

    body = Enum.join(lines ++ skill_lines(capability, skills), "\n")

    "<loaded_word spelling=\"#{trigger["spelling"]}\">\n" <> fence(body) <> "\n</loaded_word>"
  end

  # A capability names a carried skill by its `skill` key, or in its ref by the
  # pack-scoped id or a hyphenated skill name.
  defp skill_lines(capability, skills) do
    named =
      ~r/[A-Za-z0-9_\/-]+/
      |> Regex.scan("#{capability["skill"]} #{capability["ref"]}")
      |> List.flatten()

    with %{} = skill <- Enum.find(skills, &named?(&1, named, capability["skill"])),
         description when is_binary(description) <- description(skill) do
      ["skill #{skill["id"]}: #{description}"]
    else
      _ -> []
    end
  end

  defp named?(%{"id" => id, "name" => name}, named, key),
    do: id in named or name == key or (String.contains?(name, "-") and name in named)

  defp skills do
    case Skills.list() do
      {:ok, entries} -> entries
      {:error, _} -> []
    end
  end

  # Read straight from the carried file: describing a skill is not invoking it.
  defp description(%{"path" => path}) do
    with {:ok, raw} <- File.read(Path.join(Skills.root(), path)),
         {:ok, %{"description" => description}} <- Jason.decode(raw) do
      description
    else
      _ -> nil
    end
  end
end
