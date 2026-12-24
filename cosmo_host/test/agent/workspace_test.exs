defmodule CosmoHost.Agent.WorkspaceTest do
  use ExUnit.Case, async: false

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
    assert Tools.Workspace.tools() == []
    assert Tools.Shell.tools() == []
    refute Enum.any?(Tools.default(), &(&1.name == "workspace_read"))
  end

  test "reads numbered lines with the file's hash", %{session: session} do
    assert {:ok, text} = Workspace.read(session, "lib/a.txt", 2, 2)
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

    assert {:error, message} = Workspace.edit(session, "lib/a.txt", hash, [[1, 1, "x"]])
    assert message =~ "workspace_read"

    {:ok, _} = Workspace.read(session, "lib/a.txt", 2, 2)

    assert {:error, message} = Workspace.edit(session, "lib/a.txt", hash, [[4, 4, "x"]])
    assert message =~ "unseen_lines"
    {:ok, _} = Workspace.read(session, "lib/a.txt", 1, 1)

    assert {:ok, _} =
             Workspace.edit(session, "lib/a.txt", hash, [[2, 1, "new"], [3, 3, "THREE\n"]])

    assert File.read!(file) == "one\nnew\ntwo\nTHREE\nfour\n"

    # The old hash no longer matches, so nothing is written.
    assert {:error, message} = Workspace.edit(session, "lib/a.txt", hash, [[2, 2, "y"]])
    assert message =~ "changed"
    assert File.read!(file) == "one\nnew\ntwo\nTHREE\nfour\n"
  end

  test "keeps the mode and a missing final newline", %{session: session, root: root} do
    file = Path.join(root, "run.sh")
    File.write!(file, "a\nb")
    File.chmod!(file, 0o755)
    {:ok, _} = Workspace.read(session, "run.sh", 1, nil)

    assert {:ok, _} = Workspace.edit(session, "run.sh", sha("a\nb"), [[3, 2, "c"]])
    assert File.read!(file) == "a\nb\nc"
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o755
  end

  test "creates once and overwrites only a file read whole", %{session: session, root: root} do
    assert {:ok, _} = Workspace.write(session, "new/b.txt", "absent", "hi\n")
    assert File.read!(Path.join(root, "new/b.txt")) == "hi\n"
    assert {:error, message} = Workspace.write(session, "new/b.txt", "absent", "no\n")
    assert message =~ "exists"

    hash = sha(File.read!(Path.join(root, "lib/a.txt")))
    {:ok, _} = Workspace.read(session, "lib/a.txt", 1, 3)
    assert {:error, _} = Workspace.write(session, "lib/a.txt", hash, "gone\n")

    {:ok, _} = Workspace.read(session, "lib/a.txt", 4, 1)
    assert {:ok, _} = Workspace.write(session, "lib/a.txt", hash, "gone\n")
    assert File.read!(Path.join(root, "lib/a.txt")) == "gone\n"
  end

  test "stays inside the root and out of .git", %{session: session, root: root} do
    for path <- ["../secret.txt", "/etc/hostname", "out/secret.txt", "lib/../../secret.txt"] do
      assert {:error, _} = Workspace.read(session, path, 1, nil), path
      assert {:error, _} = Workspace.write(session, path, "absent", "x"), path
    end

    assert {:error, message} = Workspace.write(session, ".git/config", "absent", "x")
    assert message =~ ".git"
    refute File.exists?(Path.join(root, ".git/config"))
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

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
end
