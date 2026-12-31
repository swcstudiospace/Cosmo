defmodule CosmoHost.Agent.ToolResultTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{Frame, ToolResult}

  @moduletag :tmp_dir

  defp saved_path(shaped) do
    [path] = Regex.run(~r/full output saved at (.+?) \.\.\.\]/, shaped, capture: :all_but_first)
    path
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  test "output within the cap is returned unchanged and not spilled", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "spill")
    assert ToolResult.shape("short", cap: 100, dir: dir, session_id: "s", call_id: "c") == "short"
    refute File.exists?(dir)
  end

  test "an oversized result keeps a 40% head and 60% tail with a clear marker" do
    output =
      "HEAD-" <>
        String.duplicate("a", 1_000) <> "MIDDLE" <> String.duplicate("b", 1_000) <> "-TAIL-END"

    shaped =
      ToolResult.shape(output,
        cap: 600,
        spill: false,
        session_id: "s",
        call_id: "c"
      )

    assert byte_size(shaped) <= 600
    assert String.starts_with?(shaped, "HEAD-")
    assert String.ends_with?(shaped, Frame.result_marker())
    assert shaped =~ "total #{byte_size(output)} bytes"
    assert shaped =~ "full output not saved"
    assert shaped =~ "(40% head, 60% tail)"

    [head, rest] = String.split(shaped, "\n[... truncated: ", parts: 2)
    [_details, tail_rest] = String.split(rest, " ...]\n", parts: 2)
    tail = String.replace_suffix(tail_rest, Frame.result_marker(), "")

    assert String.ends_with?(tail, "-TAIL-END")

    kept = byte_size(head) + byte_size(tail)
    assert shaped =~ "#{kept} bytes kept"
    ratio = byte_size(head) / kept
    assert ratio >= 0.39 and ratio <= 0.41
    assert byte_size(tail) > byte_size(head)
  end

  test "the full output is spilled outside the workspace with 0600 permissions", %{tmp_dir: tmp} do
    workspace = Path.join(tmp, "workspace")
    File.mkdir_p!(workspace)
    spill = Path.join(tmp, "spill")
    output = "START" <> String.duplicate("x", 5_000) <> "END"

    shaped =
      ToolResult.shape(output,
        cap: 1_000,
        dir: spill,
        session_id: "sess-1",
        call_id: "call-1",
        workspace: workspace
      )

    path = saved_path(shaped)
    assert String.starts_with?(path, Path.expand(spill) <> "/")
    refute String.starts_with?(path, Path.expand(workspace) <> "/")
    assert File.read!(path) == output
    stat = File.stat!(path)
    assert Bitwise.band(stat.mode, 0o777) == 0o600
    dir_stat = File.stat!(Path.dirname(path))
    assert Bitwise.band(dir_stat.mode, 0o777) == 0o700
    assert shaped =~ "total #{byte_size(output)} bytes"
  end

  test "a hostile session or call id cannot escape or appear in the path", %{tmp_dir: tmp} do
    spill = Path.join(tmp, "spill")
    secret = "tok-SECRET-9f3a"
    output = String.duplicate("z", 2_000)

    shaped =
      ToolResult.shape(output,
        cap: 500,
        dir: spill,
        session_id: "../#{secret}/../../",
        call_id: "/etc/passwd-#{secret}"
      )

    path = saved_path(shaped)
    assert String.starts_with?(path, Path.expand(spill) <> "/")
    refute String.contains?(path, secret)
    refute String.contains?(path, "passwd")
    refute String.contains?(shaped, secret)
    assert File.read!(path) == output
  end

  test "a spill write failure falls back to head and tail without a path", %{tmp_dir: tmp} do
    blocker = Path.join(tmp, "blocker")
    File.write!(blocker, "not a directory")
    output = String.duplicate("q", 3_000)

    shaped =
      ToolResult.shape(output,
        cap: 700,
        dir: blocker,
        session_id: "s",
        call_id: "c"
      )

    refute shaped =~ "full output saved at"
    assert shaped =~ "full output not saved"
    assert shaped =~ "total #{byte_size(output)} bytes"
    assert String.ends_with?(shaped, Frame.result_marker())
    assert byte_size(shaped) <= 700
  end

  test "a spill directory inside the workspace is refused", %{tmp_dir: tmp} do
    workspace = Path.join(tmp, "workspace")
    File.mkdir_p!(workspace)
    output = String.duplicate("w", 2_000)

    shaped =
      ToolResult.shape(output,
        cap: 600,
        dir: Path.join(workspace, "spill"),
        session_id: "s",
        call_id: "c",
        workspace: workspace
      )

    refute shaped =~ "full output saved at"
    refute File.exists?(Path.join(workspace, "spill"))
    assert String.ends_with?(shaped, Frame.result_marker())
  end

  test "the cap comes from :agent_result_bytes when configured", %{tmp_dir: tmp} do
    put_env(:agent_result_bytes, 400)
    spill = Path.join(tmp, "spill")
    assert ToolResult.cap() == 400

    output = String.duplicate("e", 2_000)
    shaped = ToolResult.shape(output, dir: spill, session_id: "s", call_id: "c")

    assert byte_size(shaped) <= 400
    assert String.ends_with?(shaped, Frame.result_marker())
    assert shaped =~ "total #{byte_size(output)} bytes"
    assert File.read!(saved_path(shaped)) == output
  end

  test "invalid UTF-8 is replaced and a cut never splits a character", %{tmp_dir: _tmp} do
    output = String.duplicate("é", 1_000) <> <<0xFF, 0xFE>> <> String.duplicate("ü", 100)

    shaped = ToolResult.shape(output, cap: 501, spill: false, session_id: "s", call_id: "c")

    assert String.valid?(shaped)
    assert byte_size(shaped) <= 501
    assert String.ends_with?(shaped, Frame.result_marker())
  end
end
