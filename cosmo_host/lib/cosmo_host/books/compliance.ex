defmodule CosmoHost.Books.Compliance do
  @moduledoc """
  The books compliance profile (DESIGN §6), enforced at composition
  time — before any publishing pack or listing draft is emitted:

    1. metadata scan against a blocklist of licensed and trend
       brand names — a hit refuses the pack;
    2. AI-disclosure answers derived from asset origins;
    3. reading-age metadata must match the story source's age band;
    4. duplicate-content guard for catalogue editions;
    5. personalisation-input scan: trademarked character names as
       the child's name are flagged for human review (the
       purchaser's input), dedication text carrying third-party IP
       is refused, profanity is refused.
  """

  # Licensed-character / brand properties and trend marks (DESIGN
  # §6.1). Lowercase substring matching over normalised text.
  @blocklist [
    "disney",
    "pokemon",
    "pokémon",
    "bluey",
    "sanrio",
    "hello kitty",
    "bobbie goods",
    "coco wyo",
    "marvel",
    "paw patrol",
    "peppa pig",
    "harry potter",
    "star wars",
    "minecraft",
    "roblox",
    "barbie",
    "lego",
    "transformers",
    "my little pony",
    "sesame street",
    "cocomelon"
  ]

  # A deliberately small profanity set for the personalisation-input
  # scan; the human-review flag is the primary control (§6.5).
  @profanity ["fuck", "shit", "bitch", "bastard", "whore", "slut", "nigger", "faggot"]

  def blocklist, do: @blocklist

  @doc "Scan arbitrary metadata text; returns the blocklist hits (possibly empty)."
  @spec scan_text(String.t()) :: [String.t()]
  def scan_text(text) when is_binary(text) do
    norm = normalise(text)

    # Word-boundary matching: a blocklisted term must appear as a
    # term, not as a substring of an innocent word ("marvellous"
    # is not "marvel").
    Enum.filter(@blocklist, fn term ->
      Regex.match?(
        Regex.compile!("(?<![a-z0-9])" <> Regex.escape(term) <> "(?![a-z0-9])"),
        norm
      )
    end)
  end

  def scan_text(_), do: []

  @doc """
  Scan a metadata map (title/subtitle/series/description/keywords).
  `{:ok, []}` when clean, `{:error, hits}` otherwise (§6.1).
  """
  @spec scan_metadata(map()) :: {:ok, []} | {:error, [String.t()]}
  def scan_metadata(metadata) when is_map(metadata) do
    hits =
      metadata
      |> leaf_binaries()
      |> Enum.flat_map(&scan_text/1)
      |> Enum.uniq()

    if hits == [], do: {:ok, []}, else: {:error, hits}
  end

  # Every binary leaf of a nested metadata term: maps and lists
  # recurse (a brand term hidden under a locale sub-map is still
  # scanned), numbers stringify, and any other shape is ignored
  # rather than raising.
  defp leaf_binaries(%{} = map), do: Enum.flat_map(map, fn {_k, v} -> leaf_binaries(v) end)
  defp leaf_binaries(list) when is_list(list), do: Enum.flat_map(list, &leaf_binaries/1)
  defp leaf_binaries(v) when is_binary(v), do: [v]
  defp leaf_binaries(v) when is_number(v), do: [to_string(v)]
  defp leaf_binaries(_), do: []

  @doc """
  Derive the KDP AI-disclosure answers for an edition from its
  assets' origins (§6.2): any `ai_generated` / `ai_assisted` asset
  flips the corresponding disclosure on.
  """
  @spec disclosure([map()]) :: map()
  def disclosure(assets) do
    origins = Enum.map(assets, & &1["origin"])

    %{
      "ai_generated_content" => "ai_generated" in origins,
      "ai_assisted_content" => "ai_assisted" in origins,
      "disclosure_required" => Enum.any?(origins, &(&1 in ["ai_generated", "ai_assisted"])),
      "origins" => Enum.uniq(origins)
    }
  end

  @doc """
  The full books compliance profile as one run (DESIGN §6; W5):
  the metadata blocklist scan, the AI-disclosure derivation, the
  reading-age match, and the duplicate-content guard state. Run
  as part of catalogue sync and publishing-pack emission (§1.6).
  A scan or age hit marks the run `refused` and names the hits;
  the duplicate guard itself is enforced at render time (§6.4)
  and reported here as the standing rule.
  """
  @spec profile_run(map(), [map()], map() | nil) :: map()
  def profile_run(title, assets, metadata \\ nil) do
    metadata = metadata || %{"title" => title["title_id"], "age_band" => title["age_band"]}

    scan =
      case scan_metadata(metadata) do
        {:ok, []} -> %{"status" => "pass", "hits" => []}
        {:error, hits} -> %{"status" => "refused", "hits" => hits}
      end

    metadata_band = metadata["age_band"] || title["age_band"]

    age =
      case check_age_band(title["age_band"], metadata_band) do
        :ok ->
          %{
            "status" => "pass",
            "source_band" => title["age_band"],
            "metadata_band" => metadata_band
          }

        {:error, reason} ->
          %{
            "status" => "refused",
            "reason" => reason,
            "source_band" => title["age_band"],
            "metadata_band" => metadata["age_band"]
          }
      end

    %{
      "profile" => "books",
      "status" =>
        if(scan["status"] == "pass" and age["status"] == "pass",
          do: "pass",
          else: "refused"
        ),
      "metadata_scan" => scan,
      "disclosure" => disclosure(assets),
      "reading_age" => age,
      "duplicate_guard" => %{
        "status" => "enforced_at_render",
        "rule" =>
          "a story source may not spawn two catalogue editions with identical interiors (§6.4); personalised editions are structurally barred from KDP packs (§2.3)"
      }
    }
  end

  @doc "Reading-age check (§6.3): declared metadata age band must equal the source's."
  @spec check_age_band(String.t(), String.t()) :: :ok | {:error, String.t()}
  def check_age_band(source_band, metadata_band) do
    if source_band == metadata_band do
      :ok
    else
      {:error,
       "reading-age metadata #{inspect(metadata_band)} does not match the story source age band #{inspect(source_band)}"}
    end
  end

  @doc """
  Personalisation-input scan (§6.5). Returns
  `%{"flags" => [...], "refusals" => [...]}`: a trademarked
  character name as the child's name is a human-review flag, never
  an auto-refusal; profanity in any field and third-party IP in the
  dedication are refusals.
  """
  @spec scan_personalisation(map()) :: map()
  def scan_personalisation(payload) when is_map(payload) do
    name = if is_binary(payload["child_name"]), do: payload["child_name"], else: ""
    dedication = if is_binary(payload["dedication"]), do: payload["dedication"], else: ""

    flags =
      case scan_text(name) do
        [] ->
          []

        hits ->
          [
            %{
              "field" => "child_name",
              "reason" => "trademark_match_needs_human_review",
              "hits" => hits
            }
          ]
      end

    refusals =
      []
      |> refuse_if(profane?(name), "child_name contains profanity")
      |> refuse_if(profane?(dedication), "dedication contains profanity")
      |> refuse_if(
        scan_text(dedication) != [],
        "dedication carries third-party IP: #{inspect(scan_text(dedication))}"
      )

    %{"flags" => flags, "refusals" => refusals}
  end

  defp refuse_if(list, true, reason), do: [reason | list]
  defp refuse_if(list, false, _reason), do: list

  defp profane?(text) do
    norm = normalise(text)
    Enum.any?(@profanity, &String.contains?(norm, &1))
  end

  defp normalise(text), do: text |> String.downcase() |> String.trim()
end
