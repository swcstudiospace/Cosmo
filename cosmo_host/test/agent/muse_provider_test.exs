defmodule CosmoHost.Agent.MuseProviderTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Provider.{Muse, Prompt}

  defmodule FakeSession do
    def submit(prompt, opts) do
      if pid = Application.get_env(:cosmo_host, :fake_muse_observer) do
        send(pid, {:submitted, prompt})
        send(pid, {:key, opts[:idempotency_key]})
      end

      case Application.get_env(:cosmo_host, :fake_muse_submit) do
        nil ->
          {:ok, "dsp-fake"}

        {:block, test} ->
          send(test, {:submitting, self()})

          receive do
            :go -> {:ok, "dsp-fake"}
          end

        {:error, _} = error ->
          error
      end
    end

    def cancel(id, _opts) do
      if pid = Application.get_env(:cosmo_host, :fake_muse_observer),
        do: send(pid, {:cancelled, id})

      :ok
    end

    def fetch(_id) do
      case Application.fetch_env!(:cosmo_host, :fake_muse_mode) do
        :complete -> {:ok, %{"status" => "completed", "result" => %{"text" => "done"}}}
        :fail -> {:ok, %{"status" => "failed"}}
        :raw -> {:ok, %{"status" => "completed", "result" => %{"text" => ~s({"score": 1})}}}
        :hang -> {:ok, %{"status" => "queued"}}
        {:status, status} -> {:ok, %{"status" => status}}
        {:read, reason} -> {:error, reason}
      end
    end

    def fetch_events(_id) do
      if Application.get_env(:cosmo_host, :fake_muse_raise_once) do
        Application.delete_env(:cosmo_host, :fake_muse_raise_once)
        raise "bridge read exploded"
      end

      case Application.get_env(:cosmo_host, :fake_muse_mode) do
        {:status, _} -> [%{"payload" => %{"text" => "from the event"}}]
        _ -> []
      end
    end
  end

  setup do
    unless Process.whereis(CosmoHost.Agent.TaskSupervisor) do
      start_supervised!({Task.Supervisor, name: CosmoHost.Agent.TaskSupervisor})
    end

    Application.put_env(:cosmo_host, :agent_muse_session, FakeSession)
    Application.put_env(:cosmo_host, :agent_muse_poll_ms, 10)

    on_exit(fn ->
      for key <- [
            :agent_muse_session,
            :agent_muse_poll_ms,
            :agent_muse_window_ms,
            :fake_muse_mode,
            :fake_muse_submit,
            :fake_muse_observer
          ] do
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

  test "a request past the node's slots waits and runs when one frees" do
    mode(:hang)
    Application.put_env(:cosmo_host, :fake_muse_observer, self())

    [first | _] =
      for _ <- 1..3 do
        assert {{:started, pid}, _ref} = submit()
        assert_receive {:submitted, _}, 2_000
        pid
      end

    assert {{:started, _fourth}, _ref} = submit()
    refute_receive {:submitted, _}, 100

    send(first, :agent_cancel)
    assert_receive {:submitted, _}, 2_000
  end

  defp observe, do: Application.put_env(:cosmo_host, :fake_muse_observer, self())

  defp refusal(error) do
    Application.put_env(:cosmo_host, :fake_muse_submit, {:error, error})
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, reason}}, 1_000
    reason
  end

  test "the bridge's capital statuses end the wait" do
    mode({:status, "COMPLETED"})
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:ok, %{text: "from the event"}}}, 1_000

    for status <- ["FAILED", "CANCELLED"] do
      mode({:status, status})
      assert {{:started, _pid}, ref} = submit()
      assert_receive {:agent_model, ^ref, {:error, {:dispatch_failed, _, ^status}}}, 1_000
    end
  end

  test "a window timeout cancels the dispatch before the error is delivered" do
    mode(:hang)
    observe()
    Application.put_env(:cosmo_host, :agent_muse_window_ms, 30)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:submitted, _}, 1_000
    assert_receive {:key, _}, 1_000

    assert_receive first when elem(first, 0) in [:cancelled, :agent_model], 1_000
    assert first == {:cancelled, "dsp-fake"}
    assert_receive {:agent_model, ^ref, {:error, :timeout}}, 1_000
  end

  test "an abandoned request cancels its dispatch and frees its slot" do
    mode(:hang)
    observe()
    assert {{:started, pid}, ref} = submit()
    monitor = Process.monitor(pid)
    assert_receive {:submitted, _}, 1_000

    send(pid, :agent_cancel)

    assert_receive {:cancelled, "dsp-fake"}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 1_000
    refute_received {:agent_model, ^ref, _}
  end

  test "a request abandoned during its submit is cancelled once the id is known" do
    mode(:hang)
    observe()
    Application.put_env(:cosmo_host, :fake_muse_submit, {:block, self()})
    assert {{:started, pid}, _ref} = submit()
    assert_receive {:submitting, ^pid}, 1_000

    send(pid, :agent_cancel)
    send(pid, :go)

    assert_receive {:cancelled, "dsp-fake"}, 1_000
  end

  test "a caller that dies has its dispatch cancelled" do
    mode(:hang)
    observe()

    caller =
      spawn(fn ->
        receive do
          :never -> :ok
        end
      end)

    request = %{session_id: "agt-0000000000000000", turn: 1, messages: [], tools: []}
    assert {:started, _pid} = Muse.request(request, caller, make_ref())
    assert_receive {:submitted, _}, 1_000

    Process.exit(caller, :kill)

    assert_receive {:cancelled, "dsp-fake"}, 1_000
  end

  @tag :capture_log
  test "a dispatch the bridge no longer knows, or refuses to show, fails" do
    mode({:read, {:status_http, 404, %{}}})
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, {:http_error, 404}}}, 1_000

    mode({:read, {:status_http, 401, %{}}})
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, {:http_error, 401}}}, 1_000
  end

  test "refusals are told apart: token, hourly bound, Retry-After, conflict" do
    assert refusal({:token_unreadable, "/x"}) == {:submit_failed, :token_unreadable}

    hourly = %{"reason" => "hourly dispatch bound reached"}
    assert {:capacity, %{retry_after_ms: 300_000}} = refusal({:create_failed, 403, hourly})

    after_600 = %{"retry_after" => 600}
    assert {:capacity, %{retry_after_ms: 600_000}} = refusal({:create_failed, 429, after_600})

    assert refusal({:create_failed, 409, %{}}) == {:submit_failed, 409}

    # MuseSpace error shapes through the same seam.
    assert {:capacity, %{retry_after_ms: 300_000}} = refusal({:http, 403, hourly})
    assert {:capacity, %{retry_after_ms: 600_000}} = refusal({:http, 429, after_600})
    assert refusal({:http, 409, %{}}) == {:submit_failed, 409}
    assert refusal({:http, 504, %{"error" => "invoke timeout"}}) == {:submit_failed, 504}
    assert refusal({:transport, :timeout}) == {:submit_failed, :transport}
    assert refusal(:prompt_too_large) == {:invalid_request, %{message: "prompt too large"}}
    assert refusal(:empty_prompt) == {:invalid_request, %{message: "empty prompt"}}
  end

  defp ask(extra) do
    ref = make_ref()

    request =
      Map.merge(
        %{session_id: "agt-0000000000000000", turn: 1, messages: [], tools: [], resumable: true},
        extra
      )

    assert {:started, pid} = Muse.request(request, self(), ref)
    {pid, ref}
  end

  test "a resumable request reports its dispatch and keeps its key when made again" do
    mode(:complete)
    observe()

    {_pid, ref} = ask(%{})
    assert_receive {:agent_dispatch, ^ref, "dsp-fake"}, 1_000
    assert_receive {:key, "idem-muse-" <> _ = key}, 1_000
    assert_receive {:agent_model, ^ref, {:ok, _}}, 1_000

    ask(%{})
    assert_receive {:key, ^key}, 1_000

    ask(%{attempt: 1})
    assert_receive {:key, other}, 1_000
    assert other != key
  end

  test "a request cancelled with its owner is keyed by its incarnation" do
    mode(:complete)
    observe()
    child = %{resumable: false, incarnation: "a"}

    ask(child)
    assert_receive {:key, "idem-muse-" <> _ = key}, 1_000
    ask(child)
    assert_receive {:key, ^key}, 1_000

    ask(%{child | incarnation: "b"})
    assert_receive {:key, other}, 1_000
    assert other != key

    ask(%{resumable: false, purpose: :planning, system: "s", user: "u"})
    assert_receive {:key, nil}, 1_000
  end

  test "a resumed dispatch is waited for, not submitted" do
    mode(:complete)
    observe()

    {_pid, ref} = ask(%{resume_dispatch_id: "dsp-old"})
    assert_receive {:agent_model, ^ref, {:ok, %{text: "done"}}}, 1_000
    refute_received {:submitted, _}
    refute_received {:agent_dispatch, ^ref, _}
  end

  test "a resumed dispatch that failed or is unknown is unavailable" do
    for mode <- [:fail, {:read, {:status_http, 404, %{}}}] do
      mode(mode)
      {_pid, ref} = ask(%{resume_dispatch_id: "dsp-old"})
      assert_receive {:agent_model, ^ref, {:error, :unavailable}}, 1_000
    end
  end

  test "a resumable request whose caller dies leaves its dispatch running" do
    mode(:hang)
    observe()
    caller = spawn(fn -> Process.sleep(:infinity) end)
    request = %{session_id: "agt-0000000000000000", turn: 1, messages: [], resumable: true}

    assert {:started, pid} = Muse.request(request, caller, make_ref())
    monitor = Process.monitor(pid)
    assert_receive {:submitted, _}, 1_000
    Process.exit(caller, :kill)

    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 1_000
    refute_received {:cancelled, _}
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

    test "calls after a preamble are run, not read as prose" do
      reply = "I'll check the file.\n" <> ~s({"text":"","calls":[{"name":"a","args":{}}]})

      assert {:ok, %{stop: "tool_use", calls: [%{name: "a"}]}} = Prompt.parse(reply, 1)
    end

    test "calls after a preamble that opens with a code fence are run" do
      calls = ~s({"text":"","calls":[{"name":"a","args":{}}]})

      for tail <- ["Running it now.\n" <> calls, "```json\n" <> calls <> "\n```"] do
        reply = "```bash\ngit status\n```\n" <> tail
        assert {:ok, %{stop: "tool_use", calls: [%{name: "a"}]}} = Prompt.parse(reply, 1)
      end
    end

    test "prose that ends in some other JSON stays prose" do
      for tail <- [~s({"port": 80}), ~s({"calls": []}), ~s({"calls":[{"name":"a"}],"x":1})] do
        reply = "The config is:\n" <> tail
        assert {:ok, %{stop: "end", text: ^reply, calls: []}} = Prompt.parse(reply, 1)
      end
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
