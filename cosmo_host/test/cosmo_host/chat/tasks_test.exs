defmodule CosmoHost.Chat.TasksTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Chat.Tasks

  # A stand-in for the `:agent_muse_session` seam (the interface
  # `CosmoHost.SessionProvider` and `CosmoHost.MuseSpace` both serve):
  # origination must go through whichever module the app env names.
  defmodule FakeSession do
    def submit(prompt, opts) do
      notify({:submitted, prompt, opts})
      Application.get_env(:cosmo_host, :fake_tasks_submit, {:ok, "dsp-abc123"})
    end

    def fetch(dispatch_id) do
      notify({:fetched, dispatch_id})

      case Application.get_env(:cosmo_host, :fake_tasks_fetch) do
        fun when is_function(fun, 1) -> fun.(dispatch_id)
        {:ok, %{}} = ok -> ok
        {:error, _} = error -> error
        nil -> {:ok, %{"status" => "COMPLETED"}}
      end
    end

    def fetch_events(dispatch_id) do
      notify({:events, dispatch_id})
      Application.get_env(:cosmo_host, :fake_tasks_events, [])
    end

    def cancel(_dispatch_id, _opts), do: :ok

    defp notify(message) do
      if pid = Application.get_env(:cosmo_host, :fake_tasks_observer),
        do: send(pid, message)
    end
  end

  setup do
    previous = %{
      session: Application.fetch_env(:cosmo_host, :agent_muse_session),
      poll: Application.fetch_env(:cosmo_host, :agent_muse_poll_ms)
    }

    Application.put_env(:cosmo_host, :agent_muse_session, FakeSession)
    Application.put_env(:cosmo_host, :agent_muse_poll_ms, 1)
    Application.put_env(:cosmo_host, :fake_tasks_observer, self())

    on_exit(fn ->
      restore_env(:agent_muse_session, previous.session)
      restore_env(:agent_muse_poll_ms, previous.poll)

      for key <- [
            :fake_tasks_submit,
            :fake_tasks_fetch,
            :fake_tasks_events,
            :fake_tasks_observer
          ] do
        Application.delete_env(:cosmo_host, key)
      end
    end)

    :ok
  end

  defp restore_env(key, previous) do
    case previous do
      {:ok, value} -> Application.put_env(:cosmo_host, key, value)
      :error -> Application.delete_env(:cosmo_host, key)
    end
  end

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
  # Originate through the :agent_muse_session seam

  test "originate submits through the seam and returns an in-flight receipt" do
    events = [
      %{
        "seq" => 1,
        "class" => "job.stage",
        "author" => "bridge",
        "payload" => %{"status" => "QUEUED", "stage" => "queued"},
        "ts" => "2026-12-30T10:00:00+11:00"
      }
    ]

    Application.put_env(:cosmo_host, :fake_tasks_fetch, {:ok, %{"status" => "QUEUED"}})
    Application.put_env(:cosmo_host, :fake_tasks_events, events)

    assert {:ok, receipt} =
             Tasks.originate("ember", "Fix the parser\nsecond line", timeout_ms: 20)

    assert receipt["dispatch_id"] == "dsp-abc123"
    assert receipt["status"] == "QUEUED"
    assert receipt["events"] == events

    assert_receive {:submitted, prompt, opts}
    assert prompt == "Fix the parser\nsecond line"
    assert opts[:tier] == "ember"
    assert opts[:title] == "Fix the parser"
    assert is_binary(opts[:idempotency_key])
    assert String.starts_with?(opts[:idempotency_key], "cosmo-chat-")
  end

  test "originate polls the seam until the dispatch ends" do
    {:ok, reads} = Agent.start_link(fn -> 0 end)

    Application.put_env(
      :cosmo_host,
      :fake_tasks_fetch,
      fn _dispatch_id ->
        case Agent.get_and_update(reads, fn n -> {n, n + 1} end) do
          0 -> {:ok, %{"status" => "QUEUED"}}
          _ -> {:ok, %{"status" => "COMPLETED"}}
        end
      end
    )

    assert {:ok, receipt} = Tasks.originate("ember", "Do work", timeout_ms: 5_000)
    assert receipt["status"] == "COMPLETED"
    assert Agent.get(reads, & &1) >= 2
  end

  test "originate returns the terminal status and passes caller options" do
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

    assert_receive {:submitted, prompt, opts}
    assert prompt == "Do work"
    assert opts[:tier] == "spark"
    assert opts[:idempotency_key] == "idem-1"
    assert opts[:correlation_id] == "corr-1"
    assert opts[:title] == "Custom"
    assert opts[:reason] == "why"
  end

  test "originate reports an unreadable dispatch in flight, not as an error" do
    Application.put_env(:cosmo_host, :fake_tasks_fetch, {:error, :econnrefused})

    assert {:ok, receipt} = Tasks.originate("ember", "Do work", timeout_ms: 20)
    assert receipt["dispatch_id"] == "dsp-abc123"
    assert receipt["status"] == "QUEUED"
    assert receipt["events"] == []
  end

  test "originate relays submit errors" do
    Application.put_env(:cosmo_host, :fake_tasks_submit, {:error, :econnrefused})

    assert {:error, :econnrefused} = Tasks.originate("haiku", "Do work")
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
