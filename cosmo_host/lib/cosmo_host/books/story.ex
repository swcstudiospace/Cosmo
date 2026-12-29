defmodule CosmoHost.Books.Story do
  @moduledoc """
  The story engine (DESIGN §1.1, §2): versioned story sources with
  slot schemas, and the structural-personalisation resolver.

  The anti-duplication rule (§2.2) is mechanical here: for
  `letter_quest` / `search_and_find`, the child's name *drives
  content selection* — one quest scene per letter, drawn from a
  per-letter pool of ≥3 variants — so different names produce
  materially different interiors. For `bedtime` / `birthday`,
  setting and companion axes are selected by a hash of the
  personalisation payload. Every resolution carries a token sequence
  (scene selections + avatar/dedication tokens); the variation
  distance between the personalised and catalogue resolutions is
  computed by the `books_compose` crate, and a render below the
  source's declared threshold is refused — personalisation that is
  only a string swap cannot be produced by this toolset.
  """

  alias CosmoHost.Books.{Compliance, Native}

  @format_classes ~w(letter_quest bedtime birthday sibling search_and_find occasion abc fixed_story)
  @age_budgets %{"0-3" => {8, 24}, "4-6" => {24, 32}, "7-9" => {24, 48}}
  @slot_kinds ~w(child_name pronoun_set age dedication avatar_variant family_names)

  def format_classes, do: @format_classes
  def age_budgets, do: @age_budgets

  # ------------------------------------------------------------------
  # Registration-time validation (§2.1)

  @doc """
  Validate a story source. `{:ok, source}` with defaults filled, or
  `{:error, reasons}` listing every violation found.
  """
  @spec validate_source(map()) :: {:ok, map()} | {:error, [String.t()]}
  def validate_source(source) when is_map(source) do
    errors =
      []
      |> check(
        source["format_class"] in @format_classes,
        "format_class must be one of #{inspect(@format_classes)}"
      )
      |> check(
        source["age_band"] in Map.keys(@age_budgets),
        "age_band must be one of #{inspect(Map.keys(@age_budgets))}"
      )
      |> check(
        is_list(source["pages"]) and source["pages"] != [],
        "pages must be a non-empty list"
      )
      |> check(
        not is_list(source["pages"]) or Enum.all?(source["pages"], &is_map/1),
        "every page must be a map"
      )
      |> check(
        not is_map(source["letter_scenes"]) or
          Enum.all?(source["letter_scenes"], fn {_letter, variants} ->
            is_list(variants) and Enum.all?(variants, &is_binary/1)
          end),
        "letter_scenes must map each letter to a list of scene id strings"
      )
      |> check(
        Enum.all?(["setting_pool", "companion_pool", "journey_scenes"], fn key ->
          not is_list(source[key]) or Enum.all?(source[key], &is_binary/1)
        end),
        "scene pools must be lists of scene id strings"
      )
      |> check(
        not is_list(source["pages"]) or
          Enum.all?(source["pages"], fn p ->
            is_map(p) and (is_nil(p["scene"]) or is_binary(p["scene"])) and
              (is_nil(p["text"]) or is_binary(p["text"]))
          end),
        "every page scene and text must be strings"
      )
      |> check(
        (is_nil(source["catalogue_hero"]) or is_binary(source["catalogue_hero"])) and
          (is_nil(source["catalogue_avatar"]) or is_binary(source["catalogue_avatar"])),
        "catalogue_hero and catalogue_avatar must be strings"
      )
      |> check(
        is_nil(source["variation_threshold"]) or
          (is_number(source["variation_threshold"]) and source["variation_threshold"] > 0 and
             source["variation_threshold"] <= 1),
        "variation_threshold must be a number in (0, 1]"
      )
      |> check(
        not is_list(source["pages"]) or
          Enum.all?(source["pages"], fn p ->
            not is_map(p) or not is_binary(p["text"]) or String.length(p["text"]) <= 2000
          end),
        "page texts are capped at 2000 chars"
      )
      |> check(
        Enum.all?(["setting_pool", "companion_pool", "journey_scenes"], fn key ->
          not is_list(source[key]) or length(source[key]) <= 64
        end) and
          (not is_map(source["letter_scenes"]) or
             Enum.all?(source["letter_scenes"], fn {_k, v} ->
               not is_list(v) or length(v) <= 64
             end)),
        "scene pools are capped at 64 entries"
      )
      |> check_budget(source)
      |> check_page_count(source)
      |> check_slots(source)
      |> check_class(source)

    if errors == [] do
      {:ok,
       source
       |> Map.put_new("variation_threshold", 0.3)
       |> Map.put_new("catalogue_hero", "Milo")
       |> Map.put_new("catalogue_avatar", "catalogue-default")}
    else
      {:error, Enum.reverse(errors)}
    end
  end

  def validate_source(_), do: {:error, ["story source must be a map"]}

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: [msg | errors]

  defp check_budget(errors, source) do
    case {Map.get(@age_budgets, source["age_band"]), source["page_target"]} do
      {{min, max}, target} when is_integer(target) ->
        check(
          errors,
          target >= min and target <= max,
          "page_target #{target} outside the #{source["age_band"]} budget #{min}–#{max} pages"
        )

      _ ->
        check(errors, false, "page_target (integer) is required")
    end
  end

  # The declared page_target is not the only bound: an authored
  # book's actual page count must fit its age band too (letter
  # books generate their interiors, so they are exempt — their
  # count is the target by construction).
  defp check_page_count(errors, source) do
    budget = Map.get(@age_budgets, source["age_band"])
    pages = source["pages"]

    cond do
      source["format_class"] in ["letter_quest", "search_and_find"] ->
        errors

      budget == nil or not is_list(pages) ->
        errors

      true ->
        {_min, max} = budget

        check(
          errors,
          length(pages) <= max,
          "authored pages (#{length(pages)}) exceed the #{source["age_band"]} band maximum of #{max} pages"
        )
    end
  end

  defp check_slots(errors, source) do
    case source["slot_schema"] do
      nil ->
        errors

      kinds when is_list(kinds) ->
        bad = Enum.reject(kinds, &(&1 in @slot_kinds))
        check(errors, bad == [], "unknown slot kinds: #{inspect(bad)}")

      _ ->
        ["slot_schema must be a list" | errors]
    end
  end

  defp check_class(errors, %{"format_class" => fc} = source)
       when fc in ["letter_quest", "search_and_find"] do
    pools = source_letter_pools(source)

    errors
    |> check(
      is_map(source["letter_scenes"]) and source["letter_scenes"] != %{},
      "letter_scenes (per-letter scene pools) are required for #{fc}"
    )
    |> check(
      pools != [] and Enum.all?(pools, &(length(&1) >= 3)),
      "every letter scene pool needs ≥3 variants (§2.2)"
    )
    |> check(
      is_list(source["journey_scenes"]) and source["journey_scenes"] != [],
      "journey_scenes are required for #{fc}"
    )
  end

  defp check_class(errors, %{"format_class" => fc} = source) when fc in ["bedtime", "birthday"] do
    errors
    |> check(
      is_list(source["setting_pool"]) and source["setting_pool"] != [],
      "setting_pool is required for #{fc}"
    )
    |> check(
      is_list(source["companion_pool"]) and source["companion_pool"] != [],
      "companion_pool is required for #{fc}"
    )
  end

  defp check_class(errors, _source), do: errors

  defp source_letter_pools(source) do
    case source["letter_scenes"] do
      %{} = pools -> pools |> Map.values() |> Enum.filter(&is_list/1)
      _ -> []
    end
  end

  # ------------------------------------------------------------------
  # Personalisation payload validation (§2.2, §6.5)

  @doc """
  Validate a personalisation payload. Returns `{:ok, scan}` where
  scan carries human-review flags, or `{:error, reasons}`.
  """
  @spec validate_payload(map()) :: {:ok, map()} | {:error, [String.t()]}
  def validate_payload(payload) when is_map(payload) do
    name = payload["child_name"]

    errors =
      []
      |> check(
        is_binary(name) and String.length(name) >= 1 and String.length(name) <= 24,
        "child_name is required (1–24 chars)"
      )
      |> check(
        not is_binary(name) or String.match?(name, ~r/^[\p{L} \-']+$/u),
        "child_name may contain letters, spaces, hyphens and apostrophes only"
      )
      |> check(
        not is_binary(payload["dedication"]) or String.length(payload["dedication"]) <= 200,
        "dedication is capped at 200 chars"
      )
      |> check(
        is_nil(payload["dedication"]) or is_binary(payload["dedication"]),
        "dedication must be a string"
      )
      |> check(
        is_nil(payload["avatar_variant"]) or is_binary(payload["avatar_variant"]),
        "avatar_variant must be a string"
      )
      |> check(
        is_nil(payload["age"]) or is_integer(payload["age"]),
        "age must be an integer"
      )

    scan =
      if errors == [],
        do: Compliance.scan_personalisation(payload),
        else: %{"flags" => [], "refusals" => []}

    cond do
      errors != [] -> {:error, Enum.reverse(errors)}
      scan["refusals"] != [] -> {:error, scan["refusals"]}
      true -> {:ok, scan}
    end
  end

  def validate_payload(_), do: {:error, ["personalisation payload must be a map"]}

  # ------------------------------------------------------------------
  # Resolution (§2.2)

  @doc """
  Resolve both editions of a source for one personalisation payload
  and enforce the variation threshold. Returns
  `{:ok, %{personalised: res, catalogue: res, distance: d}}` or an
  error — including `{:error, {:variation_too_shallow, d, threshold}}`
  when the personalised interior is too close to the catalogue one.
  """
  @spec resolve_editions(map(), map()) :: {:ok, map()} | {:error, term()}
  def resolve_editions(source, payload) do
    with :ok <- check_letter_coverage(source, payload) do
      resolve_editions_checked(source, payload)
    end
  end

  # A letter book personalises a name letter by letter: every
  # letter of the child's name needs its own scene pool — the
  # journey fallback is for filler pages, never for a name letter
  # (§2.2).
  defp check_letter_coverage(source, payload) do
    if source["format_class"] in ["letter_quest", "search_and_find"] and
         is_binary(payload["child_name"]) do
      pools = source["letter_scenes"] || %{}

      missing =
        payload["child_name"]
        |> String.graphemes()
        |> Enum.map(&String.upcase/1)
        |> Enum.uniq()
        |> Enum.filter(fn g ->
          String.match?(g, ~r/^\p{L}$/u) and not Map.has_key?(pools, g)
        end)

      if missing == [] do
        :ok
      else
        {:error,
         "no letter pool for #{Enum.join(missing, ", ")} — this title cannot personalise that name (§2.2)"}
      end
    else
      :ok
    end
  end

  defp resolve_editions_checked(source, payload) do
    personalised = resolve(source, payload, "personalised")

    catalogue_payload = %{
      "child_name" => source["catalogue_hero"],
      "avatar_variant" => source["catalogue_avatar"],
      "dedication" => ""
    }

    catalogue = resolve(source, catalogue_payload, "catalogue")

    distance =
      Native.variation_distance(
        Jason.encode!(personalised.tokens),
        Jason.encode!(catalogue.tokens)
      )

    threshold = source["variation_threshold"] || 0.3

    if distance < threshold do
      {:error, {:variation_too_shallow, distance, threshold}}
    else
      {:ok, %{personalised: personalised, catalogue: catalogue, distance: distance}}
    end
  end

  @doc "Resolve one edition: the fully resolved page sequence + tokens + fingerprint."
  @spec resolve(map(), map(), String.t()) :: map()
  def resolve(source, payload, edition_class) do
    pages =
      case source["format_class"] do
        fc when fc in ["letter_quest", "search_and_find"] -> letter_pages(source, payload)
        _ -> authored_pages(source, payload)
      end

    tokens = Enum.map(pages, & &1.token)

    %{
      edition_class: edition_class,
      pages: pages,
      tokens: tokens,
      fingerprint: CosmoHost.Books.Store.content_ref(Enum.join(tokens, "\n"))
    }
  end

  # Authored pages with slot substitution; bedtime/birthday pages may
  # declare an axis whose scene is pool-selected by payload hash.
  defp authored_pages(source, payload) do
    seed = seed_for(payload)

    Enum.map(source["pages"], fn page ->
      scene =
        case page["axis"] do
          "setting" -> pick(source["setting_pool"], seed <> ":setting:" <> page["scene"])
          "companion" -> pick(source["companion_pool"], seed <> ":companion:" <> page["scene"])
          _ -> page["scene"]
        end

      text = substitute(page["text"] || "", payload)

      %{
        scene: scene || "scene",
        texts: wrap(text),
        token: page_token(scene, payload)
      }
    end)
  end

  # §2.2 measures STRUCTURAL variation: a page token names its
  # scene pick. The avatar is part of the cover page only, and the
  # dedication of the dedication page only — payload identity must
  # not leak into every token, or two interiors that differ only by
  # a name string would measure as fully disjoint.
  defp page_token(scene, payload) do
    base = "page:#{scene}"

    base =
      if scene == "cover",
        do: base <> ":#{payload["avatar_variant"] || "none"}",
        else: base

    if scene == "dedication",
      do: base <> ":#{short_hash(payload["dedication"] || "")}",
      else: base
  end

  defp letter_pages(source, payload) do
    name = payload["child_name"] || ""
    seed = seed_for(payload)
    opening = authored_pages(%{"pages" => opening_pages(source)}, payload)

    letters =
      name
      |> String.upcase()
      |> String.graphemes()
      |> Enum.filter(&String.match?(&1, ~r/^[A-Z]$/))
      |> Enum.with_index()

    letter_pages =
      Enum.map(letters, fn {letter, i} ->
        pool = source["letter_scenes"][letter] || source["journey_scenes"]
        scene = pick(pool, "#{seed}:letter:#{letter}:#{i}")

        text =
          "#{letter} is for #{humanise(scene)} — #{payload["child_name"]} finds it on the quest!"

        %{scene: scene, texts: wrap(text), token: "letter:#{letter}:#{scene}"}
      end)

    closing = %{
      scene: "closing",
      texts: wrap("The end! #{name} found every letter of their name."),
      token: "closing:#{payload["avatar_variant"] || "none"}"
    }

    pages = opening ++ letter_pages
    target = source["page_target"] || length(pages) + 1

    fillers =
      journey_fillers(source, seed, max(target - length(pages) - 1, 0))

    pages ++ fillers ++ [closing]
  end

  defp opening_pages(source), do: Enum.filter(source["pages"], &(&1["kind"] == "opening"))

  defp journey_fillers(_source, _seed, 0), do: []

  defp journey_fillers(source, seed, n) do
    Enum.map(0..(n - 1), fn i ->
      scene = pick(source["journey_scenes"], "#{seed}:journey:#{i}")

      %{
        scene: scene,
        texts: wrap("Onward through the #{humanise(scene)}…"),
        token: "journey:#{scene}:#{i}"
      }
    end)
  end

  # ------------------------------------------------------------------
  # Helpers

  defp seed_for(payload) do
    [payload["child_name"] || "", payload["avatar_variant"] || "", payload["dedication"] || ""]
    |> Enum.join("|")
  end

  defp pick(pool, key) when is_list(pool) and pool != [] do
    idx = :erlang.phash2(key, length(pool))
    Enum.at(pool, idx)
  end

  defp pick(_, _), do: "scene"

  defp substitute(text, payload) do
    text
    |> String.replace("{child_name}", payload["child_name"] || "")
    |> String.replace("{dedication}", payload["dedication"] || "")
    |> String.replace("{avatar}", payload["avatar_variant"] || "")
    |> String.replace("{age}", to_string(payload["age"] || ""))
  end

  defp humanise(scene_id), do: scene_id |> String.replace(["-", "_"], " ")

  defp short_hash(text), do: text |> :erlang.phash2() |> Integer.to_string()

  @doc "Wrap a text block into ≤38-char lines for the composer."
  @spec wrap(String.t()) :: [String.t()]
  def wrap(text) do
    text
    |> String.split(~r/\s+/, trim: true)
    |> Enum.reduce([], fn word, lines ->
      case lines do
        [] ->
          [word]

        [current | rest] ->
          if String.length(current) + 1 + String.length(word) <= 38 do
            [current <> " " <> word | rest]
          else
            [word, current | rest]
          end
      end
    end)
    |> Enum.reverse()
  end
end
