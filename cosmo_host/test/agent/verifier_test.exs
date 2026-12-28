defmodule CosmoHost.Agent.VerifierTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{Frame, Tools, Verifier}

  defp tool(class, decision) do
    %{
      name: "note",
      class: class,
      decision: decision,
      required: ["path"],
      schema: %{"properties" => %{"path" => %{"type" => "string"}, "extra" => %{}}}
    }
  end

  defp facts(approved \\ false), do: %{name: "note", approved: approved, ok: true}
  defp sha(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  test "a descriptor loads and a malformed one is refused" do
    assert %{verdict: :verified} = Verifier.tool_load(tool("read", "allow"))

    assert %{verdict: :failed, reason: "descriptor"} =
             Verifier.tool_load(tool("delete", "allow"))
  end

  test "the gate refuses changed arguments and an unapproved external call" do
    args = %{"path" => "a"}
    call = %{name: "note", approved: false}
    subject = sha(Jason.encode!(args))

    assert %{verdict: :verified, sha256: ^subject} =
             Verifier.tool_gate(tool("read", "allow"), call, args, args)

    assert %{verdict: :failed, reason: "args_changed"} =
             Verifier.tool_gate(tool("read", "allow"), call, %{"path" => "b"}, args)

    assert %{verdict: :failed, reason: "approval"} =
             Verifier.tool_gate(tool("external", "ask"), call, args, args)
  end

  test "a cut result verifies only as the capped prefix with the marker" do
    args = %{"path" => "a"}
    # A two byte character lies across the cut.
    output = "a" <> String.duplicate("é", 40_000)
    delivered = Frame.cap_result(output)
    read = tool("read", "allow")

    assert byte_size(delivered) <= Frame.result_cap()
    assert String.valid?(delivered)

    assert %{verdict: :truncated, reason: "cut"} =
             Verifier.tool_call(read, facts(), args, args, output, delivered)

    assert %{verdict: :failed, reason: "output_changed"} =
             Verifier.tool_call(read, facts(), args, args, output, "a")

    assert %{verdict: :failed, reason: "missing_argument"} =
             Verifier.tool_call(read, facts(), %{}, %{}, "ok", "ok")
  end

  test "an effect that differs from what was meant fails" do
    assert %{verdict: :verified} = Verifier.effect("abc", "abc")
    assert %{verdict: :failed, reason: "effect_mismatch"} = Verifier.effect("abc", "abd")
  end

  test "a skill verifies against its manifest entry and its skill_read result" do
    {:ok, %{"entry" => entry, "content" => file}} = CosmoHost.Skills.read("commands/audit")
    <<first, rest::binary>> = file

    assert %{verdict: :verified} = Verifier.skill_load(entry, file)

    assert %{verdict: :failed, reason: "digest"} =
             Verifier.skill_load(entry, <<Bitwise.bxor(first, 1), rest::binary>>)

    skill_read = Tools.lookup(Tools.default(), "skill_read")
    context = %{session_id: "agt-0000000000000000", turn: 1, principal: "operator"}
    {:ok, output} = skill_read.run.(%{"id" => "commands/audit"}, context)

    assert %{verdict: :verified} = Verifier.skill_call(entry, file, output, output)

    assert %{verdict: :failed, reason: "wrong_skill"} =
             Verifier.skill_call(entry, file, "{}", "{}")
  end

  test "a binary that cannot be started fails closed and keeps the verifier up" do
    previous = Application.fetch_env(:cosmo_host, :agent_verify_binary)

    on_exit(fn ->
      case previous do
        {:ok, path} -> Application.put_env(:cosmo_host, :agent_verify_binary, path)
        :error -> Application.delete_env(:cosmo_host, :agent_verify_binary)
      end
    end)

    pid = Process.whereis(Verifier)

    for path <- ["", "/nonexistent/cosmo_verify_port"] do
      Application.put_env(:cosmo_host, :agent_verify_binary, path)

      assert %{verdict: :failed, reason: "verifier_unavailable"} = Verifier.effect("a", "a")
    end

    assert Process.whereis(Verifier) == pid
  end

  test "a request over the frame limit is not answered" do
    big = String.duplicate("a", 2_200_000)

    assert %{verdict: :failed, reason: "verifier_unavailable"} = Verifier.effect(big, big)
    assert %{verdict: :verified} = Verifier.effect("a", "a")
  end
end
