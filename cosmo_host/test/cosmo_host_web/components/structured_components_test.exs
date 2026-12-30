defmodule CosmoHostWeb.StructuredComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias CosmoHostWeb.ChatComponents
  alias CosmoHostWeb.StructuredComponents

  defp render(output) do
    render_component(&StructuredComponents.structured_output/1, output: output)
  end

  defp frag(output), do: output |> render() |> LazyHTML.from_fragment()

  defp count(html, selector), do: html |> LazyHTML.query(selector) |> Enum.count()

  defp texts(html, selector) do
    html
    |> LazyHTML.query(selector)
    |> Enum.map(&(LazyHTML.text(&1) |> String.trim()))
  end

  defp text(html, selector), do: html |> LazyHTML.query(selector) |> LazyHTML.text()

  describe "structured_output/1 with JSON" do
    test "renders object keys as key/value rows" do
      output =
        Jason.encode!(%{"count" => 3, "name" => "cosmo", "none" => nil, "ok" => true})

      html = frag(output)

      assert count(html, "dl.cc-kv .cc-kv-row") == 4
      assert texts(html, ".cc-kv-key") == ["count", "name", "none", "ok"]
      assert texts(html, ".cc-kv-val") == ["3", "cosmo", "null", "true"]
      assert count(html, ".cc-tool-output") == 0
    end

    test "recurses into nested objects and lists" do
      html = frag(~s({"outer":{"inner":"value"},"items":["a","b"]}))
      frag = html

      assert count(frag, ".cc-kv") == 2
      assert texts(frag, ".cc-kv-key") == ["items", "outer", "inner"]
      # The root object, the nested object and the list each render a node.
      assert count(frag, ".cc-json-node") == 3
      assert count(frag, "ul.cc-json-list li") == 2
      assert text(frag, ".cc-kv") =~ "value"
    end

    test "renders an array of objects sharing keys as a table" do
      output = Jason.encode!([%{"id" => 1, "name" => "a"}, %{"id" => 2, "name" => "b"}])
      html = frag(output)

      assert count(html, "table.cc-json-table") == 1
      assert texts(html, ".cc-json-table thead th") == ["id", "name"]
      assert count(html, ".cc-json-table tbody tr") == 2
      assert texts(html, ".cc-json-table tbody tr:first-child td") == ["1", "a"]
      assert count(html, ".cc-json-table tbody tr:nth-child(2) td") == 2
      assert text(html, ".cc-json-table tbody tr:nth-child(2)") =~ "b"
    end

    test "caps table columns at eight and notes the rest" do
      row = Map.new(0..11, fn i -> {"k#{i}", i} end)
      html = frag(Jason.encode!([row, row]))

      assert count(html, ".cc-json-table thead th") == 8
      assert texts(html, ".cc-json-more") == ["… 4 more keys"]
    end

    test "renders arrays of scalars as a list" do
      html = frag(~s(["beta", 2, true, null]))

      assert count(html, "ul.cc-json-list li") == 4
      assert count(html, "table.cc-json-table") == 0
      assert text(html, "ul.cc-json-list") =~ "beta"
      assert text(html, "ul.cc-json-list") =~ "true"
    end

    test "renders long or multiline strings as code blocks and short ones inline" do
      html = frag(Jason.encode!(%{"text" => "line one\nline two", "id" => "short"}))

      assert count(html, "pre.cc-json-code") == 1
      assert text(html, "pre.cc-json-code") =~ "line two"
      assert texts(html, ".cc-json-string") == ["short"]

      long = frag(Jason.encode!(%{"blob" => String.duplicate("a", 5_000)}))
      assert count(long, "pre.cc-json-code") == 1

      clipped = long |> LazyHTML.query("pre.cc-json-code") |> LazyHTML.text()

      assert String.ends_with?(clipped, "…")
      assert byte_size(clipped) <= 4_003
      assert String.length(clipped) <= 4_001
    end

    test "recurses into string values that hold JSON" do
      inner = Jason.encode!(%{"kept" => true})
      html = frag(Jason.encode!(%{"result" => inner}))

      assert count(html, "dl.cc-kv .cc-kv-row") == 2
      assert texts(html, ".cc-kv-key") == ["result", "kept"]
    end

    test "caps lists at fifty items and notes the rest" do
      html = frag(Jason.encode!(Enum.to_list(1..60)))

      assert count(html, "ul.cc-json-list li") == 50
      assert texts(html, ".cc-json-more") == ["… 10 more"]
    end

    test "stops recursing past the depth limit and shows JSON instead" do
      nested = Enum.reduce(1..8, "leaf", fn _i, acc -> %{"n" => acc} end)
      html = frag(Jason.encode!(nested))

      assert count(html, "pre.cc-json-code") == 1
      assert text(html, "pre.cc-json-code") =~ ~s("n")
      assert count(html, ".cc-kv-row") == 6
    end

    test "escapes HTML and script tags in JSON keys and values" do
      output =
        Jason.encode!(%{
          "<script>alert(1)</script>" => "<script>alert(2)</script>",
          "html" => "<img src=x onerror=\"alert(3)\">"
        })

      rendered = render(output)

      refute rendered =~ "<script>"
      refute rendered =~ "<img"
      assert rendered =~ "&lt;script&gt;"
      assert rendered =~ "&lt;img"
      assert rendered =~ "alert(1)"
    end
  end

  describe "structured_output/1 with XML" do
    test "renders a header and body per section" do
      output = """
      <!-- note -->
      <content>
      line one
      line two
      </content>
      <title>Short line</title>
      """

      html = frag(output)

      assert count(html, ".cc-xml-section") == 2
      assert texts(html, ".cc-xml-tag") == ["content", "title"]
      assert count(html, "pre.cc-xml-body") == 1
      assert text(html, "pre.cc-xml-body") =~ "line one"
      assert text(html, "pre.cc-xml-body") =~ "line two"
      assert texts(html, ".cc-xml-line") == ["Short line"]
    end

    test "escapes HTML and script tags in XML bodies" do
      rendered = render("<content><script>alert(1)</script></content>")

      refute rendered =~ "<script>"
      assert rendered =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    end
  end

  describe "structured_output/1 with plain text" do
    test "renders plain output as the raw pre block" do
      html = frag("plain output\nsecond line")

      assert count(html, ".cc-tool-output") == 1
      assert count(html, ".cc-structured") == 0
      assert text(html, ".cc-tool-output") =~ "second line"
    end

    test "renders nothing for empty output" do
      assert count(frag(""), ".cc-tool-output") == 0
      assert count(frag(""), ".cc-structured") == 0
    end
  end

  test "the default tool card renders JSON output through the structured view" do
    output = Jason.encode!(%{"kept" => [%{"id" => "a"}]})

    html =
      render_component(&ChatComponents.item/1,
        id: "item-1",
        item: %{
          kind: :tool,
          call_id: "c",
          name: "kept_tools",
          args: %{},
          status: "ok",
          output: output
        }
      )

    frag = LazyHTML.from_fragment(html)
    assert count(frag, ".cc-tool-body .cc-kv-row") == 1
    assert count(frag, ".cc-tool-body .cc-json-table tbody tr") == 1
    assert count(frag, ".cc-tool-output") == 0
  end
end
