defmodule CosmoHost.Chat.StructuredTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Structured

  describe "parse/1 with JSON" do
    test "parses a JSON object" do
      assert Structured.parse(~s(  {"a": 1, "b": [true, null]}  )) ==
               {:json, %{"a" => 1, "b" => [true, nil]}}
    end

    test "parses a JSON array" do
      assert Structured.parse(~s([1, "two", {"three": 3}])) ==
               {:json, [1, "two", %{"three" => 3}]}
    end

    test "keeps scalars and malformed JSON as text" do
      for text <- ["42", ~s("hello"), "true", "false", "null", "{not json", "[1, 2", "{]", ""] do
        assert Structured.parse(text) == :text, "unexpected parse for #{inspect(text)}"
      end
    end
  end

  describe "parse/1 with XML sections" do
    test "parses one section" do
      assert Structured.parse("<content>hello</content>") ==
               {:xml, [%{tag: "content", body: "hello"}]}
    end

    test "parses multiple sections with whitespace between them" do
      text = """
      <content>
      line one
      line two
      </content>

      <skill-body>short</skill-body>
      """

      assert Structured.parse(text) ==
               {:xml,
                [
                  %{tag: "content", body: "\nline one\nline two\n"},
                  %{tag: "skill-body", body: "short"}
                ]}
    end

    test "allows a leading HTML comment before the first section" do
      text = "<!-- generated skill -->\n<content>body text</content>"

      assert Structured.parse(text) ==
               {:xml, [%{tag: "content", body: "body text"}]}
    end

    test "allows attributes on the opening tag" do
      assert Structured.parse(~s(<content type="text" id='x'>hi</content>)) ==
               {:xml, [%{tag: "content", body: "hi"}]}
    end

    test "keeps nested tags and same-name tags inside the body" do
      assert Structured.parse("<content><inner>x</inner></content>") ==
               {:xml, [%{tag: "content", body: "<inner>x</inner>"}]}

      assert Structured.parse("<outer><outer>deep</outer></outer>") ==
               {:xml, [%{tag: "outer", body: "<outer>deep</outer>"}]}
    end

    test "rejects malformed sections and trailing text" do
      for text <- [
            "<content>unclosed",
            "<content>x</other>",
            "<content>x</content> trailing",
            "<123>bad</123>",
            "<content>x</content><unclosed>",
            "<!-- just a comment -->",
            "text before <content>x</content>"
          ] do
        assert Structured.parse(text) == :text, "unexpected parse for #{inspect(text)}"
      end
    end
  end

  describe "parse/1 with plain text" do
    test "returns :text for plain, empty and non-binary input" do
      assert Structured.parse("hello world") == :text
      assert Structured.parse("line one\nline two") == :text
      assert Structured.parse("   ") == :text
      assert Structured.parse(nil) == :text
      assert Structured.parse(123) == :text
    end
  end
end
