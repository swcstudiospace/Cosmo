defmodule CosmoHost.Agent.PromptCacheTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias CosmoHost.Agent.Memory
  alias CosmoHost.Agent.Provider.{ModelRules, Prompt}
  alias CosmoHost.Agent.Tools

  setup do
    unless GenServer.whereis(Memory), do: start_supervised!(Memory)
    :sys.replace_state(Memory, fn _ -> %{} end)

    previous_path = System.get_env("COSMO_MODEL_RULES")
    previous_rules = Application.get_env(:cosmo_host, :agent_model_rules)
    System.delete_env("COSMO_MODEL_RULES")
    Application.delete_env(:cosmo_host, :agent_model_rules)

    on_exit(fn ->
      if pid = GenServer.whereis(Memory), do: :sys.replace_state(pid, fn _ -> %{} end)

      case previous_path do
        nil -> System.delete_env("COSMO_MODEL_RULES")
        path -> System.put_env("COSMO_MODEL_RULES", path)
      end

      case previous_rules do
        nil -> Application.delete_env(:cosmo_host, :agent_model_rules)
        rules -> Application.put_env(:cosmo_host, :agent_model_rules, rules)
      end
    end)

    :ok
  end

  defp tool(name, description \\ nil) do
    %{
      name: name,
      description: description || "the #{name} tool",
      schema: %{"type" => "object", "properties" => %{}}
    }
  end

  defp full_tool(name, aliases, description \\ nil) do
    %{
      name: name,
      class: "read",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: description || "the #{name} tool",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      aliases: aliases,
      run: fn _args, _ctx -> {:ok, "ok"} end
    }
  end

  defp request(overrides \\ %{}) do
    Map.merge(
      %{
        session_id: "agt-cache-test",
        turn: 1,
        messages: [%{role: "user", content: "hello"}],
        tools: [],
        mode: "execute",
        memory_snapshot: ""
      },
      overrides
    )
  end

  test "sections have contiguous byte offsets that cover the rendered prompt" do
    req =
      request(%{
        tools: [tool("echo")],
        messages: [
          %{role: "user", content: "hi"},
          %{role: "assistant", content: "yo", calls: []}
        ]
      })

    sections = Prompt.sections(req)

    assert hd(sections).offset == 0

    for [a, b] <- Enum.chunk_every(sections, 2, 1, :discard) do
      assert b.offset == a.offset + a.length
    end

    total = sections |> Enum.map(& &1.text) |> IO.iodata_to_binary() |> byte_size()
    last = List.last(sections)
    assert last.offset + last.length == total
    assert total == byte_size(Prompt.render(req))

    assert Enum.map(sections, & &1.kind) ==
             [
               :system,
               :soul,
               :mode,
               :model_rule,
               :tools,
               :memory,
               :contract,
               :transcript,
               :nudge,
               :correction
             ]

    planning = %{purpose: :planning, system: "S", user: "U"}
    planning_sections = Prompt.sections(planning)
    assert Prompt.render(planning) == "S\n\nU"
    assert List.last(planning_sections).offset + List.last(planning_sections).length == 4
    assert Prompt.prefix_len(planning) == 0
  end

  test "the stable prefix is byte-identical across transcripts and memory snapshots" do
    req1 =
      request(%{
        tools: [tool("echo")],
        messages: [%{role: "user", content: "first question"}],
        memory_snapshot: "USER (about the operator)\nfirst note"
      })

    req2 =
      request(%{
        tools: [tool("echo")],
        messages: [
          %{role: "user", content: "second question"},
          %{role: "tool", call_id: "c1", name: "echo", ok: true, content: "tool output"}
        ],
        memory_snapshot: "USER (about the operator)\nsecond note"
      })

    prefix1 = Prompt.prefix_len(req1)
    prefix2 = Prompt.prefix_len(req2)
    assert prefix1 == prefix2 and prefix1 > 0

    rendered1 = Prompt.render(req1)
    rendered2 = Prompt.render(req2)
    prefix_text = binary_part(rendered1, 0, prefix1)
    assert prefix_text == binary_part(rendered2, 0, prefix2)
    refute prefix_text =~ "first question"

    sections1 = Prompt.sections(req1)

    assert Enum.all?(sections1, fn section ->
             not section.stable or section.offset + section.length <= prefix1
           end)

    dynamic = Enum.filter(sections1, &(not &1.stable))
    assert dynamic != []
    assert Enum.all?(dynamic, &(&1.offset >= prefix1))

    memory_section = Enum.find(sections1, &(&1.kind == :memory))
    transcript_section = Enum.find(sections1, &(&1.kind == :transcript))
    contract_section = Enum.find(sections1, &(&1.kind == :contract))
    assert memory_section.offset >= prefix1
    assert transcript_section.offset > prefix1
    assert contract_section.offset >= prefix1
    assert memory_section.digest == Memory.digest("USER (about the operator)\nfirst note")

    [_, tag1] = Regex.run(~r/carrying (#[0-9a-f]{16})/, rendered1)
    [_, tag2] = Regex.run(~r/carrying (#[0-9a-f]{16})/, Prompt.render(req2))
    refute tag1 == tag2
    refute prefix_text =~ tag1
    {tag_at, _} = :binary.match(rendered1, tag1)
    assert tag_at >= prefix1

    meta1 = Prompt.metadata(req1)
    meta2 = Prompt.metadata(req2)
    assert meta1.prefix_bytes == prefix1
    assert meta1.cache_prefix_bytes == prefix1
    assert meta1.prefix_bytes == meta2.prefix_bytes
    assert meta1.prompt_cache_key == meta2.prompt_cache_key
    assert meta1.memory_snapshot_digest == Memory.digest("USER (about the operator)\nfirst note")
    assert Prompt.cache_metadata(req1).prompt_cache_key == meta1.prompt_cache_key

    assert Prompt.metadata(%{purpose: :planning, system: "S", user: "U"}).prompt_cache_key == nil
  end

  test "per-tool aliases and model rules render names and placeholders" do
    shell = full_tool("shell", ["exec"], "Use {{name}} to run a command.")
    req = request(%{tools: [shell]})
    prompt = Prompt.render(req)
    assert prompt =~ "- exec: Use exec to run a command."
    refute prompt =~ "- shell:"
    assert Tools.lookup([shell], "exec") == shell
    assert Tools.lookup([shell], "shell") == shell
    assert {:ok, [^shell]} = Tools.validate([shell])

    bad = Map.put(shell, :aliases, [""])
    assert {:error, {:invalid_tool, ^bad}} = Tools.validate([bad])
    other = full_tool("other", ["exec"])
    assert {:error, :duplicate_tool_name} = Tools.validate([shell, other])

    Application.put_env(:cosmo_host, :agent_model_rules, %{
      "gpt-*" => %{
        "prompt" => "GPT RULE: call {{tool:shell}} to run commands",
        "tool_aliases" => %{"shell" => "run_sh"}
      },
      "exact-model" => %{"prompt" => "EXACT RULE"}
    })

    assert {:ok, %{pattern: "gpt-*", prompt: prompt_text, tool_aliases: %{"shell" => "run_sh"}}} =
             ModelRules.resolve("gpt-5")

    assert prompt_text =~ "GPT RULE"
    assert {:ok, %{pattern: "exact-model"}} = ModelRules.resolve("exact-model")
    assert {:ok, nil} = ModelRules.resolve("other-model")

    req = request(%{tools: [shell], model: "gpt-5"})
    model_prompt = Prompt.render(req)
    assert model_prompt =~ "\n\nGPT RULE: call run_sh to run commands"
    assert model_prompt =~ "- run_sh: Use run_sh to run a command."
    refute model_prompt =~ "- exec:"
    assert binary_part(model_prompt, 0, Prompt.prefix_len(req)) =~ "GPT RULE: call run_sh"

    meta = Prompt.metadata(req)
    assert meta.model_rule == "gpt-*"
    assert meta.model_rule_error == nil

    aliased = Tools.apply_aliases([full_tool("shell", ["exec"])], %{"shell" => "run_sh"})
    [aliased_shell] = aliased
    assert aliased_shell.aliases == ["run_sh", "exec"]
    assert Tools.lookup(aliased, "run_sh") == aliased_shell
  end

  test "invalid model rules fail closed with a logged diagnostic" do
    Application.put_env(:cosmo_host, :agent_model_rules, %{
      "m" => %{"prompt" => 42, "tool_aliases" => %{"shell" => "run_sh"}}
    })

    log =
      capture_log(fn ->
        assert {:error, diagnostic} = ModelRules.resolve("m")
        assert diagnostic =~ "non-text prompt"
      end)

    assert log =~ "fail closed"
    assert log =~ "non-text prompt"

    req = request(%{model: "m", tools: [tool("shell")]})

    prompt_log =
      capture_log(fn ->
        prompt = Prompt.render(req)
        refute prompt =~ "run_sh"
        meta = Prompt.metadata(req)
        assert meta.model_rule == nil
        assert meta.model_rule_error =~ "non-text prompt"
      end)

    assert prompt_log =~ "fail closed"

    Application.delete_env(:cosmo_host, :agent_model_rules)

    path =
      Path.join(System.tmp_dir!(), "cosmo_model_rules_#{System.unique_integer([:positive])}.json")

    on_exit(fn -> File.rm(path) end)
    File.write!(path, "{not json")
    System.put_env("COSMO_MODEL_RULES", path)

    file_log =
      capture_log(fn ->
        assert {:error, diagnostic} = ModelRules.resolve("m")
        assert diagnostic =~ "not valid JSON"
      end)

    assert file_log =~ "fail closed"

    System.put_env("COSMO_MODEL_RULES", path <> ".missing")

    missing_log =
      capture_log(fn ->
        assert {:error, diagnostic} = ModelRules.resolve("m")
        assert diagnostic =~ "could not be read"
      end)

    assert missing_log =~ "fail closed"

    File.write!(path, Jason.encode!(%{"file-model" => %{"prompt" => "FROM FILE"}}))
    System.put_env("COSMO_MODEL_RULES", path)
    assert {:ok, %{prompt: "FROM FILE"}} = ModelRules.resolve("file-model")
  end
end
