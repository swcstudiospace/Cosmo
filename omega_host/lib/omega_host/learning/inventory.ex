defmodule OmegaHost.Learning.Inventory do
  @moduledoc """
  The capability inventory (design §6.1): what the SI can
  actually reach for, assembled from the estate's own surfaces at
  their current admitted scopes — the host's kept tools, the
  forge's registered artefacts, the skills carried as data, and
  the Magic Word registry (Wave 6). The gap detector (§6) matches
  an episode's `capability_tags` against this snapshot; the
  snapshot's hash is the evidence anchor every suggestion cites,
  so a suggestion can be re-checked against exactly the inventory
  it was derived from.

  Matching is deliberately v1-small (§6.1's own instruction): a
  capability tag matches when it is *equal* to a tag an inventory
  entry declares. Entries declare their invocable names (a kept
  tool's name, a skill's bare name and pack id, a forged
  artefact's id) plus, for words, the word's registered
  `capability_tags`. No fuzzy matching, no inferred synonyms —
  a tag nobody declared is a gap, which is the detector's whole
  point.

  Every source is fail-soft: a source that cannot be read
  contributes no entries and names its error in the snapshot, so
  a partial inventory is visible as partial, never silently
  treated as complete.
  """

  alias OmegaHost.{Forge, KeptTools, Skills}
  alias OmegaHost.Learning.Store

  @doc """
  Build the snapshot: `%{"entries" => [...], "tags" => [...],
  "sources" => %{...}, "hash" => sha256}`. Each entry is
  `%{"ref", "kind", "id", "state", "tags"}`.
  """
  def snapshot do
    {tool_entries, tool_src} = kept_tools()
    {forge_entries, forge_src} = forged()
    {skill_entries, skill_src} = skills()
    {word_entries, word_src} = words()

    entries = tool_entries ++ forge_entries ++ skill_entries ++ word_entries

    tags =
      entries
      |> Enum.flat_map(& &1["tags"])
      |> Enum.uniq()
      |> Enum.sort()

    %{
      "entries" => entries,
      "tags" => tags,
      "sources" => %{
        "kept_tools" => tool_src,
        "forge_registry" => forge_src,
        "skills_manifest" => skill_src,
        "words" => word_src
      },
      "hash" => hash(entries, tags)
    }
  end

  @doc "The entry whose declared tags contain `tag`, or `:none` (pure over a snapshot). Archived entries are never a present capability."
  def match_tag(%{"entries" => entries}, tag) do
    case Enum.find(entries, &(tag in &1["tags"] and &1["state"] not in ["archived", "shadow"])) do
      nil -> :none
      entry -> {:ok, entry}
    end
  end

  def match_tag(_snapshot, _tag), do: :none

  @doc "The snapshot hash: sha256 over the canonical entry/tag listing."
  def hash(entries, tags) do
    canonical =
      Jason.encode!(%{
        "entries" =>
          Enum.map(entries, &Map.take(&1, ["ref", "kind", "id", "state", "tags"])),
        "tags" => tags
      })

    :crypto.hash(:sha256, canonical) |> Base.encode16(case: :lower)
  end

  # ------------------------------------------------------------------

  defp kept_tools do
    entries =
      Enum.map(KeptTools.tools(), fn name ->
        %{"ref" => "tool:" <> name, "kind" => "tool", "id" => name, "state" => "kept", "tags" => [name]}
      end)

    {entries, "ok (#{length(entries)})"}
  end

  defp forged do
    case Forge.Store.list_registry() do
      {:ok, rows} ->
        entries =
          rows
          # Shadow artefacts are not present capabilities (match_tag
          # excludes them); keep snapshot entries/tags/hash consistent
          # with that — a shadow tool never advertises its tag.
          |> Enum.reject(&(&1["state"] in ["archived", "shadow"]))
          |> Enum.map(fn row ->
            %{
              "ref" => row["artefact_kind"] <> ":" <> row["artefact_id"],
              "kind" => row["artefact_kind"],
              "id" => row["artefact_id"],
              "state" => row["state"],
              "tags" => [row["artefact_id"]]
            }
          end)

        {entries, "ok (#{length(entries)})"}

      {:error, reason} ->
        {[], "unreadable: #{inspect(reason)}"}
    end
  rescue
    _ -> {[], "unreadable: forge store raised"}
  end

  defp skills do
    case Skills.list() do
      {:ok, manifest_entries} ->
        entries =
          Enum.map(manifest_entries, fn entry ->
            %{
              "ref" => "skill:" <> entry["id"],
              "kind" => "skill",
              "id" => entry["name"],
              "state" => "carried",
              "tags" => Enum.uniq([entry["name"], entry["id"]])
            }
          end)

        {entries, "ok (#{length(entries)})"}

      {:error, reason} ->
        {[], "unreadable: #{reason}"}
    end
  end

  defp words do
    case Store.list_words() do
      {:ok, word_rows} ->
        entries =
          Enum.map(word_rows, fn word ->
            %{
              "ref" => "word:" <> word["word_id"],
              "kind" => "word",
              "id" => word["word_id"],
              "state" => word["state"] || "registered",
              "tags" => word["capability_tags"] || []
            }
          end)

        {entries, "ok (#{length(entries)})"}

      {:error, reason} ->
        {[], "unreadable: #{inspect(reason)}"}
    end
  end
end
