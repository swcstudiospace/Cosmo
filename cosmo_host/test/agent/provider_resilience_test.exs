defmodule CosmoHost.Agent.ProviderResilienceTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.Agent.Provider
  alias CosmoHost.Agent.Provider.{Failure, Retry, Scripted, Usage}

  defp reply(text, usage \\ nil),
    do: {:ok, %{stop: "end", text: text, calls: [], usage: usage}}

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

  defp open(script, opts \\ []) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      [provider: Scripted, tools: [], journal: Journal.Memory, graph: Graph.Memory]
      |> Keyword.merge(opts)
      |> Agent.open_session()

    :ok = Agent.subscribe(id)
    on_exit(fn -> cleanup(id) end)
    id
  end

  defp cleanup(id) do
    if pid = Agent.whereis(id) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _reason -> :ok
      end
    end

    case Scheduler.list(id) do
      {:ok, schedules} -> Enum.each(schedules, &Scheduler.remove(&1["id"]))
      _other -> :ok
    end
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 3_000
    entry
  end

  defp status(id) do
    {:ok, status} = Agent.status(id)
    status
  end

  defp journal(id) do
    {:ok, records} = Journal.Memory.load(id)
    records
  end

  defp await(fun, tries \\ 300) do
    cond do
      value = fun.() ->
        value

      tries == 0 ->
        flunk("condition never held")

      true ->
        Process.sleep(10)
        await(fun, tries - 1)
    end
  end

  describe "failure taxonomy" do
    test "classifies new provider classes and legacy reasons" do
      cases = [
        {:rate_limit, :rate_limit, :transient, true},
        {{:rate_limit, %{retry_after_ms: 4_000}}, :rate_limit, :transient, true},
        {:quota, :quota, :quota, false},
        {:auth, :auth, :permanent, false},
        {:invalid_request, :invalid_request, :permanent, false},
        {:overloaded, :overloaded, :transient, true},
        {:context_overflow, :context_overflow, :overflow, false},
        {{:context_overflow, "too long"}, :context_overflow, :overflow, false},
        {:stream_drop, :stream_drop, :transient, true},
        {{:capacity, %{message: "busy", retry_after_ms: 1_500}}, :capacity, :transient, true},
        {:timeout, :timeout, :transient, true},
        {:unavailable, :unavailable, :transient, true},
        {{:submit_failed, :transport}, :submit_failed, :transient, true},
        {{:submit_failed, :token_unreadable}, :submit_failed, :transient, true},
        {{:submit_failed, 503}, :overloaded, :transient, true},
        {{:submit_failed, 408}, :timeout, :transient, true},
        {{:submit_failed, 401}, :auth, :permanent, false},
        {{:submit_failed, 400}, :invalid_request, :permanent, false},
        {{:http_error, 429}, :rate_limit, :transient, true},
        {{:dispatch_failed, "dsp-1", "failed"}, :dispatch_failed, :permanent, false},
        {{:dispatch_failed, "dsp-1", "CANCELLED"}, :dispatch_failed, :permanent, false},
        {{:webhook_unconfigured, "missing"}, :webhook_unconfigured, :permanent, false}
      ]

      for {reason, class, kind, retryable?} <- cases do
        failure = Failure.classify(reason)
        assert failure.class == class, "classify(#{inspect(reason)}) => #{inspect(failure)}"
        assert failure.kind == kind
        assert failure.retryable? == retryable?
        assert Failure.retryable?(reason) == retryable?
      end

      refute Failure.retryable?(:boom)
      assert Failure.classify(:boom).kind == :permanent
      refute Failure.retryable?(:context_overflow)
    end

    test "reads retry-after, reset instants and error-code flags" do
      assert %{class: :rate_limit, retry_after_ms: 30_000} =
               Failure.classify(%{"status" => 429, "retry_after" => 30})

      assert %{class: :overloaded, retry_after_ms: 2_500} =
               Failure.classify(%{status: 503, retry_after_ms: 2_500})

      {:ok, reset, _offset} = DateTime.from_iso8601("2026-12-31T12:00:00Z")
      reset_ms = DateTime.to_unix(reset, :millisecond)

      quota = Failure.classify(%{"error_code" => "insufficient_quota", "reset_at" => reset})
      assert quota.class == :quota
      assert quota.kind == :quota
      assert quota.reset_at == reset_ms
      refute quota.retryable?

      assert Failure.reset_at({:quota, %{reset_at: reset_ms}}) == reset_ms

      assert Failure.retry_after_ms({:capacity, %{message: "busy", retry_after_ms: 1_500}}) ==
               1_500

      assert Failure.retry_after_ms(%{"retry_after" => 12}) == 12_000

      assert %{class: :context_overflow} =
               Failure.classify(%{"error" => %{"code" => "context_length_exceeded"}})

      assert %{class: :stream_drop} =
               Failure.classify(%{"error" => "connection reset by peer"})

      assert %{class: :auth} =
               Failure.classify(%{"error" => %{"message" => "invalid api key"}})
    end
  end

  describe "retry policy" do
    test "bounds attempts, backs off exponentially, caps delay and honours Retry-After" do
      assert Retry.delay(0, base_ms: 1_000, max_ms: 60_000, jitter: 0) == 1_000
      assert Retry.delay(1, base_ms: 1_000, max_ms: 60_000, jitter: 0) == 2_000
      assert Retry.delay(2, base_ms: 1_000, max_ms: 60_000, jitter: 0) == 4_000
      assert Retry.delay(8, base_ms: 1_000, max_ms: 60_000, jitter: 0) == 60_000

      assert Retry.delay(0,
               base_ms: 1_000,
               max_ms: 60_000,
               jitter: 0,
               retry_after_ms: 5_000
             ) == 5_000

      assert Retry.delay(3,
               base_ms: 1_000,
               max_ms: 60_000,
               jitter: 0,
               retry_after_ms: 2_000
             ) == 8_000

      assert Retry.within_attempts?(0, max_attempts: 3)
      assert Retry.within_attempts?(2, max_attempts: 3)
      refute Retry.within_attempts?(3, max_attempts: 3)

      assert Retry.plan(2, base_ms: 100, max_ms: 10_000, jitter: 0, max_attempts: 3) ==
               {:retry, 400}

      assert Retry.plan(3, base_ms: 100, max_ms: 10_000, jitter: 0, max_attempts: 3) ==
               :exhausted

      for _ <- 1..40 do
        delay = Retry.delay(0, base_ms: 1_000, max_ms: 1_000, jitter: 0.5)
        assert delay in 500..1_000
      end
    end

    test "routes permanent, overflow, quota and transient reasons" do
      assert {:retry, 5_000} =
               Retry.decide({:rate_limit, %{retry_after_ms: 5_000}}, 0,
                 base_ms: 1_000,
                 max_ms: 60_000,
                 jitter: 0,
                 max_attempts: 3
               )

      assert {:fail, %{class: :rate_limit}} =
               Retry.decide(:rate_limit, 3, base_ms: 1_000, jitter: 0, max_attempts: 3)

      assert {:fail, %{class: :auth}} = Retry.decide(:auth, 0, base_ms: 1_000, jitter: 0)
      assert {:fail, %{class: :invalid_request}} = Retry.decide(:invalid_request, 0)

      assert {:fail, %{class: :webhook_unconfigured}} =
               Retry.decide({:webhook_unconfigured, "missing"}, 0)

      assert {:fail, %{class: :dispatch_failed}} =
               Retry.decide({:dispatch_failed, "dsp-1", "failed"}, 0)

      assert {:compact, %{class: :context_overflow}} =
               Retry.decide({:context_overflow, "too long"}, 0)

      assert {:park, %{class: :quota}} =
               Retry.decide({:quota, %{reset_at: 1_700_000_000_000}}, 0)
    end
  end

  describe "provider refusals" do
    test "captures Retry-After on 429/503 and quota refusals" do
      assert {:capacity, %{retry_after_ms: 2_000, message: _}} =
               Provider.refusal(429, %{"retry_after" => 2})

      assert {:overloaded, %{retry_after_ms: 3_500, message: _}} =
               Provider.refusal(503, %{"retry_after_ms" => 3_500})

      assert {:overloaded, %{retry_after_ms: 4_000, message: _}} =
               Provider.refusal(503, %{"retry_after" => "4"})

      assert {:submit_failed, 503} = Provider.refusal(503, %{})

      assert {:quota, %{message: _}} = Provider.refusal(402, %{"error" => "quota exceeded"})

      assert {:quota, %{reset_at: "2026-12-31T00:00:00Z"}} =
               Provider.refusal(429, %{
                 "error_code" => "QUOTA_EXCEEDED",
                 "reset_at" => "2026-12-31T00:00:00Z"
               })
    end
  end

  describe "session retries" do
    test "retries transient failures and honours Retry-After" do
      put_env(:agent_retry_base_ms, 10)
      put_env(:agent_retry_max_ms, 20)
      put_env(:agent_retry_jitter, 0)
      put_env(:agent_retry_max_attempts, 3)
      put_env(:agent_outage_max_ms, 5_000)

      id =
        open([
          {:error, {:rate_limit, %{retry_after_ms: 40}}},
          {:error, :stream_drop},
          reply("back")
        ])

      started = System.monotonic_time(:millisecond)
      {:ok, _input} = Agent.submit(id, "go")

      assert %{"completed" => true} = turn_end(id)
      elapsed = System.monotonic_time(:millisecond) - started

      assert elapsed >= 40
      assert Enum.map(Scripted.requests(), & &1.attempt) == [0, 1, 2]
    end

    test "stops retrying transient failures at the attempt bound" do
      put_env(:agent_retry_base_ms, 5)
      put_env(:agent_retry_max_ms, 5)
      put_env(:agent_retry_jitter, 0)
      put_env(:agent_retry_max_attempts, 1)
      put_env(:agent_outage_max_ms, 5_000)

      id = open([{:error, :rate_limit}, {:error, :rate_limit}, reply("never")])
      {:ok, _input} = Agent.submit(id, "go")

      assert %{"reason" => "provider_failed"} = turn_end(id)
      assert length(Scripted.requests()) == 2
    end

    test "does not retry a permanent auth failure" do
      put_env(:agent_retry_base_ms, 5)
      put_env(:agent_retry_max_ms, 5)
      put_env(:agent_retry_jitter, 0)

      id = open([{:error, {:auth, "invalid key"}}, reply("never")])
      {:ok, _input} = Agent.submit(id, "go")

      assert %{"reason" => "provider_failed"} = turn_end(id)
      assert length(Scripted.requests()) == 1
    end

    test "does not retry permanent invalid_request or webhook_unconfigured failures" do
      put_env(:agent_retry_base_ms, 5)
      put_env(:agent_retry_max_ms, 5)
      put_env(:agent_retry_jitter, 0)

      id =
        open([
          {:error, {:invalid_request, "bad request"}},
          {:error, {:webhook_unconfigured, "missing webhook"}},
          reply("never")
        ])

      {:ok, _input} = Agent.submit(id, "go")
      assert %{"reason" => "provider_failed"} = turn_end(id)
      assert length(Scripted.requests()) == 1

      {:ok, _input} = Agent.submit(id, "again")
      assert %{"reason" => "provider_failed"} = turn_end(id)
      assert length(Scripted.requests()) == 2
    end
  end

  describe "quota park" do
    test "parks durably and the scheduled wake resumes the turn once" do
      reset_at = DateTime.add(DateTime.utc_now(), 500, :millisecond)
      reset_ms = DateTime.to_unix(reset_at, :millisecond)

      id =
        open([
          {:error, {:quota, %{reset_at: reset_ms, message: "quota exceeded"}}},
          reply("resumed")
        ])

      {:ok, _input} = Agent.submit(id, "go")
      assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)

      records = journal(id)
      parks = Enum.filter(records, &(&1["kind"] == "quota_park"))
      assert [park] = parks
      assert park["turn"] == 1
      assert park["reason"] =~ "quota"

      {:ok, park_at, _offset} = DateTime.from_iso8601(park["reset_at"])
      assert DateTime.to_unix(park_at, :millisecond) == reset_ms

      assert Enum.count(records, &(&1["kind"] == "quota_resume")) == 1
      assert length(Scripted.requests()) == 2

      wakes =
        await(fn ->
          {:ok, schedules} = Scheduler.list(id)

          case Enum.filter(schedules, &(&1["wake"] == true and &1["tag"] == "quota_park")) do
            [%{"state" => "done"} = wake] -> [wake]
            _other -> nil
          end
        end)

      assert [%{"occurrences" => [%{"result" => "woke"}]}] = wakes
      assert status(id)["quota_park"] == nil
    end

    test "uses a bounded default wake when the provider gives no reset" do
      put_env(:agent_quota_default_park_ms, 80)

      id =
        open([
          {:error, {:quota, %{message: "out of quota"}}},
          reply("after default")
        ])

      {:ok, _input} = Agent.submit(id, "go")
      assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)

      records = journal(id)

      assert [%{"reset_at" => reset_at, "reason" => reason}] =
               Enum.filter(records, &(&1["kind"] == "quota_park"))

      assert is_binary(reset_at)
      assert reason =~ "quota"
      assert Enum.count(records, &(&1["kind"] == "quota_resume")) == 1
      assert length(Scripted.requests()) == 2
    end

    test "is journal- and scheduler-idempotent across restarts" do
      reset_at = DateTime.add(DateTime.utc_now(), 60_000, :millisecond)
      reset_ms = DateTime.to_unix(reset_at, :millisecond)

      id = open([{:error, {:quota, %{reset_at: reset_ms, message: "quota exceeded"}}}])
      {:ok, _input} = Agent.submit(id, "go")

      await(fn ->
        live = status(id)
        live["state"] == "held" and live["quota_park"] != nil
      end)

      assert Enum.count(journal(id), &(&1["kind"] == "quota_park")) == 1

      {:ok, schedules} = Scheduler.list(id)
      [first_wake] = Enum.filter(schedules, &(&1["wake"] == true and &1["tag"] == "quota_park"))
      assert first_wake["state"] == "active"

      # Asking again for the same wake reuses it instead of adding another.
      {:ok, again} = Scheduler.wake(id, reset_ms, tag: "quota_park")
      assert again["id"] == first_wake["id"]

      pid = Agent.whereis(id)
      :ok = DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)

      {:ok, _pid} =
        Agent.revive(id,
          provider: Scripted,
          tools: [],
          journal: Journal.Memory,
          graph: Graph.Memory
        )

      await(fn ->
        live = status(id)
        live["state"] == "held" and live["quota_park"] != nil
      end)

      records = journal(id)
      assert Enum.count(records, &(&1["kind"] == "quota_park")) == 1
      assert Enum.filter(records, &(&1["kind"] == "quota_resume")) == []

      {:ok, schedules} = Scheduler.list(id)
      wakes = Enum.filter(schedules, &(&1["wake"] == true and &1["tag"] == "quota_park"))
      assert [wake] = wakes
      assert wake["id"] == first_wake["id"]
      assert wake["state"] == "active"
    end
  end

  describe "usage accounting" do
    test "normalises provider aliases and preserves cost" do
      raw = %{
        "prompt_tokens" => 100,
        "completion_tokens" => 20,
        "cacheReadInputTokens" => 40,
        "cache_creation_input_tokens" => 10,
        "completion_tokens_details" => %{"reasoning_tokens" => 5},
        "costUsd" => 0.012
      }

      normalized = Usage.normalize(raw)
      assert normalized["input"] == 100
      assert normalized["output"] == 20
      assert normalized["cache_read_tokens"] == 40
      assert normalized["cache_write_tokens"] == 10
      assert normalized["reasoning_tokens"] == 5
      assert_in_delta normalized["cost_usd"], 0.012, 0.000_001

      summed = Usage.add(normalized, %{"input" => 5, "cost_usd" => 0.008})
      assert summed["input"] == 105
      assert_in_delta summed["cost_usd"], 0.02, 0.000_001

      record =
        Provider.usage_record(
          %{
            usage: %{
              input_tokens: 10,
              output_tokens: 2,
              cache_read_tokens: 3,
              reasoning_tokens: 1,
              cost_usd: 0.4
            }
          },
          1_000,
          100
        )

      assert record["estimated"] == false
      assert record["cache_read_tokens"] == 3
      assert record["reasoning_tokens"] == 1
      assert record["cost_usd"] == 0.4

      estimated = Provider.usage_record(%{}, 400, 80)
      assert estimated["estimated"] == true
      assert estimated["input"] == 100
      assert estimated["output"] == 20
    end

    test "session status aggregates cache, reasoning and cost by model" do
      usage1 = %{
        input_tokens: 10,
        output_tokens: 5,
        cache_read_tokens: 7,
        cache_write_tokens: 3,
        reasoning_tokens: 2,
        cost_usd: 0.25
      }

      usage2 = %{
        "input_tokens" => 4,
        "output_tokens" => 1,
        "cache_read_tokens" => 2,
        "cache_write_tokens" => 1,
        "reasoning_tokens" => 1,
        "cost_usd" => 0.5
      }

      id = open([reply("one", usage1), reply("two", usage2)], model: "model-a")

      {:ok, _input} = Agent.submit(id, "first")
      assert %{"completed" => true} = turn_end(id)
      {:ok, _input} = Agent.submit(id, "second")
      assert %{"completed" => true} = turn_end(id)

      usage = status(id)["usage"]

      assert %{
               "input" => 14,
               "output" => 6,
               "cache_read_tokens" => 9,
               "cache_write_tokens" => 4,
               "reasoning_tokens" => 3,
               "cost_usd" => 0.75
             } = usage["session"]

      assert %{
               "input" => 14,
               "output" => 6,
               "cache_read_tokens" => 9,
               "cache_write_tokens" => 4,
               "reasoning_tokens" => 3,
               "cost_usd" => 0.75
             } = usage["models"]["model-a"]

      assert %{
               "input" => 4,
               "output" => 1,
               "cache_read_tokens" => 2,
               "cache_write_tokens" => 1,
               "reasoning_tokens" => 1,
               "cost_usd" => 0.5
             } = usage["turn"]

      :ok = GenServer.stop(Agent.whereis(id))
      stopped = status(id)
      assert stopped["usage"]["models"]["model-a"]["cache_read_tokens"] == 9
    end
  end
end
