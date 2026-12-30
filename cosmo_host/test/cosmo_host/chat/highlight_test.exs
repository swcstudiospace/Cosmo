defmodule CosmoHost.Chat.HighlightTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Highlight

  defp html(text, language) do
    {:safe, data} = Highlight.code(text, language)
    IO.iodata_to_binary(data)
  end

  test "Elixir keywords, defs, atoms, strings, comments and numbers" do
    code = """
    defmodule Demo do
      # a note
      def greet(name), do: :ok
      x = "hi" <> Integer.to_string(42)
    end
    """

    out = html(code, "elixir")

    assert out =~ ~s(<span class="hl-type">Demo</span>)
    assert out =~ ~s(<span class="hl-com"># a note</span>)
    assert out =~ ~s(<span class="hl-kw">def</span>)
    assert out =~ ~s(<span class="hl-fn">greet</span>)
    assert out =~ ~s(<span class="hl-atom">:ok</span>)
    assert out =~ ~s(<span class="hl-str">&quot;hi&quot;</span>)
    assert out =~ ~s(<span class="hl-num">42</span>)
    assert out =~ ~s(<span class="hl-type">Integer</span>)
  end

  test "language aliases normalise case-insensitively" do
    for lang <- ["ex", "EXS", "Elixir", "heex"] do
      assert html("def x, do: 1", lang) =~ ~s(<span class="hl-kw">def</span>)
    end
  end

  test "JavaScript keywords, functions, strings, comments and numbers" do
    code = """
    // count
    function add(a, b) { return a + b; }
    const s = "x";
    let n = 123;
    """

    out = html(code, "js")

    assert out =~ ~s(<span class="hl-com">// count</span>)
    assert out =~ ~s(<span class="hl-kw">function</span>)
    assert out =~ ~s(<span class="hl-fn">add</span>)
    assert out =~ ~s(<span class="hl-kw">return</span>)
    assert out =~ ~s(<span class="hl-str">&quot;x&quot;</span>)
    assert out =~ ~s(<span class="hl-num">123</span>)
  end

  test "JSON strings, numbers and literals" do
    out = html(~s({"a": 1, "b": true}), "json")

    assert out =~ ~s(<span class="hl-str">&quot;a&quot;</span>)
    assert out =~ ~s(<span class="hl-num">1</span>)
    assert out =~ ~s(<span class="hl-kw">true</span>)
  end

  test "HTML tags, comments and attribute strings" do
    out = html(~s(<!-- hi --><div class="x">text</div>), "html")

    assert out =~ ~s(<span class="hl-com">&lt;!-- hi --&gt;</span>)
    assert out =~ ~s(<span class="hl-kw">&lt;div</span>)
    assert out =~ ~s(<span class="hl-str">&quot;x&quot;</span>)
    assert out =~ ~s(<span class="hl-kw">&lt;/div</span>)
  end

  test "Python, Rust, SQL and Bash tokens" do
    py = html("def f(x):\n    # note\n    return \"s\" + str(3)", "py")
    assert py =~ ~s(<span class="hl-kw">def</span>)
    assert py =~ ~s(<span class="hl-fn">f</span>)
    assert py =~ ~s(<span class="hl-com"># note</span>)
    assert py =~ ~s(<span class="hl-str">&quot;s&quot;</span>)
    assert py =~ ~s(<span class="hl-num">3</span>)

    rs = html("fn main<'a>() { let x = 10; /* c */ }", "rs")
    assert rs =~ ~s(<span class="hl-kw">fn</span>)
    assert rs =~ ~s(<span class="hl-fn">main</span>)
    assert rs =~ ~s(<span class="hl-num">10</span>)
    assert rs =~ ~s(<span class="hl-com">/* c */</span>)

    sql = html("SELECT count(*) FROM users -- all", "sql")
    assert sql =~ ~s(<span class="hl-kw">SELECT</span>)
    assert sql =~ ~s(<span class="hl-kw">FROM</span>)
    assert sql =~ ~s(<span class="hl-com">-- all</span>)

    sh = html("if true; then echo \"hi\"; fi # done", "sh")
    assert sh =~ ~s(<span class="hl-kw">if</span>)
    assert sh =~ ~s(<span class="hl-kw">then</span>)
    assert sh =~ ~s(<span class="hl-str">&quot;hi&quot;</span>)
    assert sh =~ ~s(<span class="hl-com"># done</span>)
  end

  test "YAML, CSS, Markdown and diff highlights" do
    yaml = html("key: true\n# c\nname: \"x\"", "yml")
    assert yaml =~ ~s(<span class="hl-kw">true</span>)
    assert yaml =~ ~s(<span class="hl-com"># c</span>)
    assert yaml =~ ~s(<span class="hl-str">&quot;x&quot;</span>)

    css = html("@media screen { /* c */ color: red; width: 10px; }", "css")
    assert css =~ ~s(<span class="hl-kw">@media</span>)
    assert css =~ ~s(<span class="hl-com">/* c */</span>)
    assert css =~ ~s(<span class="hl-kw">color</span>)
    assert css =~ ~s(<span class="hl-num">10</span>)

    md = html("# Title\nUse `code` here", "md")
    assert md =~ ~s(<span class="hl-kw"># Title</span>)
    assert md =~ ~s(<span class="hl-str">`code`</span>)

    diff = html("@@ -1 +1 @@\n-old\n+new", "patch")
    assert diff =~ ~s(<span class="hl-kw">@@ -1 +1 @@</span>)
    assert diff =~ ~s(<span class="hl-com">-old</span>)
    assert diff =~ ~s(<span class="hl-str">+new</span>)
  end

  test "code is escaped and never emits raw tags" do
    out = html("<script>alert(1)</script>", "elixir")

    refute out =~ "<script"
    assert out =~ "&lt;script&gt;"
    assert out =~ "&lt;/script&gt;"
    refute out =~ "<img"

    elixir = html(~s(x = "<script>" # <img onerror=1>), "elixir")
    refute elixir =~ "<script"
    refute elixir =~ "<img"
  end

  test "unknown and nil languages stay plain escaped text" do
    assert html("<b>x</b>", "brainfuck") == "&lt;b&gt;x&lt;/b&gt;"
    assert html("<b>x</b>", nil) == "&lt;b&gt;x&lt;/b&gt;"
    assert html("<b>x</b>", "not-a-language") == "&lt;b&gt;x&lt;/b&gt;"
  end

  test "invalid UTF-8 is replaced" do
    assert html(<<"a", 0xFF, "b">>, "json") == "a\uFFFDb"
    assert html(<<"a", 0xFF, "b">>, nil) == "a\uFFFDb"
  end

  test "input over 100 KiB is truncated and marked" do
    out = html(String.duplicate("a", 150_000), "json")
    assert String.ends_with?(out, "…")
    assert byte_size(out) <= 100_004

    split = String.duplicate("a", 99_999) <> "é" <> "tail"
    out = html(split, nil)
    assert String.valid?(out)
    assert String.ends_with?(out, "…")
  end

  test "unclosed strings and comments do not crash" do
    for {code, lang} <- [
          {"\"unterminated", "elixir"},
          {"/* open", "javascript"},
          {"<!-- open", "html"},
          {"```open", "markdown"},
          {"def f(\n  1", "python"},
          {"'a", "rust"}
        ] do
      assert is_binary(html(code, lang))
    end
  end

  test "language_for_path maps known extensions and ignores unknown" do
    assert Highlight.language_for_path("lib/app.ex") == "elixir"
    assert Highlight.language_for_path("lib/app.exs") == "elixir"
    assert Highlight.language_for_path("web/app.heex") == "elixir"
    assert Highlight.language_for_path("web/app.eex") == "elixir"
    assert Highlight.language_for_path("assets/app.js") == "javascript"
    assert Highlight.language_for_path("assets/app.jsx") == "javascript"
    assert Highlight.language_for_path("assets/app.ts") == "javascript"
    assert Highlight.language_for_path("assets/app.tsx") == "javascript"
    assert Highlight.language_for_path("assets/app.mjs") == "javascript"
    assert Highlight.language_for_path("assets/app.cjs") == "javascript"
    assert Highlight.language_for_path("config.json") == "json"
    assert Highlight.language_for_path("script.sh") == "bash"
    assert Highlight.language_for_path("script.bash") == "bash"
    assert Highlight.language_for_path("src/main.rs") == "rust"
    assert Highlight.language_for_path("index.html") == "html"
    assert Highlight.language_for_path("doc.xml") == "html"
    assert Highlight.language_for_path("icon.svg") == "html"
    assert Highlight.language_for_path("style.css") == "css"
    assert Highlight.language_for_path("style.scss") == "css"
    assert Highlight.language_for_path("changes.diff") == "diff"
    assert Highlight.language_for_path("changes.patch") == "diff"
    assert Highlight.language_for_path("ci.yml") == "yaml"
    assert Highlight.language_for_path("ci.yaml") == "yaml"
    assert Highlight.language_for_path("tool.py") == "python"
    assert Highlight.language_for_path("query.sql") == "sql"
    assert Highlight.language_for_path("README.md") == "markdown"
    assert Highlight.language_for_path("Makefile") == nil
    assert Highlight.language_for_path("archive.tar.gz") == nil
    assert Highlight.language_for_path(nil) == nil
  end
end
