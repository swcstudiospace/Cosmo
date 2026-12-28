defmodule CosmoHost.SkillsVerifyTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Verifier
  alias CosmoHost.Agent.Workspace
  alias CosmoHost.Skills

  setup do
    base = Path.join(System.tmp_dir!(), "cosmo-verify-#{System.unique_integer([:positive])}")
    File.mkdir_p!(base)
    put_env(:agent_verify_calls, :enforce)
    on_exit(fn -> File.rm_rf!(base) end)
    %{base: base}
  end

  test "every carried file passes the skill load check" do
    assert {:ok, [_ | _] = entries} = Skills.list()

    for %{"id" => id} <- entries do
      assert {:ok, entry, bytes} = Skills.carried(id)

      assert %{verdict: :verified, sha256: sha256} = Verifier.skill_load(entry, bytes),
             "#{id} failed verification"

      assert sha256 == entry["sha256"]
    end
  end

  test "a tampered copy fails on its length or its digest", %{base: base} do
    assert {:ok, entry, <<first, rest::binary>> = bytes} = Skills.carried("core/rust")
    copy = Path.join(base, "SKILL.json")

    File.write!(copy, <<Bitwise.bxor(first, 1), rest::binary>>)

    assert %{verdict: :failed, reason: "digest"} = Verifier.skill_load(entry, File.read!(copy))

    File.write!(copy, [bytes, "\n"])

    assert %{verdict: :failed, reason: "length"} = Verifier.skill_load(entry, File.read!(copy))
  end

  test "under :record a verifier that cannot answer logs and refuses nothing", %{base: base} do
    put_env(:agent_verify_calls, :record)
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")
    put_env(:agent_workspace, base)
    session = "agt-verify-#{System.unique_integer([:positive])}"

    log =
      capture_log(fn ->
        assert {:ok, %{"entry" => %{"id" => "core/rust"}}} = Skills.read("core/rust")

        assert {:ok, "created a.txt" <> _} =
                 Workspace.write(session, "a.txt", "absent", "one\n", %{})
      end)

    assert log =~ "core/rust failed verification (verifier_unavailable)"
    assert File.read!(Path.join(base, "a.txt")) == "one\n"
  end

  test "under :enforce a skill that cannot be verified is not read" do
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")

    assert {:error, "core/rust failed verification (verifier_unavailable)"} =
             Skills.read("core/rust")
  end

  test "under :enforce an unverifiable write fails and leaves the file as found", %{base: base} do
    put_env(:agent_workspace, base)
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")
    session = "agt-verify-#{System.unique_integer([:positive])}"

    assert {:error, message} = Workspace.write(session, "a.txt", "absent", "one\n", %{})
    assert message =~ "write verification failed (verifier_unavailable)"
    assert File.read!(Path.join(base, "a.txt")) == "one\n"
  end

  test "workspace writes succeed when the bytes read back are verified", %{base: base} do
    put_env(:agent_workspace, base)
    session = "agt-verify-#{System.unique_integer([:positive])}"
    file = Path.join(base, "a.txt")

    assert {:ok, "created a.txt" <> _} =
             Workspace.write(session, "a.txt", "absent", "one\ntwo\n", %{})

    assert {:ok, text} = Workspace.read(session, "a.txt", 1, nil)

    shown =
      Shown.versions([
        %{"kind" => "assistant"},
        %{
          "kind" => "tool_result",
          "name" => "workspace_read",
          "status" => "ok",
          "seq" => 0,
          "content" => text
        }
      ])

    hash = Skills.sha256("one\ntwo\n")

    assert {:ok, "edited a.txt" <> _} =
             Workspace.edit(session, "a.txt", hash, [[2, 2, "2"]], shown)

    assert File.read!(file) == "one\n2\n"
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
end
