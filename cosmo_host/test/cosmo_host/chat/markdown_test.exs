defmodule CosmoHost.Chat.MarkdownTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Markdown

  @tags ~w(p br h3 h4 h5 h6 strong em del code pre div span button a ul ol li blockquote hr
           table thead tbody tr th td)

  defp html(text), do: text |> Markdown.to_html() |> Phoenix.HTML.safe_to_string()

  # Every tag in the output is one the renderer writes, with only its own attributes.
  defp assert_safe(text) do
    out = html(text)

    for [tag] <- Regex.scan(~r/<[^>]*>?/, out) do
      assert [_, name, attrs] = Regex.run(~r/\A<\/?([a-z0-9]+)(.*)>\z/s, tag), tag
      assert name in @tags, tag

      assert attrs =~
               ~r/\A(?: (?:class|type|target|rel|start)="[a-z0-9 _\-]*"| data-cc-copy| href="(?i:https?:\/\/|mailto:)[^"]*")*\z/,
             tag
    end

    out
  end

  test "nil and empty text render nothing" do
    assert html(nil) == ""
    assert html("") == ""
    assert html("\n\n") == ""
  end

  test "raw HTML is shown as text" do
    out = assert_safe("<script>alert(1)</script>\n\n<img src=x onerror=alert(1)>")

    assert out =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    assert out =~ "&lt;img src=x onerror=alert(1)&gt;"
  end

  test "raw HTML stays text in every construct" do
    for text <- [
          "# <script>x</script>",
          "- <script>x</script>",
          "> <script>x</script>",
          "**<script>x</script>**",
          "`<script>x</script>`",
          "[<script>x</script>](https://e.com)",
          "| <script> |\n|---|\n| <img onerror=1> |"
        ] do
      out = assert_safe(text)
      refute out =~ "<script"
      refute out =~ "<img"
    end
  end

  test "links with other schemes stay text" do
    for url <- [
          "javascript:alert(1)",
          "JaVaScRiPt:alert(1)",
          " javascript:alert(1)",
          "java\tscript:alert(1)",
          "java\nscript:alert(1)",
          "javascript&#58;alert(1)",
          "&#106;avascript:alert(1)",
          "data:text/html;base64,PHNjcmlwdD4=",
          "DATA:text/html,<script>",
          "vbscript:msgbox(1)",
          "//evil.example",
          "/relative"
        ] do
      out = assert_safe("[click](#{url})")
      refute out =~ "<a ", url
      assert out =~ "click"
    end
  end

  test "allowed links open in a new tab" do
    for url <- ["http://e.com/a", "HTTPS://e.com", "mailto:a@e.com"] do
      assert assert_safe("[go](#{url})") ==
               ~s(<p><a href="#{url}" target="_blank" rel="noopener noreferrer nofollow">go</a></p>)
    end
  end

  test "a quote in a URL cannot leave the attribute" do
    out = assert_safe(~s|[x](https://e.com/"onmouseover="alert(1))|)

    assert out =~ ~s|href="https://e.com/&quot;onmouseover=&quot;alert(1)"|
    assert_safe(~s|https://e.com/"><script>alert(1)</script>|)
    assert_safe(~s|[x](https://e.com/'><script>)|)
  end

  test "bare URLs link without trailing punctuation" do
    out = assert_safe("See (https://e.com/a_(b)), or http://e.com/x?a=1&b=2.")

    assert out =~ ~s|href="https://e.com/a_(b)"|
    assert out =~ ~s(href="http://e.com/x?a=1&amp;b=2")
    assert out =~ "</a>), or"
  end

  test "links do not nest" do
    out = assert_safe("[see https://a.example and [b](https://b.example)](https://c.example)")

    assert length(Regex.scan(~r/<a /, out)) == 1
  end

  test "emphasis, strikethrough and inline code" do
    assert html("**b** *i* _j_ ***k*** ~~s~~ `*c*`") ==
             "<p><strong>b</strong> <em>i</em> <em>j</em> " <>
               "<strong><em>k</em></strong> <del>s</del> <code>*c*</code></p>"

    assert html("snake_case_name and 2 * 3 * 4") == "<p>snake_case_name and 2 * 3 * 4</p>"
    assert html("\\*not\\* `` a ` b ``") == "<p>*not* <code>a ` b</code></p>"
  end

  test "unclosed constructs stay text" do
    for text <- ["**bold", "a `code", "[label", "[label](https://e.com", "~~x", "_a"] do
      assert assert_safe(text) =~ String.slice(text, 0, 2)
      refute html(text) =~ ~r/<(strong|em|del|code)>/
    end
  end

  test "paragraphs keep line breaks" do
    assert html("a\r\nb\n\nc") == "<p>a<br>\nb</p><p>c</p>"
  end

  test "headings are shifted down and rules are drawn" do
    assert html("# A\n## B\n### C\n#### D\n###### E ##") ==
             "<h3>A</h3><h4>B</h4><h5>C</h5><h6>D</h6><h6>E</h6>"

    assert html("---\n* * *") == "<hr><hr>"
  end

  test "fenced code keeps its text and shows the language" do
    out = assert_safe("```elixir\n  <b> **x**\n\ty\n```\nafter")

    assert out =~ ~s(<span class="cc-code-lang">elixir</span>)
    assert out =~ ~s(<button type="button" class="cc-copy" data-cc-copy>Copy</button>)

    assert out =~
             ~s(<pre><code class="hl">) <> "  &lt;b&gt; **x**\n\ty</code></pre></div><p>after</p>"
  end

  test "an unclosed fence runs to the end" do
    assert html("~~~\n</code></pre><script>\n\n# x") =~
             ~s(<pre><code class="hl">) <>
               "&lt;/code&gt;&lt;/pre&gt;&lt;script&gt;\n\n# x</code></pre></div>"
  end

  test "a hostile language label is dropped" do
    for label <- [~s("><script>), "<img", "a'b", String.duplicate("x", 31)] do
      assert assert_safe("```#{label}\ncode\n```") =~ ~s(<span class="cc-code-lang"></span>)
    end
  end

  test "lists nest by indentation" do
    assert html("- a\n  - b\n  - c\n- d") ==
             "<ul><li>a<ul><li>b</li><li>c</li></ul></li><li>d</li></ul>"

    assert html("3. a\n4. b\n\n   more\n\nend") ==
             ~s(<ol start="3"><li>a</li><li>b<p>more</p></li></ol><p>end</p>)

    assert html("born in\n1986. Then") == "<p>born in<br>\n1986. Then</p>"
  end

  test "a list item holds a fenced block" do
    out = assert_safe("1. run\n\n   ```sh\n   ls\n\n   pwd\n   ```\n2. done")

    assert out =~ ~s(<pre><code class="hl">) <> "ls\n\npwd</code></pre>"
    assert out =~ "<li>done</li></ol>"
  end

  test "block quotes nest" do
    assert html("> a\n> > b") ==
             "<blockquote><p>a</p><blockquote><p>b</p></blockquote></blockquote>"
  end

  test "pipe tables" do
    assert html("| a | b |\n|:--|--:|\n| 1 \\| 2 |\n| 3 | 4 | 5 |") ==
             ~s(<div class="cc-table"><table><thead><tr><th>a</th><th>b</th></tr></thead><tbody>) <>
               "<tr><td>1 | 2</td><td></td></tr><tr><td>3</td><td>4</td></tr></tbody></table></div>"
  end

  test "table cells are bounded across the whole text" do
    wide = String.duplicate("|a", 64) <> "\n" <> String.duplicate("|-", 64)
    table = wide <> String.duplicate("\n|", 1_000) <> "\n| <b>last |"

    out = assert_safe(table <> "\n\n> " <> String.replace(table, "\n", "\n> "))

    assert length(Regex.scan(~r/<t[hd]>/, out)) <= 5_000
    assert out =~ ~s(</table></div><pre class="cc-pre">|)
    assert out =~ ~s(<blockquote><pre class="cc-pre">|a|a)
    assert out =~ "| &lt;b&gt;last |</pre>"
  end

  # Reductions, not time: rescanning from every `](` costs about 100 million.
  test "repeated broken links cost linear work" do
    text = "[" <> String.duplicate("](", 99_999)
    {:reductions, before} = Process.info(self(), :reductions)
    Markdown.to_html(text)
    {:reductions, after_render} = Process.info(self(), :reductions)

    assert after_render - before < 40_000_000
  end

  test "text over the size limit is shown preformatted" do
    out = html("<b>" <> String.duplicate("a", 200_000))

    assert String.starts_with?(out, ~s(<pre class="cc-pre">&lt;b&gt;aaa))
  end

  test "invalid UTF-8 does not crash" do
    assert html(<<"a", 0xFF, "b">>) == "<p>a\uFFFDb</p>"
  end

  # Generous for a loaded CI host; a quadratic renderer takes minutes here.
  @tag timeout: 120_000
  test "adversarial input finishes" do
    units = [
      "*a ",
      "**",
      "_",
      "[",
      "[](",
      "](",
      "`a``",
      "> ",
      "- ",
      "  - x\n",
      "- x\n\n",
      "<",
      "http://",
      "~~a ",
      "|",
      "# ",
      "\\"
    ]

    for unit <- units do
      text = String.duplicate(unit, div(100_000, byte_size(unit)))
      assert_safe(text)
    end

    wide = String.duplicate("|a", 20_000) <> "\n" <> String.duplicate("|-", 20_000)
    assert_safe(wide <> String.duplicate("\n|", 10_000))
    assert_safe("#" <> String.duplicate(" ", 100_000) <> "x")
  end
end
