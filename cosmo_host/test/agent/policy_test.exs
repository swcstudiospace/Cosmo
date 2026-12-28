defmodule CosmoHost.Agent.PolicyTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{Effort, Policy}
  alias CosmoHost.Agent.Provider.Prompt

  defp decide(name, args, class \\ "execute"),
    do: Policy.decide(%{id: "c1", name: name, args: args, class: class}, "execute")

  setup do
    previous = Application.fetch_env(:cosmo_host, :agent_policy)

    on_exit(fn ->
      case previous do
        {:ok, rules} -> Application.put_env(:cosmo_host, :agent_policy, rules)
        :error -> Application.delete_env(:cosmo_host, :agent_policy)
      end
    end)
  end

  test "destructive commands are denied" do
    for command <- [
          "rm -rf /",
          "sudo rm -fr /*",
          "cd /tmp && rm -r --no-preserve-root /",
          "find / -delete",
          "rm -rf /*/",
          "rm -rf /tmp/../*",
          "rm -rf /tmp/..",
          "find /tmp/.. -delete",
          "find /srv / -delete",
          "find / -exec rm -rf {} +",
          "find / -type f -execdir /bin/rm {} \\;",
          "mkfs.ext4 /dev/sda1",
          "rm -rf ${IFS}/",
          "rm -rf $IFS/",
          "rm -rf $'/'",
          "rm -rf \\\n/",
          ~s|"mkfs.ext4" /dev/sda1|,
          ":(){ :|: };:",
          "dd if=/dev/zero of=/dev/nvme0n1",
          "echo x > /dev/sda",
          "cp image.img /dev/sda 2>/dev/null",
          "cp image.img /dev/sda -S .bak",
          "cp image.img /dev/sda $EXTRA",
          "cp image.img /dev/sda $(true)",
          "install -m644 image.img /dev/sda",
          ":(){ :|:& };:"
        ] do
      assert {:deny, _} = decide("shell", %{"command" => command}), command
      assert {:deny, _} = decide("job_start", %{"command" => command}), command
    end
  end

  test "ordinary commands are allowed" do
    for command <- [
          "rm -rf /tmp/build",
          "rm -rf _build",
          "rm -rf /tmp/build/../*",
          "find /tmp/ -name '*.log' -delete",
          "ls / ",
          "dd if=a of=b",
          "echo hi > /dev/null",
          "cp /dev/sda /tmp/disk.img",
          "cp /dev/sda $HOME/disk.img"
        ] do
      assert decide("shell", %{"command" => command}) == :allow, command
    end
  end

  test "writes under .git and to .env files are denied, under .github asked" do
    for path <- [".git/config", "a/.git/hooks/x", ".env", "app/.env.local", "a/../.git/x"] do
      assert {:deny, _} = decide("workspace_write", %{"path" => path}, "write"), path
    end

    assert {:ask, _} = decide("workspace_edit", %{"path" => ".github/workflows/ci.yml"}, "write")
    assert decide("workspace_edit", %{"path" => "lib/env.ex"}, "write") == :allow
  end

  test "asking the operator does not verify a change" do
    previous = Application.fetch_env!(:cosmo_host, :agent_verify)
    Application.put_env(:cosmo_host, :agent_verify, true)
    on_exit(fn -> Application.put_env(:cosmo_host, :agent_verify, previous) end)

    result = &%{"kind" => "tool_result", "status" => "ok", "name" => &1}

    context = %{
      kind: "primary",
      turn_records: [result.("workspace_write"), result.("ask_operator")],
      tools: [
        %{name: "workspace_write", class: "write"},
        %{name: "ask_operator", class: "read"}
      ]
    }

    assert {:continue, _note} = CosmoHost.Agent.Guards.Verify.stop(context)
  end

  test "configured rules apply and a malformed list fails closed" do
    Application.put_env(:cosmo_host, :agent_policy, [
      %{tool: :any, arg: "command", match: ~r/curl/, action: :ask, reason: "network"},
      %{tool: "shell", arg: :command, match: ~r/curl .*evil/, action: :deny, reason: "evil"}
    ])

    assert decide("shell", %{"command" => "curl example.org"}) == {:ask, "network"}
    assert decide("shell", %{"command" => "curl evil.example"}) == {:deny, "evil"}

    Application.put_env(:cosmo_host, :agent_policy, [%{tool: "shell"}])
    assert {:deny, _} = decide("shell", %{"command" => "true"})
    assert decide("workspace_read", %{"path" => "a"}, "read") == :allow
  end

  test "effort follows length, lists and words that ask for breadth" do
    assert Effort.classify("what time is it") == :low
    assert Effort.classify("refactor the parser") == :medium
    assert Effort.classify("audit every module") == :high
    assert Effort.classify("1. a\n2. b\n3. c\n4. d\n5. e") == :high
  end

  test "plan mode runs reads and keeps the plan and the operator question" do
    assert CosmoHost.Agent.Policy.runs_in_plan?("read", "workspace_read")
    assert CosmoHost.Agent.Policy.runs_in_plan?("write", "plan_write")
    assert CosmoHost.Agent.Policy.runs_in_plan?("write", "ask_operator")

    tool = %{
      name: "ask_operator",
      class: "write",
      decision: "allow",
      interruptible: false,
      ends_turn: true,
      required: ["question"]
    }

    assert CosmoHost.Agent.Policy.declaration(tool).class == "read"
  end

  test "a planning request is rendered raw and plan mode is told to the model" do
    assert Prompt.render(%{purpose: :planning, system: "S", user: "U"}) == "S\n\nU"

    base = %{session_id: "s", turn: 1, messages: [], tools: [], nudge: false}
    assert Prompt.render(Map.put(base, :mode, "plan")) =~ "MODE: plan"
    refute Prompt.render(Map.put(base, :mode, "execute")) =~ "MODE: plan"
  end
end
