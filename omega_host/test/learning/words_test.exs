defmodule OmegaHost.Learning.WordsTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Learning.Words
  alias OmegaHost.Learning.Words.Parser

  defp word(overrides \\ %{}) do
    Map.merge(
      %{
        "word_id" => "gsd-poteto",
        "spellings" => %{"hash" => "#GSDPoteto", "slash" => "/gsd-poteto"},
        "capability" => %{
          "kind" => "core-dispatch",
          "ref" => "custom.core dispatch — the gsd-poteto engine",
          "description" =>
            "Run the governed clause through Core's GSD phase loop under the programme gates."
        },
        "capability_tags" => ["gsd-poteto", "core.dispatch"],
        "description" =>
          "The trigger for a clause of programme work run through the gsd-poteto engine.",
        "version" => "1.0.0",
        "registered_by" => "test"
      },
      overrides
    )
  end

  defp trackplan do
    word(%{
      "word_id" => "trackplan",
      "spellings" => %{"hash" => "#TrackPlan", "slash" => nil},
      "capability" => %{
        "kind" => "tracking-materialise",
        "ref" => "custom.tracking materialise — tracker issues with sub-issues",
        "description" =>
          "Materialise the governed clause as tracker issues with sub-issues, mirrored."
      },
      "capability_tags" => ["trackplan", "tracking.materialise"]
    })
  end

  defp registry, do: [word(), trackplan()]

  # ------------------------------------------------------------------
  # Validation

  test "validate accepts the seed-shaped words" do
    assert {:ok, _} = Words.validate(word())
    assert {:ok, _} = Words.validate(trackplan())
  end

  test "validate refuses a word with no spelling and a capability outside the closed kinds" do
    assert {:error, reasons} =
             Words.validate(word(%{"spellings" => %{"hash" => nil, "slash" => nil}}))

    assert Enum.any?(reasons, &String.contains?(&1, "spelling"))

    bad =
      word(%{
        "capability" => %{
          "kind" => "teleport",
          "ref" => "x",
          "description" => "a long enough description of a capability"
        }
      })

    assert {:error, reasons} = Words.validate(bad)
    assert Enum.any?(reasons, &String.contains?(&1, "capability.kind"))
  end

  test "the shipped seed vocabulary validates as written" do
    for seed_word <- Words.seed_words() do
      assert {:ok, _} = Words.validate(seed_word)
    end

    assert Enum.map(Words.seed_words(), & &1["word_id"]) == ["gsd-poteto", "trackplan"]
  end

  # ------------------------------------------------------------------
  # Resolution — one registry, two spellings

  test "resolve: hash and slash spellings resolve to the same word, case-insensitively" do
    assert {:ok, %{"word_id" => "gsd-poteto"}} = Words.resolve(registry(), "#GSDPoteto")
    assert {:ok, %{"word_id" => "gsd-poteto"}} = Words.resolve(registry(), "/gsd-poteto")
    assert {:ok, %{"word_id" => "gsd-poteto"}} = Words.resolve(registry(), "#gsdpoteto")
  end

  test "resolve: an unregistered spelling is unknown, and surfaces do not cross" do
    assert Words.resolve(registry(), "#MakeItSo") == :unknown
    # trackplan holds no slash spelling — /trackplan must not resolve through the hash side
    assert Words.resolve(registry(), "/trackplan") == :unknown
    assert {:ok, %{"word_id" => "trackplan"}} = Words.resolve(registry(), "#TrackPlan")
  end

  test "registration refuses cleanly when the ledger is disabled" do
    assert {:error, :ledger_disabled} = Words.register(word())
    assert {:error, :ledger_disabled} = Words.seed()
  end

  # ------------------------------------------------------------------
  # The parser — scoped triggers, inert words, the receipt rule

  test "parse: Ove's two-trigger example binds each clause to its own capability" do
    # Leading-tag style, per the settled scope rule (addendum
    # point 1): a trigger governs from its position to the next
    # trigger or the prompt's end.
    prompt =
      "Please do both of these. #GSDPoteto Program our codebases code quality and programming patterns " <>
        "State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. " <>
        "#TrackPlan Please program our Linear Issues and Sub Issues through Notion for the outstanding milestones."

    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 2
    assert result["receipt_required"] == true

    [first, second] = result["triggers"]
    assert first["word_id"] == "gsd-poteto"
    assert first["capability"]["kind"] == "core-dispatch"
    assert first["clause"] =~ "code quality"
    refute first["clause"] =~ "Linear Issues"

    assert second["word_id"] == "trackplan"
    assert second["clause"] =~ "Linear Issues and Sub Issues"
    assert result["preamble"] == "Please do both of these."
  end

  test "parse: an unregistered #word is inert — it neither triggers nor bounds a clause" do
    prompt = "Ship the quality work #GSDPoteto and also #MakeItSo happen today please"
    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 1
    assert [%{"text" => "#MakeItSo"}] = result["inert"]
    [only] = result["triggers"]
    # the inert word stays inside the one clause's text — it did not cut it
    assert only["clause"] =~ "#MakeItSo"
  end

  test "parse: a mistyped word gets a near-match suggestion (the discoverability leg)" do
    result = Parser.parse("Do the programme work #GSDPotato now", registry())
    assert result["trigger_count"] == 0
    assert [%{"text" => "#GSDPotato", "did_you_mean" => "#GSDPoteto"}] = result["inert"]
  end

  test "parse: slash spelling in prose resolves to the same capability as the hash" do
    result = Parser.parse("Run the whole thing /gsd-poteto style, end to end", registry())
    assert result["trigger_count"] == 1
    assert [%{"word_id" => "gsd-poteto"}] = result["triggers"]
    assert result["receipt_required"] == false
  end

  test "parse: slashes inside words and URLs are not candidates" do
    result = Parser.parse("Read https://example.com/docs and/or the manual first", registry())
    assert result["triggers"] == []
    assert result["inert"] == []
  end

  test "levenshtein is exact on small strings" do
    assert Parser.levenshtein("gsdpoteto", "gsdpoteto") == 0
    assert Parser.levenshtein("gsdpotato", "gsdpoteto") == 1
    assert Parser.levenshtein("abc", "xyz") == 3
  end

  # ------------------------------------------------------------------
  # Sentence-end binding (json-xml-continuum W3, tag-grammar.md)

  test "parse: a sentence-end tag binds its sentence retrospectively (canonical before-terminator form)" do
    prompt = "Lift the code quality of the Omega-Prime host to production grade #GSDPoteto."
    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 1
    assert result["receipt_required"] == false
    assert result["parse_receipt"] == nil

    assert [
             %{
               "word_id" => "gsd-poteto",
               "position" => "sentence-end",
               "sentence_index" => 0,
               "clause" => "Lift the code quality of the Omega-Prime host to production grade"
             }
           ] = result["triggers"]

    assert result["unbound_sentences"] == []
  end

  test "parse: the after-terminator surface form normalises to the same sentence-end binding" do
    prompt = "Lift the code quality of the Omega-Prime host to production grade. #GSDPoteto"
    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 1

    assert [
             %{
               "word_id" => "gsd-poteto",
               "position" => "sentence-end",
               "sentence_index" => 0,
               "clause" => "Lift the code quality of the Omega-Prime host to production grade"
             }
           ] = result["triggers"]
  end

  test "parse: the tag-grammar §3 two-tag worked example produces the documented parse receipt" do
    prompt =
      "Lift the code quality of the Omega-Prime host to production grade #GSDPoteto. " <>
        "Materialise the waves of this programme as tracker issues #TrackPlan."

    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 2
    assert result["receipt_required"] == true

    receipt = result["parse_receipt"]
    assert receipt["receipt"] == "parse-receipt"
    assert receipt["registry"] == "omega-prime-magic-words"
    assert receipt["registry_version"] == 1
    assert receipt["prompt_sha256"] == result["prompt_sha256"]

    assert receipt["prompt_sha256"] ==
             :crypto.hash(:sha256, prompt) |> Base.encode16(case: :lower)

    assert receipt["bindings"] == [
             %{
               "trigger" => "#GSDPoteto",
               "word_id" => "gsd-poteto",
               "capability_kind" => "core-dispatch",
               "position" => "sentence-end",
               "sentence_index" => 0,
               "clause" => "Lift the code quality of the Omega-Prime host to production grade"
             },
             %{
               "trigger" => "#TrackPlan",
               "word_id" => "trackplan",
               "capability_kind" => "tracking-materialise",
               "position" => "sentence-end",
               "sentence_index" => 1,
               "clause" => "Materialise the waves of this programme as tracker issues"
             }
           ]

    assert receipt["unbound_sentences"] == []
    assert receipt["inert_words"] == []
  end

  test "parse: sentence-end bindings across multiple sentences leave the unbound middle listed" do
    prompt =
      "Lift the code quality #GSDPoteto. This middle sentence has no tag. Materialise the waves #TrackPlan."

    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 2
    assert Enum.map(result["triggers"], & &1["position"]) == ["sentence-end", "sentence-end"]
    assert Enum.map(result["triggers"], & &1["sentence_index"]) == [0, 2]
    assert result["unbound_sentences"] == [1]
    assert result["parse_receipt"]["unbound_sentences"] == [1]
  end

  test "parse: a near-miss unregistered tag at sentence end gets a did-you-mean hint and never binds" do
    result = Parser.parse("Materialise the waves of this programme #TrackkPlan.", registry())

    assert result["trigger_count"] == 0
    assert result["parse_receipt"] == nil

    assert [%{"text" => "#TrackkPlan", "did_you_mean" => "#TrackPlan", "sentence_index" => 0}] =
             result["inert"]

    assert result["unbound_sentences"] == [0]
  end

  test "parse: an inert near-miss rides the receipt's inert_words with its word_id hint when other tags bind" do
    prompt =
      "Lift the code quality #GSDPoteto. Materialise the waves #TrackPlan. Fix the typo #TrackkPlan."

    result = Parser.parse(prompt, registry())
    receipt = result["parse_receipt"]

    assert result["trigger_count"] == 2

    assert receipt["inert_words"] == [
             %{"word" => "#TrackkPlan", "sentence_index" => 2, "did_you_mean" => "trackplan"}
           ]

    assert receipt["unbound_sentences"] == [2]
  end

  test "parse: an unregistered tag at sentence end is inert — the sentence stays unbound, no hint when nothing is close" do
    result = Parser.parse("Ship it today #MakeItSo.", registry())

    assert result["trigger_count"] == 0
    assert [%{"text" => "#MakeItSo", "did_you_mean" => nil}] = result["inert"]
    assert result["unbound_sentences"] == [0]
  end

  test "parse: forward and sentence-end triggers mix — each binds by the rule for its position" do
    prompt =
      "#GSDPoteto Program the codebases to production grade. Materialise the waves #TrackPlan."

    result = Parser.parse(prompt, registry())

    assert result["trigger_count"] == 2
    assert Enum.map(result["triggers"], & &1["position"]) == ["forward", "sentence-end"]

    assert result["parse_receipt"]["bindings"] |> Enum.map(& &1["position"]) == [
             "forward",
             "sentence-end"
           ]
  end

  test "parse: one binding per sentence — a second tag closing the same sentence falls back to forward" do
    result = Parser.parse("Do the work #GSDPoteto #TrackPlan.", registry())

    assert result["trigger_count"] == 2
    assert Enum.map(result["triggers"], & &1["position"]) == ["sentence-end", "forward"]
    assert hd(result["triggers"])["clause"] == "Do the work"
  end

  test "segment_sentences: terminators, tag tails and unterminated fragments" do
    sentences = Parser.segment_sentences("One. Two #TrackPlan. Three")
    assert Enum.map(sentences, & &1["text"]) == ["One.", "Two #TrackPlan.", "Three"]

    tailed = Parser.segment_sentences("One sentence. #TrackPlan")
    assert length(tailed) == 1
    assert hd(tailed)["text"] == "One sentence. #TrackPlan"
  end
end
