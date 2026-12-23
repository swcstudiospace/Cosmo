defmodule OmegaHost.Learning.Words do
  @moduledoc """
  The Magic Word registry (Magic Words addendum, owner ruling
  2026-12-23 21:18; built by Wave 6 of the Learning Continuum).

  A Magic Word is an inline trigger — `#GSDPoteto` — embedded in
  prose, governing the clause it sits in. The registry is the
  settled law of the addendum, in code:

    * **Registered vocabulary only** — an unregistered `#word`
      is inert text, never a trigger (`Parser` enforces this by
      resolving every candidate against this registry).
    * **One registry, two spellings** — `#GSDPoteto` and
      `/gsd-poteto` are two spellings of one word and resolve to
      the same capability. A word may carry only the spelling
      that exists for it in the estate (a `#`-only word is
      honest; inventing a slash twin would be inventing a
      command).
    * **Words are artefacts** — a word is born with an efficacy
      record in the W3 system (`artefact_kind: "word"`, uniform
      prior, provisional), can be suggested by the
      self-suggestion layer (§6: a missing tag a word already
      covers proposes *invoking the word*, not forging), and can
      in principle be forged — the forge's word class is future
      work, named in the Wave 6 record, not smuggled in here.

  Registration is gated by validation, not by a daemon: a word
  registers only with a well-formed id, at least one real
  spelling, a capability in the closed kind set whose ref names
  a surface that exists, and spellings no other word holds.
  Nothing here executes a word's capability — the registry is
  the *vocabulary*; execution belongs to the surface the word
  names (in Muse, Muse itself per the addendum; on this
  host, the parser + the capability's own surface).
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning.{Efficacy, Store}

  @capability_kinds ~w(core-dispatch tracking-materialise host-tool connector)
  @word_id ~r/^[a-z][a-z0-9-]{2,63}$/

  def capability_kinds, do: @capability_kinds

  # ------------------------------------------------------------------
  # Validation (pure)

  @doc """
  Validate a registration (pure). A word needs: a kebab-case id;
  a `spellings` map with at least one of `hash`/`slash`, each in
  its surface shape (`#Word` / `/word`); a `capability` map with
  a kind in the closed set, a non-empty ref naming the surface
  that executes it, and a real description; a description of the
  word itself; a semver version.
  """
  def validate(attrs) when is_map(attrs) do
    reasons =
      []
      |> check_id(attrs["word_id"])
      |> check_spellings(attrs["spellings"])
      |> check_capability(attrs["capability"])
      |> check_text("description", attrs["description"])
      |> check_tags(attrs["capability_tags"])
      |> check_version(attrs["version"])

    case reasons do
      [] -> {:ok, attrs}
      _ -> {:error, reasons}
    end
  end

  def validate(_other), do: {:error, ["word attrs must be a map"]}

  defp check_id(reasons, id) when is_binary(id) do
    if Regex.match?(@word_id, id),
      do: reasons,
      else: ["word_id must be kebab-case (the canonical id both spellings resolve to)" | reasons]
  end

  defp check_id(reasons, _id), do: ["word_id must be kebab-case" | reasons]

  defp check_spellings(reasons, spellings) when is_map(spellings) do
    hash = spellings["hash"]
    slash = spellings["slash"]

    cond do
      is_nil(hash) and is_nil(slash) ->
        ["a word needs at least one spelling (hash or slash)" | reasons]

      not is_nil(hash) and
          not (is_binary(hash) and Regex.match?(~r/^#[A-Za-z][A-Za-z0-9-]*$/, hash)) ->
        ["hash spelling must look like #Word" | reasons]

      not is_nil(slash) and
          not (is_binary(slash) and Regex.match?(~r/^\/[a-z][a-z0-9-]*$/, slash)) ->
        ["slash spelling must look like /word" | reasons]

      true ->
        reasons
    end
  end

  defp check_spellings(reasons, _spellings),
    do: ["spellings must be a map with hash and/or slash" | reasons]

  defp check_capability(reasons, cap) when is_map(cap) do
    []
    |> add_if(cap["kind"] not in @capability_kinds, "capability.kind must be one of #{inspect(@capability_kinds)}")
    |> add_if(
      not (is_binary(cap["ref"]) and String.trim(cap["ref"] || "") != ""),
      "capability.ref must name the surface that executes the word"
    )
    |> add_if(
      not (is_binary(cap["description"]) and String.length(String.trim(cap["description"] || "")) >= 24),
      "capability.description must state what the capability does (min 24 chars)"
    )
    |> Kernel.++(reasons)
  end

  defp check_capability(reasons, _cap), do: ["capability must be a map (kind/ref/description)" | reasons]

  defp check_text(reasons, field, value) do
    if is_binary(value) and String.length(String.trim(value)) >= 24,
      do: reasons,
      else: ["#{field} must state what the word is for (min 24 chars)" | reasons]
  end

  defp check_tags(reasons, tags) when is_list(tags) do
    if Enum.all?(tags, &(is_binary(&1) and &1 != "")),
      do: reasons,
      else: ["capability_tags must be non-empty strings" | reasons]
  end

  defp check_tags(reasons, _tags), do: ["capability_tags must be a list (possibly empty)" | reasons]

  defp check_version(reasons, nil), do: reasons

  defp check_version(reasons, version) do
    if is_binary(version) and Regex.match?(~r/^\d+\.\d+\.\d+$/, version),
      do: reasons,
      else: ["version must be semver (x.y.z)" | reasons]
  end

  defp add_if(list, true, reason), do: [reason | list]
  defp add_if(list, false, _reason), do: list

  # ------------------------------------------------------------------
  # Registration (live)

  @doc """
  Register one word: validate, refuse a spelling another word
  already holds (one registry — a spelling names exactly one
  capability), write the row, birth its efficacy record (uniform
  prior, provisional — §2's birth shape, as forge artefacts are
  born at register), and ledger the registration receipt.
  Idempotent per word_id: re-registering the same word with the
  same spellings is a no-op that returns the existing row.
  """
  def register(attrs) do
    if Ledger.enabled?() do
      with {:ok, valid} <- validate(attrs),
           {:ok, existing} <- Store.list_words(),
           :ok <- check_uniqueness(valid, existing) do
        case Enum.find(existing, &(&1["word_id"] == valid["word_id"])) do
          nil -> do_register(valid)
          prior -> reregister(valid, prior)
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp reregister(valid, prior) do
    if same_registration?(prior, valid) do
      {:ok, Map.put(prior, "already_registered", true)}
    else
      {:error,
       ["word #{valid["word_id"]} is already registered with different spellings, capability, or version"]}
    end
  end

  defp downcase_or_nil(nil), do: nil
  defp downcase_or_nil(s) when is_binary(s), do: String.downcase(s)
  defp downcase_or_nil(other), do: other

  defp same_registration?(prior, valid) do
    # Spellings resolve case-insensitively (see resolve/2 and
    # check_uniqueness/2), so idempotency compares them the same way:
    # re-registering with a case-variant spelling is a no-op.
    norm = fn s ->
      %{
        "hash" => downcase_or_nil((s || %{})["hash"]),
        "slash" => downcase_or_nil((s || %{})["slash"])
      }
    end

    norm.(prior["spellings"]) == norm.(valid["spellings"]) and
      prior["capability"] == valid["capability"] and
      (prior["version"] || "1.0.0") == (valid["version"] || "1.0.0")
  end

  defp check_uniqueness(valid, existing) do
    mine = Enum.map(spellings_of(valid), &String.downcase/1)

    clash =
      Enum.find_value(existing, fn word ->
        if word["word_id"] == valid["word_id"] do
          nil
        else
          theirs = Enum.map(spellings_of(word), &String.downcase/1)
          shared = MapSet.intersection(MapSet.new(mine), MapSet.new(theirs))
          if MapSet.size(shared) > 0, do: {word["word_id"], MapSet.to_list(shared)}
        end
      end)

    case clash do
      nil -> :ok
      {other, shared} -> {:error, ["spellings #{inspect(shared)} already held by word #{other}"]}
    end
  end

  @doc "Every spelling a word row carries, in its surface form (`#Word`, `/word`)."
  def spellings_of(word) do
    spellings = word["spellings"] || %{}
    Enum.reject([spellings["hash"], spellings["slash"]], &is_nil/1)
  end

  defp do_register(valid) do
    now = Continuum.iso_now()

    word = %{
      "word_id" => valid["word_id"],
      "spellings" => valid["spellings"],
      "capability" => valid["capability"],
      "capability_tags" => valid["capability_tags"] || [],
      "description" => valid["description"],
      "version" => valid["version"] || "1.0.0",
      "registered_by" => valid["registered_by"] || "omega-host-learning",
      "registered_at" => now,
      "state" => "registered"
    }

    with :ok <- Store.ensure_tables(),
         :ok <- Store.insert_word(word),
         :ok <- birth_efficacy(word),
         :ok <-
           Ledger.seed_receipt(
             "word-" <>
               Integer.to_string(:os.system_time(:millisecond)) <>
               "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower)),
             "learning.word.registered",
             "registered",
             Jason.encode!(%{
               "word_id" => word["word_id"],
               "spellings" => spellings_of(word),
               "capability" => word["capability"]["ref"]
             }),
             "word:" <> word["word_id"]
           ) do
      {:ok, word}
    end
  end

  defp birth_efficacy(word) do
    case Store.fetch_efficacy("word", word["word_id"], word["version"]) do
      {:ok, _existing} ->
        :ok

      _ ->
        record = Efficacy.new("word", word["word_id"], word["version"], Continuum.iso_now())
        Store.upsert_efficacy(record)
    end
  end

  # ------------------------------------------------------------------
  # Reads + resolution

  @doc "Every registered word (registration order is not significant; rows carry their timestamps)."
  def list, do: Store.list_words()

  @doc "One word by its canonical id."
  def fetch(word_id) do
    case Store.fetch_word(word_id) do
      {:ok, word} -> {:ok, word}
      :none -> {:error, :unknown_word}
      {:error, _} = error -> error
    end
  end

  @doc """
  Resolve one prose spelling to its word (pure over a word
  list): `#GSDPoteto` and `/gsd-poteto` both resolve to the
  `gsd-poteto` word — case-insensitively, because prose is not
  case-careful — while a spelling no word holds resolves to
  `:unknown`, which the parser treats as inert text. A `#`
  candidate only ever matches a hash spelling and a `/`
  candidate only a slash spelling: the surfaces are distinct
  even though the registry is one.
  """
  def resolve(words, spelling) when is_binary(spelling) do
    kind = if String.starts_with?(spelling, "#"), do: "hash", else: "slash"
    wanted = String.downcase(spelling)

    found =
      Enum.find(words, fn word ->
        case (word["spellings"] || %{})[kind] do
          nil -> false
          held -> String.downcase(held) == wanted
        end
      end)

    case found do
      nil -> :unknown
      word -> {:ok, word}
    end
  end

  def resolve(_words, _spelling), do: :unknown

  # ------------------------------------------------------------------
  # The seed vocabulary

  @doc """
  The seed vocabulary, from the addendum's settled examples —
  registered idempotently, so seeding is safe to re-run. Two
  words, both resolving to capabilities that exist today:

    * `gsd-poteto` — Ove's own first example: the code-quality /
      programme-execution clause, executed by Core through the
      estate's gsd-poteto surface. Both spellings exist in the
      estate (`/gsd-poteto` is the standing slash command), so
      the word carries both.
    * `trackplan` — the tracking clause of the same example (the
      clause becomes tracker issues + sub-issues, mirrored). The
      addendum leaves the second trigger's spelling unnamed; the
      word is seeded from the estate's own TrackPlan vocabulary
      (Ultrathink's TrackPlan materialisation, the
      trackplan-dispatch skill) — estate vocabulary, not an
      invention — and carries only the `#` spelling, because no
      `/trackplan` slash command exists to twin it.

  The 19 carried `/omega-*` command definitions are deliberately
  NOT seeded: their definitions route through `omega_command`,
  which the new host refuses by the owner's repoint ruling — a
  word seeded over them would resolve to a refusal, and the
  registry registers only what resolves to a real capability.
  """
  def seed do
    if Ledger.enabled?() do
      results = Enum.map(seed_words(), &register/1)

      case Enum.find(results, &match?({:error, _}, &1)) do
        nil -> {:ok, Enum.map(results, fn {:ok, word} -> word end)}
        {:error, _} = error -> error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  @doc "The seed word attrs (also the export's source of truth for provenance)."
  def seed_words do
    [
      %{
        "word_id" => "gsd-poteto",
        "spellings" => %{"hash" => "#GSDPoteto", "slash" => "/gsd-poteto"},
        "capability" => %{
          "kind" => "core-dispatch",
          "ref" => "custom.core dispatch — the gsd-poteto engine (Core runner on the estate server)",
          "description" =>
            "Run the governed clause through Core: the GSD phase loop (discuss, plan, execute, verify, ship) executed by the gsd-poteto engine under the programme's gates and merge bar."
        },
        "capability_tags" => ["gsd-poteto", "core.dispatch", "code.quality", "programme.execution"],
        "description" =>
          "Ove's own first Magic Word (addendum, 2026-12-23): the trigger for a clause of programme work — code quality and execution — run through the gsd-poteto engine.",
        "version" => "1.0.0",
        "registered_by" => "owner-ruling-2026-12-23"
      },
      %{
        "word_id" => "trackplan",
        "spellings" => %{"hash" => "#TrackPlan", "slash" => nil},
        "capability" => %{
          "kind" => "tracking-materialise",
          "ref" => "custom.tracking materialise — tracker issues with sub-issues, mirrored (Linear/Notion; Plane per the standing variation)",
          "description" =>
            "Materialise the governed clause's phases and milestones as tracker issues with sub-issues, mirrored in the estate's tracking shape, so the work is visible on the board."
        },
        "capability_tags" => ["trackplan", "tracking.materialise", "tracker.issues"],
        "description" =>
          "The tracking-clause trigger from Ove's Magic Words example: the clause it sits in becomes tracker issues and sub-issues. Seeded from the estate's TrackPlan vocabulary; the addendum leaves this trigger unnamed.",
        "version" => "1.0.0",
        "registered_by" => "owner-ruling-2026-12-23"
      }
    ]
  end

  @doc """
  The registry as a plain export map — the form the main seat
  mirrors for the Muse surface (the addendum's two
  surfaces: this host's parser is code over this registry; the
  chat surface is Muse honouring the same registry from this
  export). Includes the parser contract so the mirror is
  self-describing.
  """
  def export do
    case list() do
      {:ok, words} ->
        {:ok,
         %{
           "registry" => "omega-prime-magic-words",
           "version" => 1,
           "exported_from" => "OmegaHost.Learning.Words (Texas host ledger, continuum_words)",
           "parser_contract" => %{
             "scope" => "a trigger governs the clause from its position to the next bound trigger or the prompt's end",
             "vocabulary" => "registered words only — an unregistered #word is inert text, never a trigger, and never bounds a clause",
             "spellings" => "one registry, two spellings: a word's hash (#Word) and slash (/word) spellings resolve to the same capability; resolution is case-insensitive",
             "parse_receipt" => "a prompt carrying more than one bound trigger produces a parse receipt mapping trigger -> clause -> capability"
           },
           "words" => words
         }}

      {:error, _} = error ->
        error
    end
  end
end
