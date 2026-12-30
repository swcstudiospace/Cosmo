defmodule CosmoHost.Agent.WorkspaceTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Workspace
  alias CosmoHost.Native

  setup do
    base = Path.join(System.tmp_dir!(), "cosmo-ws-#{System.unique_integer([:positive])}")
    root = Path.join(base, "root")
    File.mkdir_p!(Path.join(root, ".git"))
    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(base, "secret.txt"), "outside needle\n")
    File.write!(Path.join(root, "lib/a.txt"), "one\ntwo\nthree\nfour\n")
    File.ln_s!(base, Path.join(root, "out"))

    previous = Application.fetch_env(:cosmo_host, :agent_workspace)
    Application.put_env(:cosmo_host, :agent_workspace, root)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_workspace, old)
        :error -> Application.delete_env(:cosmo_host, :agent_workspace)
      end

      File.rm_rf!(base)
    end)

    %{root: root, session: "agt-ws-#{System.unique_integer([:positive])}"}
  end

  test "the kernel's edit check is reachable" do
    assert Native.edit_check(4, [{0, 2}], [{0, 2}]) == {:ok, :accepted}
    assert Native.edit_check(4, [{0, 2}], [{1, 3}]) == {:error, {:unseen_lines, 0, 2}}
    assert Native.edit_check(4, [{0, 4}], [{2, 5}]) == {:error, {:out_of_range, 0, 2}}
  end

  test "the file tools are absent without a workspace" do
    Application.delete_env(:cosmo_host, :agent_workspace)
    Application.delete_env(:cosmo_host, :agent_workspaces)
    assert Tools.Workspace.tools() == []
    assert Tools.Shell.tools() == []
    refute Enum.any?(Tools.default(), &(&1.name == "workspace_read"))
  end

  test "the file tools follow configured workspace roots", %{root: root} do
    Application.delete_env(:cosmo_host, :agent_workspace)
    put_env(:agent_workspaces, [root])

    assert Workspace.root() == root
    assert [%{label: "root", path: ^root}] = Workspace.allowed()
    assert Enum.any?(Tools.Workspace.tools(), &(&1.name == "workspace_read"))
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

  test "a workspace that holds the journal is refused", %{root: root} do
    put_env(:agent_journal_dir, Path.join(root, "state/journal"))

    assert Workspace.root() == nil
    assert Workspace.refusal() =~ "state/journal"
    assert Tools.Workspace.tools() == []
    assert Tools.Shell.tools() == []
  end

  test "a workspace inside a secret directory is refused", %{root: root} do
    put_env(:harness_state_dir, Path.dirname(root))

    assert Workspace.root() == nil
  end

  test "a linked workspace above the token file is refused, a sibling is not", %{root: root} do
    base = Path.dirname(root)
    home = Path.join(base, "home")
    File.mkdir_p!(Path.join(home, "secrets"))
    link = Path.join(base, "link")
    File.ln_s!(home, link)
    put_env(CosmoHost.OperatorSurface, token_path: Path.join(home, "secrets/token"))

    assert Workspace.root() == root

    put_env(:agent_workspace, link)
    assert Workspace.root() == nil
  end

  test "reads numbered lines with the file's hash", %{session: session} do
    assert {:ok, text} = read(session, "lib/a.txt", 2, 2)
    assert text =~ "2|two\n3|three\n"
    assert text =~ "lines 2-3 of 4"
    refute text =~ "1|one"
    assert text =~ sha("one\ntwo\nthree\nfour\n")
  end

  test "edits only lines that were shown, against the hash that was read", %{
    session: session,
    root: root
  } do
    file = Path.join(root, "lib/a.txt")
    hash = sha(File.read!(file))

    assert {:error, message} = edit(session, "lib/a.txt", hash, [[1, 1, "x"]])
    assert message =~ "workspace_read"

    {:ok, _} = read(session, "lib/a.txt", 2, 2)

    assert {:error, message} = edit(session, "lib/a.txt", hash, [[4, 4, "x"]])
    assert message =~ "unseen_lines"
    {:ok, _} = read(session, "lib/a.txt", 1, 1)

    assert {:ok, _} =
             edit(session, "lib/a.txt", hash, [[2, 1, "new"], [3, 3, "THREE\n"]])

    assert File.read!(file) == "one\nnew\ntwo\nTHREE\nfour\n"

    # The old hash no longer matches, so nothing is written.
    assert {:error, message} = edit(session, "lib/a.txt", hash, [[2, 2, "y"]])
    assert message =~ "changed"
    assert File.read!(file) == "one\nnew\ntwo\nTHREE\nfour\n"
  end

  test "keeps the mode and a missing final newline", %{session: session, root: root} do
    file = Path.join(root, "run.sh")
    File.write!(file, "a\nb")
    File.chmod!(file, 0o755)
    {:ok, _} = read(session, "run.sh", 1, nil)

    assert {:ok, _} = edit(session, "run.sh", sha("a\nb"), [[3, 2, "c"]])
    assert File.read!(file) == "a\nb\nc"
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o755
  end

  test "creates once and overwrites only a file read whole", %{session: session, root: root} do
    assert {:ok, _} = write(session, "new/b.txt", "absent", "hi\n")
    assert File.read!(Path.join(root, "new/b.txt")) == "hi\n"
    assert {:error, message} = write(session, "new/b.txt", "absent", "no\n")
    assert message =~ "exists"

    hash = sha(File.read!(Path.join(root, "lib/a.txt")))
    {:ok, _} = read(session, "lib/a.txt", 1, 3)
    assert {:error, _} = write(session, "lib/a.txt", hash, "gone\n")

    {:ok, _} = read(session, "lib/a.txt", 4, 1)
    assert {:ok, _} = write(session, "lib/a.txt", hash, "gone\n")
    assert File.read!(Path.join(root, "lib/a.txt")) == "gone\n"
  end

  test "stays inside the root and out of .git", %{session: session, root: root} do
    for path <- ["../secret.txt", "/etc/hostname", "out/secret.txt", "lib/../../secret.txt"] do
      assert {:error, _} = read(session, path, 1, nil), path
      assert {:error, _} = write(session, path, "absent", "x"), path
    end

    assert {:error, message} = write(session, ".git/config", "absent", "x")
    assert message =~ ".git"
    refute File.exists?(Path.join(root, ".git/config"))

    File.write!(Path.join(root, ".git/config"), "url = https://token@host\n")

    for path <- [".git/config", "lib/../.git/config", ".GIT/config"] do
      assert {:error, _} = read(session, path, 1, nil), path
    end

    assert {:error, _} = Workspace.list(".git")
    assert {:error, _} = Workspace.search("token", ".git", nil)
  end

  test "the file access follows no symlink, whatever was checked before", %{root: root} do
    File.ln_s!("a.txt", Path.join(root, "lib/link"))

    assert Native.fs_read(root, ["out", "secret.txt"], 100) == {:error, :symlink}
    assert Native.fs_read(root, ["lib", "link"], 100) == {:error, :symlink}
    assert Native.fs_list(root, ["out"]) == {:error, :symlink}
    assert Native.fs_create(root, ["out", "new"], "x", 0o644) == {:error, :symlink}

    assert Native.fs_replace(root, ["out", "secret.txt"], "x", 0o644, "outside needle\n") ==
             {:error, :symlink}

    refute File.exists?(Path.join(root, "../new"))
    assert File.read!(Path.join(root, "../secret.txt")) == "outside needle\n"

    for bad <- ["..", ".", "", "a.txt/b", "a\0b"] do
      assert {:error, {:io, _}} = Native.fs_read(root, ["lib", bad], 100), inspect(bad)
    end
  end

  test "reads no more than the limit and replaces only what it expected", %{root: root} do
    assert Native.fs_read(root, ["lib", "a.txt"], 4) == {:error, {:too_large, 19}}

    assert Native.fs_replace(root, ["lib", "a.txt"], "x", 0o644, "one\n") == {:error, :changed}
    assert File.read!(Path.join(root, "lib/a.txt")) == "one\ntwo\nthree\nfour\n"
    assert File.ls!(Path.join(root, "lib")) == ["a.txt"]
  end

  test "refuses an edit that would outgrow the limit", %{session: session, root: root} do
    content = String.duplicate(String.duplicate("x", 99) <> "\n", 2_600)
    File.write!(Path.join(root, "big.txt"), content)
    {:ok, _} = read(session, "big.txt", 1, 1)

    added = [[1, 0, String.duplicate("y", 3_000)]]
    assert {:error, message} = edit(session, "big.txt", sha(content), added)
    assert message =~ "limit"
    assert File.read!(Path.join(root, "big.txt")) == content
  end

  test "writes nothing it could not read back", %{session: session, root: root} do
    assert {:error, message} = write(session, "nul.txt", "absent", "a\0b")
    assert message =~ "UTF-8"
    refute File.exists?(Path.join(root, "nul.txt"))

    content = File.read!(Path.join(root, "lib/a.txt"))
    {:ok, _} = read(session, "lib/a.txt", 1, nil)

    for bad <- ["a\0b", <<0xFF>>] do
      assert {:error, _} = edit(session, "lib/a.txt", sha(content), [[1, 1, bad]])
      assert {:error, _} = write(session, "lib/a.txt", sha(content), bad)
    end

    assert File.read!(Path.join(root, "lib/a.txt")) == content
  end

  test "keeps CRLF endings when the last line has none", %{session: session, root: root} do
    file = Path.join(root, "win.txt")
    File.write!(file, "a\r\nb")
    {:ok, _} = read(session, "win.txt", 1, nil)

    assert {:ok, _} = edit(session, "win.txt", sha("a\r\nb"), [[3, 2, "c"]])
    assert File.read!(file) == "a\r\nb\r\nc"
  end

  test "refuses a search that backtracks without end", %{root: root} do
    File.write!(Path.join(root, "lib/long.txt"), String.duplicate("a", 40) <> "!\n")

    assert {:error, message} = Workspace.search("(a+)+$", ".", nil)
    assert message =~ "too costly"
  end

  test "no tool but a read runs on cut arguments", %{session: session, root: root} do
    tools = Tools.Workspace.tools()
    context = %{session_id: session}
    args = %{"path" => "cut.txt", "hash" => "absent", "content" => "x", "_truncated" => true}

    assert {false, message} =
             Tools.run(Tools.lookup(tools, "workspace_write"), args, context, self())

    assert message =~ "cut"
    refute File.exists?(Path.join(root, "cut.txt"))

    args = %{"path" => "lib/a.txt", "_truncated" => true}
    assert {true, _} = Tools.run(Tools.lookup(tools, "workspace_read"), args, context, self())
  end

  test "search skips symlinks, .git and binaries", %{root: root} do
    File.write!(Path.join(root, ".git/x"), "needle\n")
    File.write!(Path.join(root, "bin.dat"), <<0, "needle">>)
    File.write!(Path.join(root, "lib/c.ex"), "a\nneedle here\n")

    assert {:ok, "lib/c.ex:2: needle here"} = Workspace.search("needle", ".", nil)
    assert {:ok, "no matches"} = Workspace.search("needle", ".", "*.txt")
  end

  test "lists one directory" do
    assert {:ok, listing} = Workspace.list(".")
    assert listing == ".git/\nlib/\nout@"
  end

  # The reads of the test stand in for the journal a session would keep.
  defp read(session, path, offset, limit) do
    with {:ok, text} = result <- Workspace.read(session, path, offset, limit) do
      row = %{
        "kind" => "tool_result",
        "name" => "workspace_read",
        "status" => "ok",
        "seq" => 0,
        "content" => text
      }

      Process.put(:reads, [row | Process.get(:reads, [])])
      result
    end
  end

  defp shown, do: Shown.versions([%{"kind" => "assistant"} | Process.get(:reads, [])])

  defp edit(session, path, hash, edits), do: Workspace.edit(session, path, hash, edits, shown())

  defp write(session, path, hash, content),
    do: Workspace.write(session, path, hash, content, shown())

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
end
