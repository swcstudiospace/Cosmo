defmodule CosmoHost.Agent.MuseProviderTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Provider.{Muse, Prompt}

  defmodule FakeSession do
    def submit(prompt, _opts) do
      if pid = Application.get_env(:cosmo_host, :fake_muse_observer),
        do: send(pid, {:submitted, prompt})

      {:ok, "dsp-fake"}
    end

    def fetch(_id) do
      case Application.fetch_env!(:cosmo_host, :fake_muse_mode) do
        :complete -> {:ok, %{"status" => "completed", "result" => %{"text" => "done"}}}
        :fail -> {:ok, %{"status" => "failed"}}
        :raw -> {:ok, %{"status" => "completed", "result" => %{"text" => ~s({"score": 1})}}}
        :hang -> {:ok, %{"status" => "queued"}}
      end
    end

    def fetch_events(_id) do
      if Application.get_env(:cosmo_host, :fake_muse_raise_once) do
        Application.delete_env(:cosmo_host, :fake_muse_raise_once)
        raise "bridge read exploded"
      end

      []
    end
  end

  setup do
    unless Process.whereis(CosmoHost.Agent.TaskSupervisor) do
      start_supervised!({Task.Supervisor, name: CosmoHost.Agent.TaskSupervisor})
    end

    Application.put_env(:cosmo_host, :agent_muse_session, FakeSession)
    Application.put_env(:cosmo_host, :agent_muse_poll_ms, 10)

    on_exit(fn ->
      for key <- [:agent_muse_session, :agent_muse_poll_ms, :fake_muse_mode] do
        Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  defp mode(mode), do: Application.put_env(:cosmo_host, :fake_muse_mode, mode)

  defp submit do
    ref = make_ref()

    request = %{
      session_id: "agt-0000000000000000",
      turn: 1,
      messages: [%{role: "user", content: "hi"}],
      tools: [],
      nudge: false
    }

    {Muse.request(request, self(), ref), ref}
  end

  test "a completed dispatch delivers its text once" do
    mode(:complete)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:ok, %{stop: "end", text: "done", calls: []}}}, 1_000
    refute_receive {:agent_model, ^ref, _}, 50
  end

  test "a raised bridge read is retried on the next tick, not a crash" do
    mode(:complete)
    Application.put_env(:cosmo_host, :fake_muse_raise_once, true)
    on_exit(fn -> Application.delete_env(:cosmo_host, :fake_muse_raise_once) end)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:ok, %{stop: "end", text: "done", calls: []}}}, 2_000
  end

  test "a planning request is sent and answered raw" do
    mode(:raw)
    Application.put_env(:cosmo_host, :fake_muse_observer, self())
    on_exit(fn -> Application.delete_env(:cosmo_host, :fake_muse_observer) end)
    ref = make_ref()

    request = %{
      purpose: :planning,
      system: "plan system",
      user: "plan user",
      session_id: "agt-0000000000000000",
      turn: 1,
      messages: [],
      tools: [],
      nudge: false
    }

    assert {:started, _pid} = Muse.request(request, self(), ref)
    assert_receive {:submitted, "plan system\n\nplan user"}, 1_000
    assert_receive {:agent_model, ^ref, {:ok, %{text: ~s({"score": 1}), calls: []}}}, 1_000
  end

  test "a failed dispatch is an error" do
    mode(:fail)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, {:dispatch_failed, "dsp-fake", "failed"}}}, 1_000
  end

  test "a fourth request in flight is refused as capacity" do
    mode(:hang)
    accepted = for _ <- 1..3, do: submit()
    assert Enum.all?(accepted, &match?({{:started, _}, _}, &1))
    assert {{:error, {:capacity, _}}, _} = submit()

    mode(:complete)

    for {{:started, _pid}, ref} <- accepted do
      assert_receive {:agent_model, ^ref, {:ok, _}}, 1_000
    end
  end

  describe "Prompt.render/1" do
    test "stays within the byte cap and keeps the latest input" do
      filler = String.duplicate("é", 2_000)
      old = for i <- 1..500, do: %{role: "user", content: "old #{i} #{filler}"}
      latest = %{role: "user", content: "LATEST-INPUT"}

      results =
        for i <- 1..100 do
          %{role: "tool", call_id: "c#{i}", name: "t", ok: true, content: filler}
        end

      prompt = Prompt.render(%{messages: old ++ [latest | results], tools: [], nudge: true})

      assert byte_size(prompt) <= Prompt.max_bytes()
      assert String.valid?(prompt)
      assert prompt =~ "LATEST-INPUT"
      assert prompt =~ "omitted"
      refute prompt =~ "old 1 é"
    end
  end

  describe "Prompt.parse/2" do
    test "reads bare and fenced JSON and numbers the calls" do
      json = ~s({"text":"t","calls":[{"name":"a","args":{"x":1}},{"name":"b"}]})

      for reply <- [json, "```json\n" <> json <> "\n```"] do
        assert {:ok, %{stop: "tool_use", text: "t", calls: calls}} = Prompt.parse(reply, 3)

        assert [
                 %{id: "c3-1", name: "a", args: %{"x" => 1}},
                 %{id: "c3-2", name: "b", args: %{}}
               ] = calls
      end
    end

    test "plain prose is a final answer" do
      assert {:ok, %{stop: "end", text: "All done.", calls: []}} = Prompt.parse("All done.", 1)
    end

    test "broken or mistyped JSON is refused" do
      for reply <- [
            ~s({"text": ),
            ~s({"calls": "a"}),
            ~s({"calls": [{"name": 1}]}),
            ~s({"text": 5}),
            "```json\n{\"text\": "
          ] do
        assert Prompt.parse(reply, 1) == {:error, :unparseable_reply}
      end
    end
  end
end
