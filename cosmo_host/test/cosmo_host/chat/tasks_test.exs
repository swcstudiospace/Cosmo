defmodule CosmoHost.Chat.TasksTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Chat.Tasks

  setup do
    base =
      Path.join(System.tmp_dir!(), "cosmo-chat-tasks-#{System.unique_integer([:positive])}")

    File.mkdir_p!(base)
    token_path = Path.join(base, "bridge-token")
    File.write!(token_path, "test-token\n")

    previous = %{
      token: Application.fetch_env(:cosmo_host, :muse_space_token_path),
      url: Application.fetch_env(:cosmo_host, :muse_space_url),
      transport: Application.fetch_env(:cosmo_host, :muse_space_transport)
    }

    Application.put_env(:cosmo_host, :muse_space_token_path, token_path)
    Application.put_env(:cosmo_host, :muse_space_url, "http://127.0.0.1:3458")
    Application.delete_env(:cosmo_host, :muse_space_transport)

    on_exit(fn ->
      restore_env(:muse_space_token_path, previous.token)
      restore_env(:muse_space_url, previous.url)
      restore_env(:muse_space_transport, previous.transport)
      File.rm_rf!(base)
    end)

    %{token_path: token_path}
  end

  defp restore_env(key, previous) do
    case previous do
      {:ok, value} -> Application.put_env(:cosmo_host, key, value)
      :error -> Application.delete_env(:cosmo_host, key)
    end
  end

  defp stub_transport(fun) do
    previous = Application.fetch_env(:cosmo_host, :muse_space_transport)
    Application.put_env(:cosmo_host, :muse_space_transport, fun)

    on_exit(fn ->
      restore_env(:muse_space_transport, previous)
    end)
  end

  defp decode_body(body) when is_binary(body), do: Jason.decode!(body)

  defp decode_body(body) when is_list(body),
    do: body |> IO.iodata_to_binary() |> Jason.decode!()

  defp decode_body(%{} = body), do: body

  # ------------------------------------------------------------------
  # Ledger-disabled reads

  test "ledger-backed reads report the ledger disabled in the test environment" do
    refute Tasks.available?()
    assert Tasks.seats() == ["ember", "wonder", "haiku", "spark"]

    assert {:error, :ledger_disabled} = Tasks.list()
    assert {:error, :ledger_disabled} = Tasks.list(limit: 10)
    assert {:error, :ledger_disabled} = Tasks.get("dsp-abc123")
    assert {:error, :ledger_disabled} = Tasks.continuum("agent-agt-1")
    assert {:error, :ledger_disabled} = Tasks.chat_continuum("agt-1")
  end

  # ------------------------------------------------------------------
  # Originate validation

  test "originate validates the seat and prompt" do
    assert {:error, :invalid_seat} = Tasks.originate("nope", "Do work")
    assert {:error, :invalid_seat} = Tasks.originate(nil, "Do work")
    assert {:error, :empty_task} = Tasks.originate("ember", "")
    assert {:error, :empty_task} = Tasks.originate("ember", "   \n  ")
    assert {:error, :empty_task} = Tasks.originate("ember", nil)
  end

  # ------------------------------------------------------------------
  # Originate through the Muse Space provider

  test "originate dispatches through MuseSpace and returns a receipt", %{token_path: token_path} do
    assert File.exists?(token_path)
    test_pid = self()

    stub_transport(fn method, url, token, body, timeout_ms ->
      send(test_pid, {:transport, method, url, token, decode_body(body), timeout_ms})

      {:ok, 200,
       %{
         "ok" => true,
         "dispatch_id" => "dsp-abc123",
         "events" => [
           %{
             "seq" => 1,
             "class" => "job.stage",
             "author" => "bridge",
             "payload" => %{"status" => "QUEUED", "stage" => "queued"},
             "ts" => "2026-12-30T10:00:00+11:00"
           }
         ],
         "terminal_status" => nil
       }}
    end)

    assert {:ok, receipt} = Tasks.originate("ember", "Fix the parser\nsecond line")

    assert receipt["dispatch_id"] == "dsp-abc123"
    assert receipt["status"] == "QUEUED"
    assert is_list(receipt["events"])

    assert_receive {:transport, method, url, token, body, _timeout_ms}
    assert method in [:post, "POST", "post"]
    assert String.ends_with?(url, "/bridge/dispatch")
    assert token == "test-token"
    assert body["prompt"] == "Fix the parser\nsecond line"
    assert body["tier"] == "ember"
    assert body["title"] == "Fix the parser"

    assert is_binary(body["idempotency_key"])
    assert String.starts_with?(body["idempotency_key"], "cosmo-chat-")
  end

  test "originate prefers terminal_status and passes caller options" do
    test_pid = self()

    stub_transport(fn _method, _url, _token, body, _timeout_ms ->
      send(test_pid, {:body, decode_body(body)})

      {:ok, 200,
       %{
         "dispatch_id" => "dsp-abc123",
         "events" => [],
         "terminal_status" => "COMPLETED"
       }}
    end)

    assert {:ok, receipt} =
             Tasks.originate("spark", "Do work",
               idempotency_key: "idem-1",
               correlation_id: "corr-1",
               title: "Custom",
               reason: "why"
             )

    assert receipt["dispatch_id"] == "dsp-abc123"
    assert receipt["status"] == "COMPLETED"
    assert receipt["events"] == []

    assert_receive {:body, body}
    assert body["tier"] == "spark"
    assert body["prompt"] == "Do work"
    assert body["idempotency_key"] == "idem-1"
    assert body["correlation_id"] == "corr-1"
    assert body["title"] == "Custom"
    assert body["reason"] == "why"
  end

  test "originate relays transport errors" do
    stub_transport(fn _method, _url, _token, _body, _timeout_ms -> {:error, :econnrefused} end)

    assert {:error, _} = Tasks.originate("haiku", "Do work")
  end

  # ------------------------------------------------------------------
  # Pure helpers

  test "map_dispatch maps the select row and flags in-flight work" do
    row = [
      "dsp-abc123",
      "Fix the parser",
      "RUNNING",
      "running",
      "seat-a",
      "ember",
      "operator",
      "2026-12-30T10:00:00+11:00",
      "2026-12-30T10:00:05+11:00",
      nil,
      nil
    ]

    assert Tasks.map_dispatch(row) == %{
             "id" => "dsp-abc123",
             "title" => "Fix the parser",
             "status" => "RUNNING",
             "stage" => "running",
             "seat" => "ember",
             "claimed_by" => "seat-a",
             "caller" => "operator",
             "created_at" => "2026-12-30T10:00:00+11:00",
             "updated_at" => "2026-12-30T10:00:05+11:00",
             "completed_at" => "",
             "summary" => "",
             "in_flight" => true
           }

    done = [
      "dsp-abc124",
      nil,
      "COMPLETED",
      "done",
      nil,
      "spark",
      "operator",
      "2026-12-30T10:00:00+11:00",
      "2026-12-30T10:00:05+11:00",
      "2026-12-30T10:01:00+11:00",
      "all done"
    ]

    mapped = Tasks.map_dispatch(done)
    refute mapped["in_flight"]
    assert mapped["title"] == ""
    assert mapped["claimed_by"] == ""
    assert mapped["completed_at"] == "2026-12-30T10:01:00+11:00"
  end

  test "summarize_event shapes each event class into one line" do
    assert Tasks.summarize_event("job.stage", %{"status" => "QUEUED", "stage" => "queued"}) ==
             "QUEUED (queued)"

    assert Tasks.summarize_event("job.stage", %{
             "status" => "WAITING_HITL",
             "stage" => "hitl"
           }) == "WAITING_HITL (hitl)"

    assert Tasks.summarize_event("dispatch.intent", %{"prompt" => "Fix the parser\nsecond line"}) ==
             "Fix the parser"

    long = String.duplicate("a", 150)

    assert Tasks.summarize_event("dispatch.intent", %{"prompt" => long}) ==
             String.duplicate("a", 100)

    assert Tasks.summarize_event("tool_call", %{"tool" => "bash", "phase" => "start"}) ==
             "bash start"

    assert Tasks.summarize_event("tool_call", %{
             "tool" => "bash",
             "phase" => "end",
             "exit_code" => 0
           }) == "bash end exit 0"

    assert Tasks.summarize_event("dispatch.stats", %{
             "tool_calls" => 3,
             "duration_s" => 12
           }) == "3 tool calls, 12s"

    assert Tasks.summarize_event("seat.claimed", %{"seat_id" => "s1"}) == "seat.claimed"
    assert Tasks.summarize_event("session.event", %{"text" => "note"}) == "session.event"
  end

  test "transitions_from_events walks job.stage events in seq order" do
    events = [
      %{
        "seq" => "2",
        "class" => "job.stage",
        "at" => "t2",
        "payload" => %{"status" => "CLAIMED", "stage" => "claimed"}
      },
      %{
        "seq" => 1,
        "class" => "job.stage",
        "at" => "t1",
        "payload" => %{"status" => "QUEUED", "stage" => "queued"}
      },
      %{
        "seq" => 3,
        "class" => "dispatch.intent",
        "at" => "t3",
        "payload" => %{"prompt" => "hi"}
      },
      %{
        "seq" => 4,
        "class" => "job.stage",
        "at" => "t4",
        "payload" => %{"status" => "RUNNING", "stage" => "running"}
      },
      %{
        "seq" => 5,
        "class" => "job.stage",
        "at" => "t5",
        "payload" => %{"status" => "COMPLETED", "stage" => "completed"}
      }
    ]

    assert Tasks.transitions_from_events(events) == [
             %{"seq" => 1, "at" => "t1", "from" => "", "to" => "QUEUED", "event" => "queued"},
             %{
               "seq" => 2,
               "at" => "t2",
               "from" => "QUEUED",
               "to" => "CLAIMED",
               "event" => "claimed"
             },
             %{
               "seq" => 4,
               "at" => "t4",
               "from" => "CLAIMED",
               "to" => "RUNNING",
               "event" => "running"
             },
             %{
               "seq" => 5,
               "at" => "t5",
               "from" => "RUNNING",
               "to" => "COMPLETED",
               "event" => "completed"
             }
           ]
  end
end
