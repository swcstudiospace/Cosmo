defmodule CosmoHost.Learning.WordsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Learning.Words
  alias CosmoHost.Learning.Words.Parser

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
end
