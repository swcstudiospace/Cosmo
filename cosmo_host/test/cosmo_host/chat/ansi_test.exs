defmodule CosmoHost.Chat.AnsiTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Ansi

  defp html(text, opts \\ []) do
    {:safe, data} = Ansi.to_html(text, opts)
    IO.iodata_to_binary(data)
  end

  test "plain text is escaped" do
    assert html("hello <b> & \"x\"") == "hello &lt;b&gt; &amp; &quot;x&quot;"
    assert html(nil) == ""
    assert html("") == ""
  end

  test "bold and colours become classes" do
    assert html("\e[1;31;44mhi\e[0m there") ==
             ~s(<span class="ansi-bold ansi-fg-1 ansi-bg-4">hi</span> there)

    assert html("\e[91mred\e[102mgreen\e[0m") ==
             ~s(<span class="ansi-fg-9">red</span>) <>
               ~s(<span class="ansi-fg-9 ansi-bg-10">green</span>)
  end

  test "attributes turn off independently" do
    input =
      "\e[1;2;3;4;7;9mx" <>
        "\e[22my\e[23mz\e[24mw\e[27mv\e[29mu\e[0m"

    assert html(input) ==
             ~s(<span class="ansi-bold ansi-dim ansi-italic ansi-underline ansi-inverse ansi-strike">x</span>) <>
               ~s(<span class="ansi-italic ansi-underline ansi-inverse ansi-strike">y</span>) <>
               ~s(<span class="ansi-underline ansi-inverse ansi-strike">z</span>) <>
               ~s(<span class="ansi-inverse ansi-strike">w</span>) <>
               ~s(<span class="ansi-strike">v</span>) <>
               "u"
  end

  test "default foreground and background reset only their colour" do
    assert html("\e[31;44mA\e[39mB\e[0m") ==
             ~s(<span class="ansi-fg-1 ansi-bg-4">A</span>) <>
               ~s(<span class="ansi-bg-4">B</span>)

    assert html("\e[31;44mA\e[49mB") ==
             ~s(<span class="ansi-fg-1 ansi-bg-4">A</span>) <>
               ~s(<span class="ansi-fg-1">B</span>)
  end

  test "256 colour palette maps low colours to classes and the rest to rgb" do
    assert html("\e[38;5;9mA\e[48;5;9mB\e[0m") ==
             ~s(<span class="ansi-fg-9">A</span>) <>
               ~s(<span class="ansi-fg-9 ansi-bg-9">B</span>)

    assert html("\e[38;5;196mX\e[48;5;21mY\e[0m") ==
             ~s(<span style="color:#ff0000">X</span>) <>
               ~s(<span style="color:#ff0000;background-color:#0000ff">Y</span>)

    assert html("\e[38;5;231mW\e[48;5;232mK\e[0m") ==
             ~s(<span style="color:#ffffff">W</span>) <>
               ~s(<span style="color:#ffffff;background-color:#080808">K</span>)

    # Out-of-range palette index is ignored.
    assert html("\e[38;5;999mX\e[0m") == "X"
  end

  test "truecolor values are validated and formatted as hex" do
    assert html("\e[38;2;1;2;3;48;2;255;0;16mZ\e[0m") ==
             ~s(<span style="color:#010203;background-color:#ff0010">Z</span>)

    for bad <- ["38;2;300;0;0", "38;2;-1;0;0", "38;2;1;2", "38;5;300"] do
      assert html("\e[#{bad}mX\e[0m") == "X"
    end
  end

  test "reset clears styles and empty parameters reset" do
    assert html("\e[31mred\e[0mplain") == ~s(<span class="ansi-fg-1">red</span>plain)
    assert html("\e[31mred\e[mplain") == ~s(<span class="ansi-fg-1">red</span>plain)
  end

  test "each line keeps the segment after its last carriage return" do
    assert html("loading 10%\rloading 50%\rloading 100%\ndone") ==
             "loading 100%\ndone"

    assert html("a\rb\rc") == "c"
    assert html("trailing\r") == ""
  end

  test "OSC and non-SGR CSI sequences are stripped" do
    assert html("\e]0;My Title\ahello") == "hello"
    assert html("\e]0;My Title\e\\hello") == "hello"
    assert html("\e[2J\e[Hclear\e[?25h") == "clear"
    assert html("a\e]0;unterminated") == "a"
  end

  test "HTML in styled text stays escaped" do
    assert html("\e[1m<script>alert(1)</script>\e[0m") ==
             ~s{<span class="ansi-bold">&lt;script&gt;alert(1)&lt;/script&gt;</span>}

    refute html("\e[31m<img src=x onerror=1>\e[0m") =~ "<img"
  end

  test "invalid UTF-8 is replaced" do
    assert html(<<"a", 0xFF, "b">>) == "a\uFFFDb"
  end

  test "input over 64 KiB is truncated at a UTF-8 boundary and marked" do
    out = html(String.duplicate("a", 70_000))
    assert String.ends_with?(out, "\n…")
    assert byte_size(out) <= 65_540
    assert String.starts_with?(out, String.duplicate("a", 65_536))

    split = String.duplicate("a", 65_535) <> "é" <> "tail"
    out = html(split)
    assert String.valid?(out)
    assert out == String.duplicate("a", 65_535) <> "\n…"
  end

  test "options are accepted" do
    assert html("\e[1mx\e[0m", mode: :chat) == ~s(<span class="ansi-bold">x</span>)
  end
end
