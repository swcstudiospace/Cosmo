defmodule CosmoHost.Chat.DiffTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Diff

  defp render({:safe, data}), do: IO.iodata_to_binary(data)

  defp row_count(out), do: length(Regex.scan(~r/<tr /, out))

  test "for_edit with old lines computes adds and deletes" do
    out = render(Diff.for_edit("lib/a.ex", ["a", "b", "c", "d", "e"], [[2, 3, "B\nC"]]))

    assert out =~ ~s(<div class="cc-diff-path">lib/a.ex</div>)
    assert out =~ ~s(<table class="cc-diff-body">)

    assert out =~
             ~s(<tr class="diff-row diff-hunk"><td class="diff-no" colspan="4">@@ -1,5 +1,5 @@</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-del"><td class="diff-no">2</td><td class="diff-no"></td><td class="diff-sign">-</td><td class="diff-code">b</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-del"><td class="diff-no">3</td><td class="diff-no"></td><td class="diff-sign">-</td><td class="diff-code">c</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">2</td><td class="diff-sign">+</td><td class="diff-code">B</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">3</td><td class="diff-sign">+</td><td class="diff-code">C</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">1</td><td class="diff-no">1</td><td class="diff-sign"> </td><td class="diff-code">a</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">4</td><td class="diff-no">4</td><td class="diff-sign"> </td><td class="diff-code">d</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">5</td><td class="diff-no">5</td><td class="diff-sign"> </td><td class="diff-code">e</td></tr>)
  end

  test "for_edit handles insertion before a line" do
    out = render(Diff.for_edit("x", ["a", "b"], [[2, 1, "X"]]))

    assert out =~ ~s(@@ -1,2 +1,3 @@)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">2</td><td class="diff-sign">+</td><td class="diff-code">X</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">2</td><td class="diff-no">3</td><td class="diff-sign"> </td><td class="diff-code">b</td></tr>)

    refute out =~ "diff-del"
  end

  test "for_edit handles deletion and clamps out-of-range edits" do
    out = render(Diff.for_edit("x", ["a", "b", "c"], [[2, 2, ""]]))

    assert out =~ ~s(@@ -1,3 +1,2 @@)

    assert out =~
             ~s(<tr class="diff-row diff-del"><td class="diff-no">2</td><td class="diff-no"></td><td class="diff-sign">-</td><td class="diff-code">b</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">3</td><td class="diff-no">2</td><td class="diff-sign"> </td><td class="diff-code">c</td></tr>)

    refute out =~ "diff-add"

    clamped = render(Diff.for_edit("x", ["a", "b"], [[0, 99, "z"]]))
    assert clamped =~ ~s(@@ -1,2 +1,1 @@)
    assert clamped =~ ~s(<td class="diff-code">z</td>)
  end

  test "for_edit without old lines shows a hunk per edit and its added lines" do
    out = render(Diff.for_edit("x.ex", nil, [[3, 5, "one\ntwo"]]))

    assert out =~ ~s(<td class="diff-no" colspan="4">@@ lines 3-5 @@</td>)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">3</td><td class="diff-sign">+</td><td class="diff-code">one</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">4</td><td class="diff-sign">+</td><td class="diff-code">two</td></tr>)

    insert = render(Diff.for_edit("x.ex", nil, [[2, 1, "new"]]))
    assert insert =~ ~s(<td class="diff-no" colspan="4">@@ insert before 2 @@</td>)
    assert insert =~ ~s(<td class="diff-code">new</td>)

    delete = render(Diff.for_edit("x.ex", nil, [[4, 6, ""]]))
    assert delete =~ ~s(<td class="diff-no" colspan="4">@@ delete lines 4-6 @@</td>)
    refute delete =~ "diff-add"

    empty_insert = render(Diff.for_edit("x.ex", nil, [[2, 1, ""]]))
    assert empty_insert =~ ~s(<td class="diff-no" colspan="4">@@ insert before 2 @@</td>)
    refute empty_insert =~ "diff-add"
  end

  test "for_write with absent old content renders every line as an addition" do
    for absent <- [:absent, nil] do
      out = render(Diff.for_write("new.txt", absent, "one\ntwo"))

      assert out =~ ~s(<div class="cc-diff-path">new.txt</div>)
      refute out =~ "diff-del"

      assert out =~
               ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">1</td><td class="diff-sign">+</td><td class="diff-code">one</td></tr>)

      assert out =~
               ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">2</td><td class="diff-sign">+</td><td class="diff-code">two</td></tr>)
    end
  end

  test "for_write replacing content shows deletes and adds" do
    out = render(Diff.for_write("a.txt", "a\nb\nc", "a\nx\nc"))

    assert out =~ ~s(@@ -1,3 +1,3 @@)

    assert out =~
             ~s(<tr class="diff-row diff-del"><td class="diff-no">2</td><td class="diff-no"></td><td class="diff-sign">-</td><td class="diff-code">b</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-add"><td class="diff-no"></td><td class="diff-no">2</td><td class="diff-sign">+</td><td class="diff-code">x</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">1</td><td class="diff-no">1</td><td class="diff-sign"> </td><td class="diff-code">a</td></tr>)

    assert out =~
             ~s(<tr class="diff-row diff-ctx"><td class="diff-no">3</td><td class="diff-no">3</td><td class="diff-sign"> </td><td class="diff-code">c</td></tr>)
  end

  test "for_write with identical content has no hunks" do
    out = render(Diff.for_write("a.txt", "a\nb", "a\nb"))
    assert out =~ ~s(<div class="cc-diff-path">a.txt</div>)
    refute out =~ "diff-row"
  end

  test "path, old lines, replacements and new content are HTML-escaped" do
    out =
      render(Diff.for_edit("<path>.ex", ["<b>"], [[1, 1, "<script>alert(1)</script>"]]))

    assert out =~ ~s(<div class="cc-diff-path">&lt;path&gt;.ex</div>)
    assert out =~ "&lt;b&gt;"
    assert out =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute out =~ "<script"
    refute out =~ "<b>"

    write = render(Diff.for_write("<w>.txt", :absent, "<img src=x onerror=1>"))
    assert write =~ ~s(<div class="cc-diff-path">&lt;w&gt;.txt</div>)
    assert write =~ "&lt;img src=x onerror=1&gt;"
    refute write =~ "<img"
  end

  test "invalid edits render a neutral message row" do
    for edits <- [
          :bad,
          nil,
          %{"a" => 1},
          [[1, 2]],
          [[1, 2, 3]],
          [["a", 1, "x"]],
          [[1.0, 2, "x"]]
        ] do
      out = render(Diff.for_edit("x.ex", nil, edits))
      assert out =~ "Invalid edit"
      assert out =~ ~s(<div class="cc-diff-path">x.ex</div>)
    end

    assert render(Diff.for_edit("x.ex", ["a"], [[1, 2]])) =~ "Invalid edit"
  end

  test "huge old line lists stay bounded to the neighborhood of edits" do
    old_lines = for i <- 1..5000, do: "line #{i}"
    out = render(Diff.for_edit("big.txt", old_lines, [[2500, 2500, "changed"]]))

    assert row_count(out) == 9
    refute out =~ "truncated"
  end

  test "rendered rows are capped at 2000 with a truncation note" do
    old_lines = List.duplicate("old", 100)
    replacement = String.duplicate("new\n", 2500) <> "end"
    out = render(Diff.for_edit("big.txt", old_lines, [[1, 100, replacement]]))

    assert out =~ "… truncated …"
    assert row_count(out) <= 2001

    old = Enum.map_join(1..2000, "\n", &"old #{&1}")
    new = Enum.map_join(1..2000, "\n", &"new #{&1}")
    out = render(Diff.for_write("big.txt", old, new))

    assert out =~ "… truncated …"
    assert row_count(out) <= 2001
  end

  test "more than 256 edits are bounded and marked" do
    edits = for i <- 1..300, do: [i, i, "x"]
    out = render(Diff.for_edit("x", nil, edits))

    assert out =~ "… truncated …"
    assert row_count(out) <= 2001
  end

  test "empty old lines and empty edits do not crash" do
    assert render(Diff.for_edit("x", [], [])) =~ ~s(<table class="cc-diff-body">)
    assert render(Diff.for_edit("x", [], [[1, 0, "one"]])) =~ ~s(<td class="diff-code">one</td>)
    assert render(Diff.for_write("x", :absent, "")) =~ ~s(<table class="cc-diff-body">)
  end

  test "invalid UTF-8 in diff content does not crash" do
    out = render(Diff.for_edit("x", ["a"], [[1, 1, <<"b", 0xFF>>]]))
    assert String.valid?(out)
    assert out =~ "b\uFFFD"
  end
end
