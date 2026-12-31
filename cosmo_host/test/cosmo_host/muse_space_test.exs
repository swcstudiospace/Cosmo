defmodule CosmoHost.MuseSpaceTest do
  use ExUnit.Case, async: false

  alias CosmoHost.MuseSpace

  @token "test-bridge-token"

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "muse-space-test-#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(dir)
    token_path = Path.join(dir, "bridge-token")
    File.write!(token_path, @token <> "\n")
    File.chmod!(token_path, 0o600)

    saved = %{
      token_path: Application.fetch_env(:cosmo_host, :muse_space_token_path),
      url: Application.fetch_env(:cosmo_host, :muse_space_url),
      transport: Application.fetch_env(:cosmo_host, :muse_space_transport),
      summary_reader: Application.fetch_env(:cosmo_host, :muse_space_summary_reader)
    }

    Application.put_env(:cosmo_host, :muse_space_token_path, token_path)

    on_exit(fn ->
      File.rm_rf(dir)
      restore(:muse_space_token_path, saved.token_path)
      restore(:muse_space_url, saved.url)
      restore(:muse_space_transport, saved.transport)
      restore(:muse_space_summary_reader, saved.summary_reader)
    end)

    %{token_path: token_path}
  end

  defp restore(key, {:ok, value}), do: Application.put_env(:cosmo_host, key, value)
  defp restore(key, :error), do: Application.delete_env(:cosmo_host, key)

  defp stub_transport(fun) do
    Application.put_env(:cosmo_host, :muse_space_transport, fn method,
                                                               url,
                                                               token,
                                                               body,
                                                               timeout_ms ->
      send(self(), {:transport, method, url, token, body, timeout_ms})
      fun.(method, url, token, body, timeout_ms)
    end)
  end

  # ------------------------------------------------------------------
  # Event reduction

  defp event(seq, class, payload) do
    %{
      "seq" => seq,
      "class" => class,
      "author" => "seat",
      "payload" => payload,
      "ts" => "2026-12-31T00:00:0#{rem(seq, 10)}+11:00"
    }
  end

  test "job.stage progression runs QUEUED to COMPLETED and clears question" do
    events = [
      event(1, "job.stage", %{"status" => "QUEUED", "stage" => "queued"}),
      event(2, "job.stage", %{"status" => "CLAIMED", "stage" => "claimed"}),
      event(3, "hitl.question", %{"question" => "Which seat?"}),
      event(4, "job.stage", %{"status" => "WAITING_HITL", "stage" => "waiting"}),
      event(5, "job.stage", %{
        "status" => "WAITING_HITL",
        "stage" => "waiting",
        "stop_reason" => "hitl"
      }),
      event(6, "job.stage", %{"status" => "RUNNING", "stage" => "running"}),
      event(7, "job.stage", %{"status" => "COMPLETED", "stage" => "done"})
    ]

    state = MuseSpace.reduce_events(events)

    assert state.status == "COMPLETED"
    assert state.terminal
    assert state.question == nil
    assert state.last_seq == 7
    assert "WAITING_HITL: hitl" in state.notes
  end

  test "failed and cancelled are terminal" do
    failed =
      MuseSpace.reduce_events([event(1, "job.stage", %{"status" => "FAILED", "stage" => "x"})])

    assert failed.status == "FAILED"
    assert failed.terminal

    cancelled =
      MuseSpace.reduce_events([
        event(1, "job.stage", %{"status" => "RUNNING"}),
        event(2, "job.stage", %{"status" => "CANCELLED"})
      ])

    assert cancelled.status == "CANCELLED"
    assert cancelled.terminal
  end

  test "seat.claimed records the seat and seat.released clears it" do
    claimed =
      MuseSpace.reduce_events([
        event(1, "seat.claimed", %{"seat_id" => "seat-7"}),
        event(2, "job.stage", %{"status" => "RUNNING"})
      ])

    assert claimed.claimed_by == "seat-7"

    released =
      MuseSpace.reduce_events([
        event(1, "seat.claimed", %{"seat_id" => "seat-7"}),
        event(2, "seat.released", %{"seat_id" => "seat-7"})
      ])

    assert released.claimed_by == nil
  end

  test "hitl.question includes options and default" do
    state =
      MuseSpace.reduce_events([
        event(1, "hitl.question", %{
          "question" => "Proceed?",
          "options" => ["yes", "no"],
          "default" => "no"
        })
      ])

    assert state.question == "Proceed?\nOptions: yes, no\nDefault: no"
  end

  test "omp.reply parts join in seq order even when delivered out of order" do
    events = [
      event(4, "session.event", %{"type" => "omp.reply", "part" => 3, "parts" => 3, "text" => "!"}),
      event(2, "session.event", %{
        "type" => "omp.reply",
        "part" => 1,
        "parts" => 3,
        "text" => "Hello "
      }),
      event(3, "session.event", %{
        "type" => "omp.reply",
        "part" => 2,
        "parts" => 3,
        "text" => "Muse"
      })
    ]

    state = MuseSpace.reduce_events(events)

    assert state.reply_parts == %{1 => "Hello ", 2 => "Muse", 3 => "!"}
    assert state.reply_part_count == 3
    assert MuseSpace.reply_text(state) == "Hello Muse!"
  end

  test "reply_text falls back to summary_xml and then empty string" do
    state =
      MuseSpace.reduce_events([
        event(1, "dispatch.stats", %{"summary_xml" => "<summary>done</summary>"}),
        event(2, "session.event", %{
          "type" => "omp.reply",
          "part" => 1,
          "parts" => 2,
          "text" => "only"
        })
      ])

    assert MuseSpace.reply_text(state) == "only"

    assert MuseSpace.reply_text(%{state | reply_parts: %{}, reply_part_count: 0}) ==
             "<summary>done</summary>"

    assert MuseSpace.reply_text(%{
             state
             | reply_parts: %{},
               reply_part_count: 0,
               summary_xml: nil
           }) == ""
  end

  test "unknown events are ignored and non-reply session events become notes" do
    state =
      MuseSpace.reduce_events([
        event(1, "some.unknown", %{"x" => 1}),
        event(2, "session.event", %{"type" => "note", "text" => "a note"}),
        event(3, "session.event", %{"type" => "note", "note" => "another"}),
        event(4, "dispatch.intent", %{"prompt" => "hello"})
      ])

    assert state.status == ""
    assert state.terminal == false
    assert state.last_seq == 4
    assert state.notes == ["a note", "another"]
  end

  # ------------------------------------------------------------------
  # Relay client

  test "dispatch posts JSON body through the injected transport", %{token_path: _} do
    stub_transport(fn :post, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{
         "ok" => true,
         "dispatch_id" => "dsp-abc123",
         "events" => [],
         "terminal_status" => "QUEUED"
       }}
    end)

    assert {:ok, %{"dispatch_id" => "dsp-abc123"}} =
             MuseSpace.dispatch("do the thing",
               tier: "wonder",
               reason: "test reason",
               title: "test title",
               correlation_id: "corr-1",
               idempotency_key: "idem-1",
               timeout_ms: 5_000
             )

    assert_received {:transport, :post, url, @token, body, 5_000}
    assert String.ends_with?(url, "/bridge/dispatch")

    decoded = Jason.decode!(body)
    assert decoded["prompt"] == "do the thing"
    assert decoded["tier"] == "wonder"
    assert decoded["title"] == "test title"
    assert decoded["correlation_id"] == "corr-1"
    assert decoded["idempotency_key"] == "idem-1"
    assert decoded["reason"] == "test reason"
  end

  test "dispatch defaults tier to ember and timeout to 330s" do
    stub_transport(fn :post, _url, _token, _body, _timeout ->
      {:ok, 200, %{"dispatch_id" => "dsp-default"}}
    end)

    assert {:ok, %{"dispatch_id" => "dsp-default"}} = MuseSpace.dispatch("hi")
    assert_received {:transport, :post, _url, @token, body, 330_000}
    assert Jason.decode!(body)["tier"] == "ember"
  end

  test "dispatch rejects empty and oversized prompts before transport" do
    stub_transport(fn _method, _url, _token, _body, _timeout ->
      flunk("transport should not be called")
    end)

    assert {:error, :empty_prompt} = MuseSpace.dispatch("")
    assert {:error, :empty_prompt} = MuseSpace.dispatch("   ")
    assert {:error, :prompt_too_large} = MuseSpace.dispatch(String.duplicate("a", 65_537))
  end

  test "a 5xx dispatch response returns {:error, {:http, status, body}}" do
    stub_transport(fn :post, _url, _token, _body, _timeout ->
      {:ok, 503, %{"error" => "relay down"}}
    end)

    assert {:error, {:http, 503, %{"error" => "relay down"}}} = MuseSpace.dispatch("hello")
  end

  test "transport errors are redacted of the token" do
    stub_transport(fn :post, _url, token, _body, _timeout ->
      {:error, "failed with token #{token}"}
    end)

    assert {:error, {:transport, message}} = MuseSpace.dispatch("hello")
    refute String.contains?(message, @token)
    assert message =~ "[REDACTED]"
  end

  test "events calls the driver events URL with after_seq" do
    stub_transport(fn :get, _url, _token, body, _timeout ->
      assert body == nil
      {:ok, 200, %{"dispatch_id" => "dsp-1", "events" => [], "terminal_status" => nil}}
    end)

    assert {:ok, %{"events" => []}} = MuseSpace.events("dsp-1", 3)

    assert_received {:transport, :get, url, @token, nil, _timeout}
    assert url == MuseSpace.base_url() <> "/bridge/driver/events/dsp-1?after_seq=3"
  end

  test "health gets the health route" do
    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{"status" => "ok", "live_bridge" => true, "uptime_s" => 130, "version" => "1.0.0"}}
    end)

    assert {:ok, %{"status" => "ok", "live_bridge" => true}} = MuseSpace.health()
    assert_received {:transport, :get, url, @token, nil, _timeout}
    assert String.ends_with?(url, "/bridge/health")
  end

  test "submit returns the dispatch id" do
    stub_transport(fn :post, _url, _token, _body, _timeout ->
      {:ok, 200, %{"dispatch_id" => "dsp-x", "events" => [], "terminal_status" => "QUEUED"}}
    end)

    assert {:ok, "dsp-x"} = MuseSpace.submit("prompt", title: "t")
    assert_received {:transport, :post, _url, @token, body, _timeout}
    assert Jason.decode!(body)["prompt"] == "prompt"
  end

  test "fetch builds completed meta from omp.reply events" do
    events = [
      event(1, "job.stage", %{"status" => "RUNNING"}),
      event(2, "seat.claimed", %{"seat_id" => "seat-3"}),
      event(3, "session.event", %{
        "type" => "omp.reply",
        "part" => 1,
        "parts" => 2,
        "text" => "Hello "
      }),
      event(4, "session.event", %{
        "type" => "omp.reply",
        "part" => 2,
        "parts" => 2,
        "text" => "world"
      }),
      event(5, "job.stage", %{"status" => "COMPLETED"})
    ]

    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{"dispatch_id" => "dsp-1", "events" => events, "terminal_status" => "COMPLETED"}}
    end)

    assert {:ok, meta} = MuseSpace.fetch("dsp-1")
    assert meta["dispatch_id"] == "dsp-1"
    assert meta["status"] == "COMPLETED"
    assert meta["claimed_by"] == "seat-3"
    assert meta["result"] == %{"text" => "Hello world"}
  end

  test "fetch falls back to the dispatch summary when the seat posts no reply events" do
    events = [
      event(1, "job.stage", %{"status" => "QUEUED"}),
      event(2, "seat.claimed", %{"seat_id" => "seat-9"}),
      event(3, "job.stage", %{"status" => "COMPLETED"}),
      event(4, "dispatch.stats", %{"summary_xml" => nil})
    ]

    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{"dispatch_id" => "dsp-summary", "events" => events, "terminal_status" => "COMPLETED"}}
    end)

    Application.put_env(:cosmo_host, :muse_space_summary_reader, fn "dsp-summary" -> "pong" end)

    assert {:ok, meta} = MuseSpace.fetch("dsp-summary")
    assert meta["status"] == "COMPLETED"
    assert meta["result"] == %{"text" => "pong"}
  end

  test "fetch keeps omp.reply text and does not read the dispatch summary" do
    events = [
      event(1, "session.event", %{
        "type" => "omp.reply",
        "part" => 1,
        "parts" => 1,
        "text" => "from events"
      }),
      event(2, "job.stage", %{"status" => "COMPLETED"})
    ]

    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{"dispatch_id" => "dsp-both", "events" => events, "terminal_status" => "COMPLETED"}}
    end)

    Application.put_env(:cosmo_host, :muse_space_summary_reader, fn _id ->
      send(self(), :summary_read)
      "from ledger"
    end)

    assert {:ok, meta} = MuseSpace.fetch("dsp-both")
    assert meta["result"] == %{"text" => "from events"}
    refute_received :summary_read
  end

  test "fetch returns an empty reply when there are no reply events and no summary" do
    events = [event(1, "job.stage", %{"status" => "COMPLETED"})]

    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{"dispatch_id" => "dsp-none", "events" => events, "terminal_status" => "COMPLETED"}}
    end)

    Application.put_env(:cosmo_host, :muse_space_summary_reader, fn _id -> nil end)

    assert {:ok, meta} = MuseSpace.fetch("dsp-none")
    assert meta["result"] == %{"text" => ""}
  end

  test "fetch returns not_found when the relay has no events" do
    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200, %{"dispatch_id" => "dsp-empty", "events" => [], "terminal_status" => nil}}
    end)

    assert {:error, :not_found} = MuseSpace.fetch("dsp-empty")
  end

  test "fetch falls back to the relay terminal_status" do
    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200,
       %{
         "dispatch_id" => "dsp-2",
         "events" => [event(1, "dispatch.intent", %{"prompt" => "hi"})],
         "terminal_status" => "RUNNING"
       }}
    end)

    assert {:ok, %{"status" => "RUNNING"} = meta} = MuseSpace.fetch("dsp-2")
    refute Map.has_key?(meta, "result")
  end

  test "fetch_events returns the events list and cancel is unsupported" do
    events = [event(1, "job.stage", %{"status" => "RUNNING"})]

    stub_transport(fn :get, _url, _token, _body, _timeout ->
      {:ok, 200, %{"dispatch_id" => "dsp-3", "events" => events, "terminal_status" => nil}}
    end)

    assert MuseSpace.fetch_events("dsp-3") == events
    assert {:error, :unsupported} = MuseSpace.cancel("dsp-3", reason: "stop")
  end

  test "missing token file returns token_unreadable", %{token_path: _} do
    missing =
      Path.join(System.tmp_dir!(), "muse-space-missing-#{System.unique_integer([:positive])}")

    Application.put_env(:cosmo_host, :muse_space_token_path, missing)
    on_exit(fn -> Application.delete_env(:cosmo_host, :muse_space_token_path) end)

    assert MuseSpace.token_path() == missing
    assert {:error, {:token_unreadable, ^missing}} = MuseSpace.health()
    assert {:error, {:token_unreadable, ^missing}} = MuseSpace.dispatch("hello")
  end

  test "base_url strips trailing slash and honours app env" do
    old_url = System.get_env("MUSE_SPACE_URL")
    System.delete_env("MUSE_SPACE_URL")
    Application.put_env(:cosmo_host, :muse_space_url, "http://127.0.0.1:9999/")
    on_exit(fn -> if old_url, do: System.put_env("MUSE_SPACE_URL", old_url) end)

    assert MuseSpace.base_url() == "http://127.0.0.1:9999"
  end
end
